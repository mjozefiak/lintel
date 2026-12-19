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
/// at twice without a reason, (iii) the board says what the database says. A failure names the seed and the events.
@MainActor @Suite struct ActionsRandomEventsTests {
    private enum Event: CustomStringConvertible {
        case notes(Int)
        case newNotes(Int)
        case retry(Int)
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
    }

    private final class Script: Sendable {
        let holds: [Bool]
        let fails: [Bool]
        let calls = Mutex<[Call]>([])
        let waiting = Mutex<Set<Int>>([])
        let flags: [Flag]
        let count = CountLatch()

        init(seed: UInt64) {
            var random = QueueSeed(seed: seed ^ 0xA5A5)
            holds = (0..<80).map { _ in Int.random(in: 0..<100, using: &random) < 22 }
            fails = (0..<80).map { _ in Int.random(in: 0..<100, using: &random) < 25 }
            flags = (0..<80).map { _ in Flag() }
        }

        func detect(_ material: ActionsMaterial) async throws(ActionsDetectionFailure) -> ActionsDetection {
            let number = min(count.increment(), 79)
            let held = holds[number]
            calls.withLock { $0.append(Call(number: number, meeting: material.document.id, held: held)) }
            if held {
                waiting.withLock { _ = $0.insert(number) }
                let flag = flags[number]
                _ = await Task.detached { await flag.wait() }.value
                waiting.withLock { _ = $0.remove(number) }
            }
            if fails[number] && !held { throw .writerFailed }
            return ActionsFixtureSet.detection(for: material)
        }
    }

    @Test(arguments: 0..<12)
    func theQueueKeepsItsRulesInEveryOrderOfEvents(batch: Int) async throws {
        for index in 0..<25 { try await sequence(seed: UInt64(batch * 1000 + index)) }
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
        await rig.service.start()
        var ids: [Int64] = []
        for _ in 0..<3 { ids.append(try await rig.meeting()) }
        var live = Set(ids)
        var gone = Set<Int64>()
        var owed = Set<Int64>()
        var retries: [Int64: Int] = [:]
        var rewrites: [Int64: Int] = [:]
        var boundary = 0
        var trace: [Event] = []

        func fail(_ what: String) -> Comment {
            Comment(
                rawValue:
                    "seed \(seed): \(what); events \(trace); calls \(script.calls.withLock { $0.map { "\($0.number):m\($0.meeting)\($0.held ? "H" : "")" } })"
            )
        }

        for _ in 0..<14 {
            let pick = Int.random(in: 0..<100, using: &random)
            let m = Int.random(in: 0..<3, using: &random)
            let id = ids[m]
            let event: Event
            switch pick {
            case 0..<22: event = .notes(m)
            case 22..<30: event = .newNotes(m)
            case 30..<42: event = .retry(m)
            case 42..<50: event = .trash(m)
            case 50..<60: event = .restore(m)
            case 60..<63: event = .delete(m)
            case 63..<72: event = .restart
            case 72..<82: event = .lateEnd
            default: event = .yield(Int.random(in: 1...3, using: &random))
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
                rewrites[id, default: 0] += 1
                rig.notesStored(id)
                owed.insert(id)
            case .retry:
                guard !gone.contains(id) else {
                    ran = false
                    break
                }
                if await rig.service.retry(id) { retries[id, default: 0] += 1 }
            case .trash:
                guard live.contains(id) else {
                    ran = false
                    break
                }
                _ = try rig.store.trash(uuid: rig.uuid(id), at: .now)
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
                // Only while the running job is held: then it is the one the shutdown cannot stop.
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
            for _ in 0..<Int.random(in: 0...2, using: &random) { await Task.yield() }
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
        // (ii) the same notes are not looked at twice without a reason
        let calls = script.calls.withLock { $0 }
        for id in ids {
            let mine = calls.filter { $0.meeting == id }
            let held = mine.filter(\.held).count
            let counted = mine.count - held
            let allowed = 1 + retries[id, default: 0] + rewrites[id, default: 0] + held
            #expect(
                counted <= allowed, fail("meeting \(id) was looked at \(counted) times, at most \(allowed) are owed"))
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
}
