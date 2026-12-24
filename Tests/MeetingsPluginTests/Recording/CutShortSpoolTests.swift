import Foundation
import LintelAudio
import Testing

@testable import MeetingsPlugin

private let words: [Int: String] = [11: "Pierwsza wypowiedź", 12: "Druga wypowiedź"]

private func track() -> TrackScript { .build([(1, 11, 3), (4, 12, 3)], tail: 1) }

@MainActor
private func finished(_ rig: RecoveryRig, _ library: MeetingsLibrary, _ id: Int64) async throws -> ResumeOutcome {
    let handle = try #require(library.finish(meetingID: id))
    for await _ in handle.events {}
    return await handle.outcome
}

/// A file that was cut off while it was written is finished like any other, with the gap recorded.
@MainActor
@Suite(.timeLimit(.minutes(10))) struct CutShortSpoolTests {
    enum Ending: CaseIterable { case closed, noEndMarker, cutMidFrame }

    @Test(arguments: Ending.allCases)
    func finishingRecordsAGapForAFileWithoutItsEnd(_ ending: Ending) async throws {
        let rig = try RecoveryRig(texts: words)
        let meeting = try await rig.seed(.incomplete, mic: track(), closeSpool: ending == .closed)
        if ending == .cutMidFrame {
            let file = rig.spool.file(for: meeting.uuid, track: .mic)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: handle.seekToEnd() - 100)
            try handle.close()
        }
        let library = rig.library(resumer: rig.resumerFactory(mic: track()))
        library.open()
        defer { library.close() }
        let store = try #require(library.store)

        // Ready at the first go: a cut file never asks the user to accept anything.
        #expect(try await finished(rig, library, meeting.id) == .ready)
        #expect(try store.status(of: meeting.id) == .ready)
        #expect(try store.hasAudioGap(meeting.id) == (ending != .closed))
    }

    @Test func aGapNotedWhileRecordingStays() async throws {
        let rig = try RecoveryRig(texts: words)
        let meeting = try await rig.seed(.incomplete, mic: track(), closeSpool: true)
        try #require(rig.seedStoreAccess).setAudioGap(meeting.id)
        let library = rig.library(resumer: rig.resumerFactory(mic: track()))
        library.open()
        defer { library.close() }
        let store = try #require(library.store)

        #expect(try await finished(rig, library, meeting.id) == .ready)
        #expect(try store.hasAudioGap(meeting.id))
    }
}
