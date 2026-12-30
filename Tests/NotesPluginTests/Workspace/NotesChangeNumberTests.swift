import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// The plugin's change number, in the test's hands.
@MainActor
final class ChangeCounter {
    var number = 0
}

/// Meetings with one distinct word each, over a library and a change number only the test moves.
@MainActor
private final class ChangeRig {
    let changes = ChangeCounter()
    let meetings: ScriptedNoteSource
    /// The clock of the moment an emptied list says nothing.
    let quiet = LintelTestSupport.TestClock()
    let model: NotesWorkspaceModel

    static let words = ["kumkwat", "morela", "agrest", "pigwa"]

    static func key(_ word: String) -> NoteKey { Fixtures.key("meetings", word) }
    static func id(_ word: String) -> NoteItemID { .live(key(word)) }

    init() {
        let summaries = Self.words.enumerated().map { index, word in
            Fixtures.summary("meetings", word, secondsAgo: Double(index * 120 + 60), title: "Spotkanie \(word)")
        }
        meetings = ScriptedNoteSource("meetings", items: summaries)
        for summary in summaries {
            meetings.contents[summary.id] = NoteContent(
                summary: summary,
                layers: [
                    NoteLayer(id: "transcript", author: .stt, markdown: "Ustalenia \(summary.id.id).", version: "1")
                ],
                speakers: [], details: [])
        }
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([meetings])), pasteboard: RecordingPasteboard(),
            saver: ScriptedSaver(), now: { Fixtures.epoch }, locale: Locale(identifier: "en_US"))
        environment.clock = quiet
        // The set of sources never changes, and `run()` goes on until it is cancelled.
        environment.sourceSetChanges = { AsyncStream { _ in } }
        environment.changeNumber = { [changes] in changes.number }
        model = NotesWorkspaceModel(environment: environment)
    }

    /// The meeting is deleted at its source and the number goes up; the section is not told yet.
    func delete(_ word: String) {
        meetings.items = meetings.items.filter { $0.id != Self.key(word) }
        meetings.contents[Self.key(word)] = nil
        changes.number += 1
    }

    /// The words of `deleted` that the model still holds.
    func held(of deleted: Set<String>) -> [String] {
        var texts = model.rows.map { $0.summary.title ?? "" }
        texts += model.groups.flatMap(\.rows).map { $0.summary.title ?? "" }
        for document in model.documents.values {
            texts.append(document.summary?.title ?? "")
            texts += document.layers.map(\.markdown)
            texts += document.blocks.map(\.source)
            texts.append(document.markdown ?? "")
        }
        return deleted.filter { word in texts.contains { $0.contains(word) } }.sorted()
    }

    func run() async -> Task<Void, Never> {
        let shown = Latch()
        model.firstReadShown = { shown.open() }
        let run = Task { await model.run() }
        await shown.wait()
        model.firstReadShown = nil
        return run
    }
}

@MainActor
@Suite("Notes: text read before a change is not shown", .timeLimit(.minutes(1)))
struct NotesChangeNumberTests {
    @Test("a list read that ends after a deletion is read again, not shown")
    func heldListRead() async throws {
        let rig = ChangeRig()
        await rig.model.refresh()
        let gate = Gate()
        gate.hold()
        rig.meetings.listGate = gate
        let refresh = Task { await rig.model.refresh() }
        await gate.held.wait(atLeast: 1)
        rig.delete("kumkwat")
        gate.release()
        await refresh.value
        #expect(rig.model.rows.map(\.id.key.id) == ["morela", "agrest", "pigwa"])
    }

    @Test("a note read that ends after a deletion is read again, not shown")
    func heldContentRead() async throws {
        let rig = ChangeRig()
        await rig.model.refresh()
        let gate = Gate()
        gate.hold()
        rig.meetings.contentGate = gate
        rig.model.select(row: ChangeRig.id("kumkwat"))
        let preview = Task { await rig.model.loadPreview(ChangeRig.id("kumkwat")) }
        await gate.held.wait(atLeast: 1)
        rig.delete("kumkwat")
        gate.release()
        await preview.value
        let document = try #require(rig.model.previewDocument)
        #expect(document.phase == .gone)
        #expect(document.layers.isEmpty && document.blocks.isEmpty)
    }

    @Test("off screen the list and the notes are emptied as the section is told, before anything is read")
    func offScreenDropIsAtOnce() async throws {
        let rig = ChangeRig()
        await rig.model.refresh()
        rig.model.open(ChangeRig.id("morela"))
        await rig.model.loadContent(ChangeRig.id("morela"))
        rig.delete("kumkwat")
        rig.model.somethingChanged()
        // Nothing was awaited since.
        #expect(rig.model.rows.isEmpty)
        #expect(rig.model.total == 0)
        #expect(rig.model.currentDocument?.content == nil)
        #expect(rig.model.screen == .blank)
        #expect(rig.model.statusLine == nil)
        #expect(rig.model.statusRight == "")
        #expect(rig.model.showsEncryptionNote)
        #expect(rig.model.currentID == ChangeRig.id("morela"))
        #expect(rig.model.explorer.selection == ChangeRig.id("morela"))
        #expect(
            await waitForObserved("the list and the note") {
                rig.model.rows.count == 3 && rig.model.currentDocument?.phase == .loaded
            })
        #expect(rig.model.screen == .list)
        #expect(rig.model.explorer.selection == ChangeRig.id("morela"))
    }

    @Test("an emptied list says nothing for 150 ms, then that it is being read")
    func quietThenOpening() async throws {
        let rig = ChangeRig()
        await rig.model.refresh()
        let gate = Gate()
        gate.hold(next: 2)
        rig.meetings.listGate = gate
        rig.delete("kumkwat")
        rig.model.somethingChanged()
        await gate.held.wait(atLeast: 1)
        let run = Task { await rig.model.run() }
        await rig.quiet.waitForSleepers(1)
        #expect(rig.model.screen == .blank)
        rig.quiet.advance(by: .milliseconds(149))
        #expect(rig.quiet.sleeperCount == 1)
        #expect(rig.model.screen == .blank)
        rig.quiet.advance(by: .milliseconds(1))
        #expect(await waitForObserved("the sentence") { rig.model.screen == .loading })
        #expect(rig.model.statusLine?.text == "Opening notes…")
        gate.release()
        #expect(await waitForObserved("the list") { rig.model.screen == .list })
        run.cancel()
        await run.value
    }

    @Test("a list never read says at once that it is being read, and stays unread")
    func neverReadStaysUnread() async {
        let rig = ChangeRig()
        rig.changes.number += 1
        rig.model.somethingChanged()
        #expect(rig.model.screen == .loading)
        #expect(rig.meetings.listCalls == 0)
    }

    @Test("on screen nothing is emptied: the section reads again by itself")
    func onScreenNothingIsEmptied() async {
        let rig = ChangeRig()
        let run = await rig.run()
        let reads = rig.meetings.listCalls
        rig.changes.number += 1
        rig.model.somethingChanged()
        #expect(rig.model.rows.count == 4)
        #expect(rig.meetings.listCalls == reads)
        run.cancel()
        await run.value
    }

    @Test("leaving the section drops what a change left behind, while the last read still runs")
    func leftDuringARead() async {
        let rig = ChangeRig()
        let run = await rig.run()
        let gate = Gate()
        gate.hold(next: 8)
        rig.meetings.listGate = gate
        let refresh = Task { await rig.model.refresh() }
        await gate.held.wait(atLeast: 1)
        rig.delete("kumkwat")
        run.cancel()
        #expect(await waitForObserved("the rows to go") { rig.model.rows.isEmpty })
        gate.hold(next: 0)
        gate.release()
        await refresh.value
        await run.value
        #expect(rig.held(of: ["kumkwat"]) == [])
    }

    @Test("leaving the section with nothing changed keeps what is shown")
    func leftWithNothingChanged() async {
        let rig = ChangeRig()
        let run = await rig.run()
        let reads = rig.meetings.listCalls
        run.cancel()
        await run.value
        // What the leaving asked for has run once the main actor has come round.
        await Task { @MainActor in }.value
        #expect(rig.model.rows.count == 4)
        #expect(rig.meetings.listCalls == reads)
    }

    /// Deletions, visits and reads in any order, the telling early or late: whenever the section was told while off
    /// screen, and in the end, nothing deleted is held.
    @Test("random interleavings", arguments: 0..<60 as Range<UInt64>)
    func randomInterleavings(seed: UInt64) async throws {
        var random = SeededRandom(seed: seed)
        let rig = ChangeRig()
        var present = ChangeRig.words
        var deleted: Set<String> = []
        var run: Task<Void, Never>?
        var reads: [Task<Void, Never>] = []
        let listGate = Gate()
        let contentGate = Gate()
        rig.meetings.listGate = listGate
        rig.meetings.contentGate = contentGate
        var untold = false
        await rig.model.refresh()

        for _ in 0..<40 {
            switch random.next(9) {
            case 0:
                if let running = run {
                    running.cancel()
                    run = nil
                } else {
                    run = Task { await rig.model.run() }
                }
            case 1:
                if let word = present.randomElement(using: &random) {
                    rig.model.select(row: ChangeRig.id(word))
                    reads.append(Task { await rig.model.loadPreview(ChangeRig.id(word)) })
                }
            case 2:
                if let word = present.randomElement(using: &random) {
                    rig.model.open(ChangeRig.id(word))
                    reads.append(Task { await rig.model.loadContent(ChangeRig.id(word)) })
                } else {
                    rig.model.closeFullWindow()
                }
            case 3: reads.append(Task { await rig.model.refresh() })
            case 4:
                if present.count > 1, let word = present.randomElement(using: &random) {
                    present.removeAll { $0 == word }
                    deleted.insert(word)
                    rig.delete(word)
                    untold = true
                }
            case 5:
                if untold {
                    untold = false
                    rig.model.somethingChanged()
                }
            case 6: listGate.hold(next: Int(random.next(3)))
            case 7: contentGate.hold(next: Int(random.next(3)))
            default:
                listGate.release()
                contentGate.release()
            }
            for _ in 0..<random.next(4) { await Task.yield() }
        }

        listGate.hold(next: 0)
        contentGate.hold(next: 0)
        listGate.release()
        contentGate.release()
        for read in reads { await read.value }
        run?.cancel()
        await run?.value
        // The last telling, as the plugin would do it.
        rig.changes.number += 1
        rig.model.somethingChanged()
        #expect(rig.held(of: deleted) == [], "seed \(seed), off screen")
        let last = await rig.run()
        #expect(await waitForObserved("the list") { rig.model.rows.count == present.count })
        #expect(rig.held(of: deleted) == [], "seed \(seed), at the return")
        last.cancel()
        await last.value
    }
}

private struct SeededRandom: RandomNumberGenerator {
    var seed: UInt64

    mutating func next() -> UInt64 {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return seed ^ (seed >> 29)
    }

    mutating func next(_ limit: UInt64) -> UInt64 { (next() >> 17) % limit }
}
