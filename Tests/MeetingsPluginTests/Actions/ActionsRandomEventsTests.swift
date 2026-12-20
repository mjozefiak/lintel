import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// A small deterministic generator: the same seed gives the same sequence on every Mac.
struct QueueSeed: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Random orders of the events that meet in the queue of `ActionsService`: new notes, a retry, Recently deleted and
/// back, a delete, a restart with a job that does not stop, and the end of that job. After every sequence, with
/// nothing held any more: (i) no meeting that was owed a look is left without one, (ii) the same notes are not looked
/// at twice without a reason (per version of the notes, so a rewrite does not excuse a second look), (iii) the board
/// says what the database says. A failure names the seed and the events. Not covered here: that notes written during
/// a retry that then fails are looked at (`failed` is also what a look that notes alone started ends at, and the test
/// cannot tell the two apart): `ActionsQueueTests.newNotesDuringARetryThatFailsAreLookedAt` pins that rule.
@MainActor @Suite struct ActionsRandomEventsTests {
    private enum Event: CustomStringConvertible {
        case notes(Int)
        case newNotes(Int)
        case retry(Int)
        /// A retry and, a few turns later, the notes written again: the notes meet the retry at any of its steps.
        case retryThenNotes(Int, Int)
        /// Codex C2: the notes are written again after a retry left the queue and before it read the meeting.
        case retryMeetsNotes(Int)
        /// A retry runs while its notes are regenerated: 0 the retry ends before the new notes are stored, 1 the
        /// notes are stored and told while the retry still runs, 2 the notes are stored before the retry ends and
        /// told after it. `failsFirst`: the retry's look ends with an error.
        case retryRegeneration(Int, failsFirst: Bool)
        /// Codex cx419e major 2: the meeting is trashed while its held look runs, the look fails, and only then
        /// does `libraryChanged` come.
        case trashMeetsError
        case trash(Int)
        case restore(Int)
        case delete(Int)
        case restart, lateEnd
        case yield(Int)

        var description: String {
            switch self {
            case .notes(let m): "notes\(m)"
            case .newNotes(let m): "newNotes\(m)"
            case .retry(let m): "retry\(m)"
            case .retryThenNotes(let m, let n): "retryThenNotes\(m)+\(n)"
            case .retryMeetsNotes(let m): "retryMeetsNotes\(m)"
            case .retryRegeneration(let order, let failsFirst): "retryRegeneration\(order)\(failsFirst ? "+fail" : "")"
            case .trashMeetsError: "trashMeetsError"
            case .trash(let m): "trash\(m)"
            case .restore(let m): "restore\(m)"
            case .delete(let m): "delete\(m)"
            case .restart: "restart"
            case .lateEnd: "lateEnd"
            case .yield(let n): "yield\(n)"
            }
        }
    }

    private struct Call: Sendable {
        var number: Int
        var meeting: Int64
        var held: Bool
        /// The notes this call read: a look is owed per version of the notes, not per rewrite.
        var notes: String?
    }

    private final class Script: Sendable {
        /// What the next call does instead of what the seed gave it: an event that needs a look held until it says
        /// so, or one that must succeed.
        enum Forced: Sendable {
            case held(Flag, fails: Bool)
            case succeeds
        }

        let holds: [Bool]
        let fails: [Bool]
        /// How long a look that is not held takes, in turns of the executor: events can meet it while it runs.
        let delays: [Int]
        let calls = Mutex<[Call]>([])
        let waiting = Mutex<Set<Int>>([])
        let flags: [Flag]
        let count = CountLatch()
        private let forced = Mutex<[Forced]>([])

        init(seed: UInt64) {
            var random = QueueSeed(seed: seed ^ 0xA5A5)
            holds = (0..<80).map { _ in Int.random(in: 0..<100, using: &random) < 40 }
            fails = (0..<80).map { _ in Int.random(in: 0..<100, using: &random) < 30 }
            delays = (0..<80).map { _ in Int.random(in: 0...6, using: &random) }
            flags = (0..<80).map { _ in Flag() }
        }

        func forceNext(_ mode: Forced) { forced.withLock { $0.append(mode) } }
        /// Drops what an event forced and did not use, so it cannot reach the next event.
        func forgetForced() { forced.withLock { $0.removeAll() } }

        func detect(_ material: ActionsMaterial) async throws(ActionsDetectionFailure) -> ActionsDetection {
            let number = min(count.increment(), 79)
            let mode = forced.withLock { queue -> Forced? in
                queue.isEmpty ? nil : queue.removeFirst()
            }
            let held: Bool
            let failsNow: Bool
            let gate: Flag?
            switch mode {
            case .held(let flag, let fails):
                (held, failsNow, gate) = (true, fails, flag)
            case .succeeds:
                (held, failsNow, gate) = (false, false, nil)
            case nil:
                (held, failsNow, gate) = (holds[number], fails[number] && !holds[number], nil)
            }
            calls.withLock {
                $0.append(
                    Call(
                        number: number, meeting: material.document.id, held: held,
                        notes: material.document.notesMarkdown))
            }
            if held {
                waiting.withLock { _ = $0.insert(number) }
                let flag = gate ?? flags[number]
                _ = await Task.detached { await flag.wait() }.value
                waiting.withLock { _ = $0.remove(number) }
            }
            for _ in 0..<delays[number] { await Task.yield() }
            if failsNow { throw .writerFailed }
            return ActionsFixtureSet.detection(for: material)
        }
    }

    @Test(arguments: 0..<12)
    func theQueueKeepsItsRulesInEveryOrderOfEvents(batch: Int) async throws {
        for index in 0..<40 { try await sequence(seed: UInt64(batch * 1000 + index)) }
    }

    private func sequence(seed: UInt64) async throws {
        var random = QueueSeed(seed: seed)
        let script = Script(seed: seed)
        let clock = LintelTestSupport.TestClock()
        let rig = try ActionsRig(
            FakeDetector { material, _ throws(ActionsDetectionFailure) in
                try await script.detect(material)
            }
        ) { $0.sleep = clock.sleeper }
        defer { rig.library.close() }
        await rig.service.start()
        var ids: [Int64] = []
        for _ in 0..<3 { ids.append(try await rig.meeting()) }
        var live = Set(ids)
        var gone = Set<Int64>()
        var owed = Set<Int64>()
        var retries: [Int64: Int] = [:]
        var trashes: [Int64: Int] = [:]
        var boundary = 0
        var trace: [Event] = []

        func fail(_ what: String) -> Comment {
            Comment(
                rawValue:
                    "seed \(seed): \(what); events \(trace); calls \(script.calls.withLock { $0.map { "\($0.number):m\($0.meeting)\($0.held ? "H" : "")" } })"
            )
        }

        /// Releases every held look and waits until none is left: the queue is empty and the database quiet.
        func waitQuiet(_ what: String) async -> Bool {
            await waitFor(what) {
                for number in script.waiting.withLock({ $0 }) { script.flags[number].set() }
                return rig.detector.started.count == rig.detector.ended.count && !rig.service.isBusy
                    && !rig.service.isRunningAnyJob
            }
        }

        for _ in 0..<24 {
            let pick = Int.random(in: 0..<100, using: &random)
            let m = Int.random(in: 0..<3, using: &random)
            let id = ids[m]
            let event: Event
            switch pick {
            case 0..<16: event = .notes(m)
            case 16..<38: event = .newNotes(m)
            case 38..<46: event = .retry(m)
            case 46..<52: event = .retryThenNotes(m, Int.random(in: 0...8, using: &random))
            case 52..<56: event = .retryMeetsNotes(m)
            case 56..<62: event = .trash(m)
            case 62..<68: event = .restore(m)
            case 68..<70: event = .delete(m)
            case 70..<82: event = .restart
            case 82..<90: event = .lateEnd
            case 90..<95: event = .yield(Int.random(in: 1...3, using: &random))
            case 95..<99:
                event = .retryRegeneration(
                    Int.random(in: 0..<3, using: &random), failsFirst: Bool.random(using: &random))
            default: event = .trashMeetsError
            }
            var ran = true
            switch event {
            case .notes:
                guard live.contains(id) else {
                    ran = false
                    break
                }
                rig.notesStored(id)
                owed.insert(id)
            case .newNotes:
                guard live.contains(id) else {
                    ran = false
                    break
                }
                try rewriteNotes(rig, id)
                rig.notesStored(id)
                owed.insert(id)
            case .retry:
                guard !gone.contains(id) else {
                    ran = false
                    break
                }
                if await rig.service.retry(id) { retries[id, default: 0] += 1 }
            case .retryThenNotes(_, let turns):
                guard live.contains(id) else {
                    ran = false
                    break
                }
                if await rig.service.retry(id) { retries[id, default: 0] += 1 }
                for _ in 0..<turns { await Task.yield() }
                try rewriteNotes(rig, id)
                rig.notesStored(id)
                owed.insert(id)
            case .retryMeetsNotes:
                // Alone: held jobs end first, so the retry is the only job and the held database the only thing it
                // waits for. A meeting that does not say `failed` is made to (an earlier look that failed).
                guard live.contains(id) else {
                    ran = false
                    break
                }
                for number in script.waiting.withLock({ $0 }) { script.flags[number].set() }
                _ = await waitFor("the queue to be quiet") {
                    for number in script.waiting.withLock({ $0 }) { script.flags[number].set() }
                    return rig.detector.started.count == rig.detector.ended.count && !rig.service.isBusy
                        && !rig.service.isRunningAnyJob
                }
                if try rig.status(id) != .failed {
                    _ = try? rig.store.beginDetection(id)
                    _ = try? rig.store.settleDetection(id, as: .failed)
                }
                guard try rig.status(id) == .failed else {
                    ran = false
                    break
                }
                guard await rig.service.retry(id) else { break }
                try rewriteNotes(rig, id)
                let holding = Latch()
                let release = DispatchSemaphore(value: 0)
                let store = rig.store
                DispatchQueue.global().async {
                    try? store.write { _ in
                        holding.open()
                        release.wait()
                    }
                }
                await holding.wait()
                _ = await waitFor("the retry to be the running job") { rig.service.queuedMeetings.isEmpty }
                rig.notesStored(id)
                release.signal()
                owed.insert(id)
            case .retryRegeneration(let order, let failsFirst):
                // Alone: the retry is the only job and its look is held by the script until this event releases it.
                guard await waitQuiet("the queue to be quiet for a retry's notes") else { break }
                let id = try await rig.meeting()
                ids.append(id)
                live.insert(id)
                _ = try rig.store.beginDetection(id)
                try rig.store.settleDetection(id, as: .failed)
                let gate = Flag()
                let callsBefore = rig.detector.started.count
                defer { script.forgetForced() }
                script.forceNext(.held(gate, fails: failsFirst))
                guard await rig.service.retry(id) else {
                    ran = false
                    break
                }
                await rig.detector.started.wait(atLeast: callsBefore + 1)
                _ = try rig.store.beginNotes(id)
                let regenerated: String
                switch order {
                case 0:
                    gate.set()
                    _ = await waitFor("the retry to end before the notes are stored") {
                        rig.detector.ended.count >= callsBefore + 1 && !rig.service.isBusy
                            && !rig.service.isRunningAnyJob
                    }
                    regenerated = try writeRegeneratedNotes(rig, id)
                    script.forceNext(.succeeds)
                    rig.notesStored(id)
                case 1:
                    regenerated = try writeRegeneratedNotes(rig, id)
                    script.forceNext(.succeeds)
                    rig.notesStored(id)
                    gate.set()
                default:
                    regenerated = try writeRegeneratedNotes(rig, id)
                    gate.set()
                    _ = await waitFor("the retry to end after the notes are stored") {
                        rig.detector.ended.count >= callsBefore + 1 && !rig.service.isBusy
                            && !rig.service.isRunningAnyJob
                    }
                    script.forceNext(.succeeds)
                    rig.notesStored(id)
                }
                guard await waitQuiet("the new notes of a retry to be looked at") else { break }
                let mine = script.calls.withLock { calls in calls.filter { $0.meeting == id } }
                let current = try rig.store.read { try MeetingsStore.notesIdentity(id, in: $0) }?.markdown
                let expected = order == 1 ? 2 : 1
                #expect(
                    mine.count == expected,
                    fail(
                        "a retry whose notes were regenerated (\(order), fails: \(failsFirst)) made \(mine.count) looks, \(expected) expected"
                    ))
                #expect(
                    mine.first?.notes == "Notes",
                    fail(
                        "a retry whose notes were regenerated (\(order), fails: \(failsFirst)) read \(mine.first?.notes ?? "nothing") first"
                    ))
                if expected == 2, mine.count > 1 {
                    #expect(
                        mine[1].notes == current,
                        fail(
                            "the second look of a regenerated retry (\(order), fails: \(failsFirst)) read \(mine[1].notes ?? "nothing")"
                        ))
                }
                let status = try rig.status(id)
                if status == .ok || status == .empty {
                    #expect(
                        mine.last?.notes == current,
                        fail(
                            "the result of a regenerated retry (\(order), fails: \(failsFirst)) is for \(mine.last?.notes ?? "nothing")"
                        ))
                } else if status != .failed && status != .none {
                    Issue.record(
                        fail(
                            "a regenerated retry (\(order), fails: \(failsFirst)) left \(String(describing: status))"
                        ))
                }
                #expect(
                    !rig.service.isBusy && !rig.service.isRunningAnyJob && rig.service.parkedMeetings.isEmpty
                        && rig.service.queuedMeetings.isEmpty,
                    fail(
                        "a regenerated retry (\(order), fails: \(failsFirst)) left work pending"))
                if let uuid = try? rig.uuid(id) {
                    #expect(
                        rig.service.board.status(of: uuid) != .finding,
                        fail(
                            "a regenerated retry (\(order), fails: \(failsFirst)) left the board finding"))
                }
            case .trashMeetsError:
                guard await waitQuiet("the queue to be quiet for a trashed look") else { break }
                let id = try await rig.meeting()
                ids.append(id)
                live.insert(id)
                let uuid = try rig.uuid(id)
                let gate = Flag()
                let callsBefore = rig.detector.started.count
                script.forceNext(.held(gate, fails: true))
                rig.notesStored(id)
                await rig.detector.started.wait(atLeast: callsBefore + 1)
                _ = try rig.store.trash(uuid: uuid, at: .now)
                live.remove(id)
                owed.remove(id)
                trashes[id, default: 0] += 1
                gate.set()
                _ = await waitFor("the failed look of the trashed meeting to settle") {
                    rig.detector.ended.count >= callsBefore + 1
                        && rig.service.board.status(of: uuid) != .finding
                }
                rig.service.libraryChanged()
                _ = await waitFor("the look to end") { !rig.service.isLookingAtTheLibrary }
                _ = try rig.store.restore(uuids: [uuid])
                live.insert(id)
                rig.service.libraryChanged()
                _ = await waitFor("the look to end") { !rig.service.isLookingAtTheLibrary }
                if try rig.status(id) != ActionsStatus.none {
                    Issue.record(
                        fail("a failed look of a trashed meeting left \(String(describing: try rig.status(id)))"))
                }
            case .trash:
                guard live.contains(id) else {
                    ran = false
                    break
                }
                _ = try rig.store.trash(uuid: rig.uuid(id), at: .now)
                trashes[id, default: 0] += 1
                live.remove(id)
                owed.remove(id)
                rig.service.libraryChanged()
            case .restore:
                guard !gone.contains(id), !live.contains(id) else {
                    ran = false
                    break
                }
                _ = try rig.store.restore(uuids: [rig.uuid(id)])
                live.insert(id)
                rig.service.libraryChanged()
            case .delete:
                guard !gone.contains(id) else {
                    ran = false
                    break
                }
                try rig.store.deleteMeetings([id])
                gone.insert(id)
                live.remove(id)
                owed.remove(id)
                rig.service.libraryChanged()
            case .restart:
                // Only while a held job started after the last restart runs: then it is the one the shutdown cannot
                // stop. `lateEnd` releases the oldest held job every time it comes, so restarts are more frequent
                // only because of the event weights.
                guard script.waiting.withLock({ $0.contains { $0 > boundary } }) else {
                    ran = false
                    break
                }
                let stopping = Task { await rig.service.shutDown() }
                await clock.waitForSleepers(1)
                clock.advance(by: .seconds(5))
                await stopping.value
                await rig.service.start()
                boundary = script.count.count
                owed = []
            case .lateEnd:
                if let number = script.waiting.withLock({ $0.min() }) { script.flags[number].set() }
            case .yield(let n):
                for _ in 0..<n { await Task.yield() }
            }
            if ran { trace.append(event) }
            for _ in 0..<Int.random(in: 0...1, using: &random) { await Task.yield() }
        }

        // Nothing is held any more.
        for number in script.waiting.withLock({ $0 }) { script.flags[number].set() }
        var stable = 0
        while stable < 3 {
            for number in script.waiting.withLock({ $0 }) { script.flags[number].set() }
            let quiet = await waitFor("the queue to end (seed \(seed))") {
                for number in script.waiting.withLock({ $0 }) { script.flags[number].set() }
                return rig.detector.started.count == rig.detector.ended.count && !rig.service.isBusy
                    && !rig.service.isRunningAnyJob
            }
            guard quiet else {
                Issue.record(fail("the queue did not end"))
                return
            }
            await Task.yield()
            stable =
                rig.detector.started.count == rig.detector.ended.count && !rig.service.isBusy
                    && !rig.service.isRunningAnyJob ? stable + 1 : 0
        }
        rig.service.libraryChanged()
        _ = await waitFor("the look at the library to end") { !rig.service.isLookingAtTheLibrary }

        // (i) nothing is lost
        for id in owed where live.contains(id) {
            let status = try rig.status(id)
            #expect(
                status != nil && status != ActionsStatus.none,
                fail("meeting \(id) was owed a look, status \(String(describing: status))"))
        }
        for id in ids where !gone.contains(id) {
            #expect(try rig.status(id) != .running, fail("meeting \(id) is left running"))
        }
        // (ii) the same version of the notes is not looked at twice without a reason: only a retry the user asked for,
        // a job a restart left behind or a look that Recently deleted took away owes another look at notes that were read already
        let calls = script.calls.withLock { $0 }
        for id in ids {
            let mine = calls.filter { $0.meeting == id }
            let held = mine.filter(\.held).count
            let versions = Dictionary(grouping: mine.filter { !$0.held }, by: \.notes)
            let allowed = 1 + retries[id, default: 0] + held + trashes[id, default: 0]
            for (_, looks) in versions {
                #expect(
                    looks.count <= allowed,
                    fail(
                        "meeting \(id): the same notes were looked at \(looks.count) times, at most \(allowed) are owed"
                    ))
            }
        }
        // (iii) the board says what the database says
        let stored = Dictionary(
            uniqueKeysWithValues: try rig.store.detectionSummaries().map { ($0.uuid, Self.shown($0.status, $0.count)) })
        for id in ids where !gone.contains(id) {
            let uuid = try rig.uuid(id)
            #expect(rig.service.board.status(of: uuid) == stored[uuid] ?? .none, fail("the board of meeting \(id)"))
        }
    }

    private static func shown(_ status: ActionsStatus, _ count: Int) -> ActionDetectionStatus {
        switch status {
        case .none: .none
        case .needsWriter: .needsWriter(asked: false)
        case .running: .finding
        case .ok: .ready(count: count)
        case .empty: .empty
        case .failed: .failed
        }
    }

    private func rewriteNotes(_ rig: ActionsRig, _ id: Int64) throws {
        _ = try rig.store.beginNotes(id)
        try rig.store.finishNotes(
            id, markdown: "Notes \(UUID())", status: .ok, promptVersion: "1", model: nil, provider: "claude-code",
            providerModel: "claude-sonnet-5-5", droppedCount: 0, generatedAt: Date(timeIntervalSince1970: 3))
    }

    @discardableResult
    private func writeRegeneratedNotes(_ rig: ActionsRig, _ id: Int64) throws -> String {
        let markdown = "Notes regenerated \(UUID())"
        try rig.store.finishNotes(
            id, markdown: markdown, status: .ok, promptVersion: "1", model: nil,
            provider: "claude-code", providerModel: "claude-sonnet-5-5", droppedCount: 0,
            generatedAt: Date(timeIntervalSince1970: 4))
        return markdown
    }
}
