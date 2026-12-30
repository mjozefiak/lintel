import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

/// The reads of a note's panes: each answers at once, or waits for the test.
@MainActor
private final class PaneGate {
    var holds = false
    let calls = LintelTestSupport.CountLatch()
    private var waiting: [LintelTestSupport.Latch] = []

    func pass() async {
        let latch = LintelTestSupport.Latch()
        if holds { waiting.append(latch) } else { latch.open() }
        calls.increment()
        await latch.wait()
    }

    func answerOldest() {
        if !waiting.isEmpty { waiting.removeFirst().open() }
    }

    func answerNewest() {
        if !waiting.isEmpty { waiting.removeLast().open() }
    }

    func answerAll() {
        holds = false
        while !waiting.isEmpty { answerOldest() }
    }
}

@MainActor
@Suite("Notes: panes and counts read while things change", .timeLimit(.minutes(1)))
struct NotesPanesAndCountsTests {
    @Test("a change while the panes are read reads the text once more", arguments: [false, true])
    func aChangeWhileThePanesAreRead(detached: Bool) async throws {
        let gate = PaneGate()
        let words = Mutex("Words.")
        let rig = SourceStatesRig(
            heads: { item in
                guard case .detached = item else { return [] }
                return [
                    OverlayLayerHead(
                        layerID: "notes", markdown: words.withLock { $0 }, provenance: [], seedSpeakers: [])
                ]
            },
            configure: { environment in
                environment.loadComments = { _, _ in
                    await gate.pass()
                    return .none
                }
            })
        defer {
            gate.answerAll()
            rig.end()
        }
        await rig.start()
        let key = Fixtures.key("meetings", "m1")
        let id: NoteItemID = detached ? .detached(key, startedAtMs: 0) : .live(key)
        rig.model.open(id)
        await rig.model.loadContent(id)
        let document = try #require(rig.model.documents[id])
        try #require(document.selectedLayer?.markdown == "Words.")

        gate.holds = true
        let calls = gate.calls.count
        let read = Task { await rig.model.loadContent(id) }
        await gate.calls.wait(atLeast: calls + 1)
        words.withLock { $0 = "New words." }
        let summary = try #require(rig.meetings.inner.contents[key]).summary
        rig.meetings.inner.contents[key] = NoteContent(
            summary: summary,
            layers: [NoteLayer(id: "transcript", author: .stt, markdown: "New words.", version: "2")],
            speakers: [], details: [])
        await rig.changeAndCompose(rig.meetings)
        gate.answerAll()
        await read.value

        #expect(document.selectedLayer?.markdown == "New words.")
    }

    @Test(
        "a pane whose answer is old ends, and is read again on its own, one read at a time",
        arguments: [false, true])
    func anOldPaneIsReadAgainOnItsOwn(history: Bool) async throws {
        let gate = PaneGate()
        let rig = SourceStatesRig(configure: { environment in
            environment.loadComments = { _, _ in
                if !history { await gate.pass() }
                return .none
            }
            environment.loadHistory = { _, _ in
                if history { await gate.pass() }
                return .none
            }
        })
        defer {
            gate.answerAll()
            rig.end()
        }
        await rig.start()
        let id = NoteItemID.live(Fixtures.key("meetings", "m1"))
        rig.model.open(id)
        await rig.model.loadContent(id)
        func readPane() async {
            if history { await rig.model.loadHistory(for: id) } else { await rig.model.refreshComments(id) }
        }

        gate.holds = true
        let calls = gate.calls.count
        let ended = LintelTestSupport.Latch()
        let first = Task {
            await readPane()
            ended.open()
        }
        await gate.calls.wait(atLeast: calls + 1)
        rig.changes.raise("meetings")
        gate.answerOldest()
        await ended.wait()
        await first.value
        // Read again on its own.
        await gate.calls.wait(atLeast: calls + 2)

        // Another caller's read comes too late as well: it adds no second read on its own.
        let second = Task { await readPane() }
        await gate.calls.wait(atLeast: calls + 3)
        rig.changes.raise("meetings")
        gate.answerNewest()
        await second.value
        for _ in 0..<20 { await Task.yield() }
        #expect(gate.calls.count == calls + 3)

        // The read on its own goes on until one is current, and then stops.
        gate.answerOldest()
        await gate.calls.wait(atLeast: calls + 4)
        gate.answerAll()
        for _ in 0..<20 { await Task.yield() }
        #expect(gate.calls.count == calls + 4)
    }

    @Test("an older answer of the sidebar's numbers does not overwrite a newer one")
    func anOlderCountLoses() async {
        let rig = SourceStatesRig()
        defer {
            rig.voice.answerCounts()
            rig.end()
        }
        await rig.start()
        rig.voice.holdsCounts = true
        let older = Task { await rig.model.refreshCounts() }
        await rig.voice.countReads.wait(atLeast: 1)
        rig.voice.holdsCounts = false
        rig.voice.add("v2")
        await rig.model.refreshCounts()
        let newer = rig.model.explorer.counts
        rig.voice.answerCounts()
        await older.value

        #expect(rig.model.explorer.counts == newer)
    }
}
