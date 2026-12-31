import Foundation
import Synchronization
import Testing

@testable import LintelSpeech

/// The time limit matters: a claim that skips a change leaves a stream reader waiting for ever. The limit cancels
/// the test, the stream ends and the expectation fails.
@Suite(.timeLimit(.minutes(1))) struct RecordingClaimTests {
    typealias Holder = RecordingClaim.Holder

    static let pairs: [(Holder, Holder)] = Holder.allCases.flatMap { first in
        Holder.allCases.map { (first, $0) }
    }

    /// A meeting and a dictation may record together; a voice note records alone.
    static let together: Set<[Holder]> = [
        [.meeting, .meeting], [.meeting, .dictation], [.dictation, .meeting], [.dictation, .dictation],
    ]

    @Test(arguments: pairs)
    func everyPair(first: Holder, second: Holder) throws {
        let claim = RecordingClaim()
        let held = try claim.take(first)
        if Self.together.contains([first, second]) {
            let other = try claim.take(second)
            other.release()
        } else {
            #expect(throws: RecordingClaim.Refusal(holder: first)) { try claim.take(second) }
        }
        // A refusal changes nothing.
        #expect(claim.holder == first)
        held.release()
        #expect(claim.holder == nil)
        try claim.take(second).release()
    }

    @Test func theAnswerNamesTheMeetingBeforeTheDictation() throws {
        let claim = RecordingClaim()
        let dictation = try claim.take(.dictation)
        let meeting = try claim.take(.meeting)
        #expect(claim.holder == .meeting)
        #expect(throws: RecordingClaim.Refusal(holder: .meeting)) { try claim.take(.voiceNote) }
        meeting.release()
        #expect(claim.holder == .dictation)
        #expect(throws: RecordingClaim.Refusal(holder: .dictation)) { try claim.take(.voiceNote) }
        dictation.release()
        #expect(claim.holder == nil)
    }

    @Test func aDictationIsSeenAlsoWhileTheAnswerNamesTheMeeting() throws {
        let claim = RecordingClaim()
        let meeting = try claim.take(.meeting)
        #expect(claim.isHeld(by: .meeting) && !claim.isHeld(by: .dictation))
        let dictation = try claim.take(.dictation)
        #expect(claim.holder == .meeting && claim.isHeld(by: .dictation))
        dictation.release()
        #expect(!claim.isHeld(by: .dictation) && claim.isHeld(by: .meeting))
        meeting.release()
        #expect(!claim.isHeld(by: .meeting) && !claim.isHeld(by: .voiceNote))
    }

    @Test func releasingTwiceFreesNobodyElse() throws {
        let claim = RecordingClaim()
        let first = try claim.take(.dictation)
        let second = try claim.take(.dictation)
        first.release()
        first.release()
        #expect(claim.holder == .dictation)
        second.release()

        let meeting = try claim.take(.meeting)
        meeting.release()
        let note = try claim.take(.voiceNote)
        meeting.release()
        #expect(claim.holder == .voiceNote)
        note.release()
        #expect(claim.holder == nil)
    }

    @Test func aDroppedTokenFreesItsPlace() throws {
        let claim = RecordingClaim()
        var token: RecordingClaim.Token? = try claim.take(.voiceNote)
        #expect(claim.holder == .voiceNote)
        _ = token
        token = nil
        #expect(claim.holder == nil)
    }

    @Test func theStreamTellsTheCurrentHolderAndThenEveryChange() async throws {
        let claim = RecordingClaim()
        let first = try claim.take(.dictation)
        var iterator = claim.changes().makeAsyncIterator()
        // Nothing is read while all this happens: no change may be skipped.
        let meeting = try claim.take(.meeting)
        let second = try claim.take(.dictation)
        second.release()
        meeting.release()
        first.release()
        try claim.take(.voiceNote).release()

        var seen: [Holder?] = []
        for _ in 0..<6 {
            guard let value = await iterator.next() else { break }
            seen.append(value)
        }
        #expect(seen == [.dictation, .meeting, .dictation, nil, .voiceNote, nil])
    }

    @Test func aCancelledReaderEndsAndTheClaimGoesOn() async throws {
        let claim = RecordingClaim()
        let reader = Task {
            var count = 0
            for await _ in claim.changes() { count += 1 }
            return count
        }
        reader.cancel()
        _ = await reader.value
        try claim.take(.voiceNote).release()
        #expect(claim.holder == nil)
    }

    /// Many tasks take and release at once. `broken` counts the moments a voice note was not alone.
    private func race(_ claim: RecordingClaim, holders: [Holder]) async -> (taken: Int, broken: Int) {
        let inside = Mutex<[Holder]>([])
        let broken = Mutex(0)
        let taken = Mutex(0)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<300 {
                group.addTask {
                    let holder = holders[index % holders.count]
                    for _ in 0..<20 {
                        guard let token = try? claim.take(holder) else {
                            await Task.yield()
                            continue
                        }
                        taken.withLock { $0 += 1 }
                        let alone = inside.withLock { now in
                            now.append(holder)
                            return !now.contains(.voiceNote) || now.count == 1
                        }
                        if !alone { broken.withLock { $0 += 1 } }
                        _ = claim.holder
                        await Task.yield()
                        inside.withLock { now in
                            if let at = now.firstIndex(of: holder) { now.remove(at: at) }
                        }
                        token.release()
                        token.release()
                    }
                }
            }
        }
        return (taken.withLock { $0 }, broken.withLock { $0 })
    }

    @Test func aRaceNeverPutsAVoiceNoteNextToAnyone() async {
        let claim = RecordingClaim()
        let result = await race(claim, holders: Holder.allCases)
        #expect(result.broken == 0)
        #expect(result.taken > 0)
        #expect(claim.holder == nil)
    }

    @Test func theStreamKeepsTheOrderOfARace() async throws {
        let claim = RecordingClaim()
        let stream = claim.changes()
        _ = await race(claim, holders: [.voiceNote, .meeting])
        // The dictation takes part only now, so its value marks the end of the race in the stream.
        let marker = try claim.take(.dictation)
        var seen: [Holder?] = []
        for await value in stream {
            seen.append(value)
            if value == .dictation { break }
        }
        marker.release()
        // Out of order, a reader would hear one value twice in a row or end the race on a holder.
        #expect(zip(seen, seen.dropFirst()).allSatisfy { $0 != $1 })
        #expect(seen.dropLast().last == .some(nil))
    }
}
