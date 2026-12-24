import Foundation
import GRDB
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// The order of quitting is `stopCapture()`, the recording is saved, then `deactivate()`. The recording that
/// `stopCapture()` ends may be `ready` before the plugin is switched off; no notes process starts for it.
@MainActor
@Suite(.timeLimit(.minutes(10))) struct QuitNotesTests {
    enum Writer: CaseIterable { case claude, builtIn }

    /// A plugin that records a meeting the store already holds as `ready`, and counts what writes its notes.
    private struct Rig {
        let harness: MeetingsHarness
        let plugin: MeetingsPlugin
        let ready = LintelTestSupport.Latch()
        let starts: () -> Int
        let meeting = Shared<Int64>(0)

        @MainActor
        init(_ writer: Writer, holdsProvider: Bool = false) async throws {
            let loads = Shared(0)
            let process = CountingProviderProcess { _, _ in
                // Held until the run is cancelled, as quitting does.
                if holdsProvider { try await Task.sleep(for: .seconds(3600)) }
                return ProviderFixtures.output(answer: ProviderFixtures.draft)
            }
            let chosen =
                writer == .claude ? ProviderFixtures.chosen : ["plugins.meetings.notesEnabled": .bool(true)]
            harness = try MeetingsHarness(settings: chosen)
            var system = MeetingsSystem.quiet
            system.makeProviderRunner = { _, _ in ProviderFixtures.runner(process, gate: ProviderGate()) }
            let llm = ScriptedLLM { _, _, _ in
                loads.update { $0 += 1 }
                return GenerationResult(text: ProviderFixtures.draft, stoppedByTokenLimit: false)
            }
            plugin = MeetingsPlugin(
                context: harness.context, authorizer: nil, system: system,
                adjustNotesDependencies: { dependencies in
                    dependencies.modelFile = { _ in URL(filePath: "/tmp/lintel-notes-model") }
                    dependencies.makeRuntime = { llm }
                })
            starts = { writer == .claude ? process.contentRuns : loads.get() }
            let meeting = meeting
            plugin.adjustControllerDependencies = { dependencies in
                dependencies.authorizer = FakeAuthorizer(.granted)
                dependencies.speechModel = { .ready(modelID: "m", folder: URL(filePath: "/tmp/lintel-model")) }
                dependencies.makeSession = { _ in
                    var behaviour = ScriptedSession.Behaviour()
                    behaviour.meetingID = meeting.get()
                    behaviour.outcome = MeetingSessionOutcome(result: .ready, meetingID: behaviour.meetingID)
                    return ScriptedSession(behaviour)
                }
            }
            try await plugin.activate()
            let store = try #require(plugin.library.store)
            let id = try store.insertMeeting(uuid: "quit", startedAt: .now, speechModelID: "m", status: .ready)
            for utterance in NotesFixtures.meeting() {
                try store.insertSegment(
                    meetingID: id, channel: .system, startMs: utterance.startMs, endMs: utterance.startMs + 2_000,
                    text: utterance.text)
            }
            meeting.update { $0 = id }
            let whenReady = plugin.library.onMeetingReady
            plugin.library.onMeetingReady = { [ready] id in
                whenReady?(id)
                ready.open()
            }
            let controller = try #require(plugin.controller)
            controller.start()
            #expect(await pollUntil("recording") { controller.phase == .recording })
        }

        /// Quitting as the app does it, with the meeting ready before the plugin is switched off.
        @MainActor
        func quit() async {
            await plugin.stopCapture()
            await ready.wait()
            // Whatever was queued has run by now.
            #expect(await pollUntil("notes idle") { !plugin.notes.isBusy })
            await plugin.deactivate()
        }
    }

    @Test(arguments: Writer.allCases)
    func noNotesStartForTheMeetingThatQuittingEnds(_ writer: Writer) async throws {
        let rig = try await Rig(writer)

        await rig.quit()
        #expect(rig.starts() == 0)

        // The next start writes them.
        try await rig.plugin.activate()
        #expect(await pollUntil("notes written") { rig.starts() > 0 && !rig.plugin.notes.isBusy })
        await rig.plugin.deactivate()
    }

    /// The choice as it is at the next start decides, and a meeting is not owed for ever.
    @Test func aMeetingIsNotSentAfterTheProviderWasSwitchedOff() async throws {
        let rig = try await Rig(.claude)
        await rig.quit()
        rig.harness.context.settings.removeValue(for: "notesProvider")

        try await rig.plugin.activate()
        #expect(await pollUntil("notes idle") { !rig.plugin.notes.isBusy })

        #expect(rig.starts() == 0)
        #expect(try marks(rig) == 0)
        await rig.plugin.deactivate()
    }

    private func marks(_ rig: Rig) throws -> Int {
        let store = try #require(rig.plugin.library.store)
        return try store.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM meeting WHERE notes_awaiting_model != 0") ?? -1
        }
    }

    /// The next start of the app: what it queued has run, or one more process is held by the fake, when this returns.
    private func restart(_ rig: Rig) async throws {
        let before = rig.starts()
        try await rig.plugin.activate()
        #expect(await pollUntil("notes settled") { !rig.plugin.notes.isBusy || rig.starts() > before })
    }

    private func quitAgain(_ rig: Rig) async {
        await rig.plugin.stopCapture()
        await rig.plugin.deactivate()
    }

    /// Quitting while the provider writes: the transcript has left once, and no later start sends it again.
    @Test func aMeetingIsSentAtMostOnceAcrossRestarts() async throws {
        let rig = try await Rig(.claude, holdsProvider: true)
        await rig.quit()
        #expect(rig.starts() == 0)

        var sent: [Int] = []
        for start in 1...4 {
            try await restart(rig)
            if start == 1 { #expect(await pollUntil("the provider to be writing") { rig.starts() == 1 }) }
            sent.append(rig.starts())
            await quitAgain(rig)
        }

        #expect(sent == [1, 1, 1, 1])
    }

    enum Removal: CaseIterable {
        case trashed, trashedAndRestored, trashedAllAndRestored, trashedAllAndRestoredAsABatch,
            restoredAfterAStart, deletedForGood
    }

    private static let key = NoteKey(pluginID: "meetings", id: "quit")

    /// Removed before the next start, through the source Recently deleted in the app uses.
    @Test(arguments: Removal.allCases)
    func aMeetingRemovedBeforeTheNextStartIsNotSent(_ removal: Removal) async throws {
        let rig = try await Rig(.claude)
        await rig.plugin.stopCapture()
        await rig.ready.wait()
        await rig.plugin.notes.owedMarksWritten()
        let source = rig.plugin.noteSource
        switch removal {
        case .trashed, .restoredAfterAStart:
            try await source.trash(Self.key)
        case .trashedAndRestored:
            try await source.trash(Self.key)
            #expect(try await source.restore([Self.key]).isEmpty)
        case .trashedAllAndRestored:
            #expect(try await source.trashAll(at: .now).moved == 1)
            #expect(try await source.restore([Self.key]).isEmpty)
        case .trashedAllAndRestoredAsABatch:
            let batch = try await source.trashAll(at: .now)
            #expect(try await source.restoreBatch(deletedAt: batch.deletedAt) == 1)
        case .deletedForGood:
            try #require(rig.plugin.library.store).deleteMeetings([rig.meeting.get()])
        }
        await rig.plugin.deactivate()

        try await restart(rig)
        if removal == .restoredAfterAStart {
            #expect(try await rig.plugin.noteSource.restore([Self.key]).isEmpty)
        }
        await quitAgain(rig)
        try await restart(rig)

        #expect(rig.starts() == 0)
        await rig.plugin.deactivate()
    }

    /// Removed after the start that sends it, and put back: it left once and does not leave again.
    @Test(arguments: [false, true])
    func aMeetingRemovedWhileItIsBeingSentIsNotSentAgain(_ all: Bool) async throws {
        let rig = try await Rig(.claude, holdsProvider: true)
        await rig.quit()
        try await restart(rig)
        #expect(await pollUntil("the provider to be writing") { rig.starts() == 1 })

        let source = rig.plugin.noteSource
        if all {
            let batch = try await source.trashAll(at: .now)
            #expect(await pollUntil("the job ends") { !rig.plugin.notes.isBusy })
            #expect(try await source.restoreBatch(deletedAt: batch.deletedAt) == 1)
        } else {
            try await source.trash(Self.key)
            #expect(await pollUntil("the job ends") { !rig.plugin.notes.isBusy })
            #expect(try await source.restore([Self.key]).isEmpty)
        }
        await quitAgain(rig)
        try await restart(rig)
        await quitAgain(rig)
        try await restart(rig)

        #expect(rig.starts() == 1)
        await rig.plugin.deactivate()
    }

    /// A job Lintel queued and the user then asked about is still owed; one moved to this Mac is not.
    @Test(arguments: [false, true])
    func aQueuedJobTheUserAskedAboutIsOwedUnlessItStaysOnThisMac(_ onThisMac: Bool) async throws {
        let rig = try await Rig(.claude)
        let id = rig.meeting.get()
        let notes = rig.plugin.notes

        // No suspension between these: the job is still waiting.
        notes.meetingBecameReady(id)
        if onThisMac { notes.writeOnThisMac(id) } else { notes.regenerate(id) }
        notes.stopAccepting()
        await notes.owedMarksWritten()

        #expect(try marks(rig) == (onThisMac ? 0 : 1))
        await rig.plugin.deactivate()
    }

    /// Written meanwhile by hand or by an older version: nothing is sent and nothing is overwritten.
    @Test func aMeetingThatHasNotesByThenIsNotSent() async throws {
        let rig = try await Rig(.claude)
        await rig.plugin.stopCapture()
        await rig.ready.wait()
        let id = rig.meeting.get()
        try rig.plugin.library.store?.write { db in
            try db.execute(
                sql: "UPDATE meeting SET notes_markdown = 'Written before', notes_status = 'ok' WHERE id = ?",
                arguments: [id])
        }
        await rig.plugin.deactivate()

        try await restart(rig)

        #expect(rig.starts() == 0)
        let store = try #require(rig.plugin.library.store)
        let text = try store.read { db in
            try String.fetchOne(db, sql: "SELECT notes_markdown FROM meeting WHERE id = ?", arguments: [id])
        }
        #expect(text == "Written before")
        await rig.plugin.deactivate()
    }

    /// This build has one notes provider; 3 stands for a mark made while another was chosen.
    @Test func aMeetingOwedToAnotherProviderIsNotSent() async throws {
        let rig = try await Rig(.claude)
        await rig.plugin.stopCapture()
        await rig.ready.wait()
        await rig.plugin.notes.owedMarksWritten()
        let id = rig.meeting.get()
        try rig.plugin.library.store?.write { db in
            try db.execute(sql: "UPDATE meeting SET notes_awaiting_model = 3 WHERE id = ?", arguments: [id])
        }
        await rig.plugin.deactivate()

        try await restart(rig)

        #expect(rig.starts() == 0)
        #expect(try marks(rig) == 0)
        await rig.plugin.deactivate()
    }
}
