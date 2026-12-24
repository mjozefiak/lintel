import Foundation
import GRDB
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// A job that has already left the queue when the app begins to quit (`stopCapture()`): it starts nothing more, and
/// an automatic one that had sent nothing is written at the next start.
@MainActor
@Suite(.timeLimit(.minutes(10))) struct QuitRunningNotesTests {
    typealias Writer = QuitNotesTests.Writer

    /// Where the job waits while the user quits.
    enum Hold: Sendable, Equatable {
        case nowhere, beforeRead, afterRead
        /// The provider process or the model call with this number.
        case start(Int)
    }

    /// A meeting that is being recorded (its transcript is empty, so it never starts anything), and an earlier one
    /// whose notes job is the one under test.
    private struct Rig {
        let harness: MeetingsHarness
        let plugin: MeetingsPlugin
        let providerGate: ProviderGate
        let process: CountingProviderProcess
        let llm: ScriptedLLM
        let writer: Writer
        let subject: Int64
        let reached: LintelTestSupport.Latch
        let release: LintelTestSupport.Latch

        @MainActor
        var starts: Int { writer == .claude ? process.contentRuns : llm.calls.count }

        @MainActor
        init(
            _ writer: Writer, hold: Hold, utterances: [NotesUtterance] = NotesFixtures.meeting(),
            diarized: Bool = false, chunkTokens: Int? = nil, pickedBinary: URL? = nil,
            stored: @escaping @MainActor (MeetingsPlugin) -> Void = { _ in }
        ) async throws {
            let reached = LintelTestSupport.Latch()
            let release = LintelTestSupport.Latch()
            let providerGate = ProviderGate()
            let process = CountingProviderProcess { call, _ in
                if hold == .start(call) {
                    reached.open()
                    await release.wait("the quit")
                }
                return ProviderFixtures.output(answer: ProviderFixtures.draft)
            }
            let llm = ScriptedLLM { call, messages, maxTokens in
                if hold == .start(call) {
                    reached.open()
                    await release.wait("the quit")
                }
                return try await NotesFake.standard(call, messages, maxTokens)
            }
            let chosen =
                writer == .claude ? ProviderFixtures.chosen : ["plugins.meetings.notesEnabled": .bool(true)]
            let harness = try MeetingsHarness(settings: chosen)
            var system = MeetingsSystem.quiet
            system.makeProviderRunner = { _, _ in
                guard let pickedBinary else { return ProviderFixtures.runner(process, gate: providerGate) }
                return ProviderRunner(
                    system: ProviderSystem(locator: PickedLocator(), process: process),
                    descriptors: [ProviderDescriptor.claudeCode.with(isolationVerified: true)],
                    cachesDirectory: pickedBinary.deletingLastPathComponent(),
                    gate: providerGate, manualBinaryPath: { pickedBinary.path },
                    temporaryDirectory: TestDirectory.root)
            }
            let read = Shared(false)
            let box = Shared<MeetingsPlugin?>(nil)
            let plugin = MeetingsPlugin(
                context: harness.context, authorizer: nil, system: system,
                adjustNotesDependencies: { dependencies in
                    dependencies.lease = LLMLease()
                    dependencies.modelFile = { _ in URL(filePath: "/tmp/lintel-notes-model") }
                    dependencies.makeRuntime = { llm }
                    if let chunkTokens { dependencies.configure = { $0.chunkTokens = chunkTokens } }
                    let load = dependencies.loadDocument
                    dependencies.loadDocument = { store, id in
                        let first = !read.get()
                        read.update { $0 = true }
                        if first, hold == .beforeRead {
                            reached.open()
                            await release.wait("the quit")
                        }
                        let document = try await load(store, id)
                        if first, hold == .afterRead {
                            reached.open()
                            await release.wait("the quit")
                        }
                        return document
                    }
                    let notify = dependencies.notesStored
                    dependencies.notesStored = { id, origin in
                        notify(id, origin)
                        if let plugin = box.get() { stored(plugin) }
                    }
                })
            box.update { $0 = plugin }
            let recorded = Shared<Int64>(0)
            plugin.adjustControllerDependencies = { dependencies in
                dependencies.authorizer = FakeAuthorizer(.granted)
                dependencies.speechModel = { .ready(modelID: "m", folder: URL(filePath: "/tmp/lintel-model")) }
                dependencies.makeSession = { _ in
                    var behaviour = ScriptedSession.Behaviour()
                    behaviour.meetingID = recorded.get()
                    behaviour.outcome = MeetingSessionOutcome(result: .ready, meetingID: behaviour.meetingID)
                    return ScriptedSession(behaviour)
                }
            }
            try await plugin.activate()
            let store = try #require(plugin.library.store)
            let current = try store.insertMeeting(uuid: "now", startedAt: .now, speechModelID: "m", status: .ready)
            recorded.update { $0 = current }
            let subject = try store.insertMeeting(
                uuid: "earlier", startedAt: .now - 3_600, speechModelID: "m", status: .ready)
            if diarized {
                try Self.addTwoSpeakers(to: subject, in: store)
            } else {
                try store.write { db in
                    for utterance in utterances {
                        try db.execute(
                            sql: """
                                INSERT INTO meeting_segment (meeting_id, channel, start_ms, end_ms, text)
                                VALUES (?, ?, ?, ?, ?)
                                """,
                            arguments: [
                                subject, AudioChannel.system.rawValue, utterance.startMs, utterance.startMs + 2_000,
                                utterance.text,
                            ])
                    }
                }
            }
            let controller = try #require(plugin.controller)
            controller.start()
            #expect(await pollUntil("recording") { controller.phase == .recording })

            self.harness = harness
            self.plugin = plugin
            self.providerGate = providerGate
            self.process = process
            self.llm = llm
            self.writer = writer
            self.subject = subject
            self.reached = reached
            self.release = release
        }

        private static func addTwoSpeakers(to id: Int64, in store: MeetingsStore) throws {
            let me = try store.insertSpeaker(meetingID: id, label: SpeakerLabels.me, isSelf: true, channel: .mic)
            let two = try store.insertSpeaker(meetingID: id, label: "Mówca 2", isSelf: false, channel: .system)
            try store.insertSegment(
                meetingID: id, channel: .mic, startMs: 1_000, endMs: 4_000,
                text: "Cześć Marek, czy możesz przygotować ofertę do piątku?", speakerID: me)
            try store.insertSegment(
                meetingID: id, channel: .system, startMs: 5_000, endMs: 9_000,
                text: "Dzień dobry, tu Marek Nowak, przygotuję ofertę do piątku.", speakerID: two)
            try store.write { db in
                try db.execute(
                    sql: "UPDATE meeting SET speaker_mode = 'diarized', duration_ms = 40000 WHERE id = ?",
                    arguments: [id])
            }
        }

        @MainActor
        func idle() async {
            #expect(await pollUntil("notes idle") { !plugin.notes.isBusy })
            await plugin.notes.owedMarksWritten()
        }

        /// Quits while the job waits at its hold, then lets it go on.
        @MainActor
        func quit() async {
            await reached.wait("the job to reach its hold")
            await plugin.stopCapture()
            release.open()
            await idle()
        }

        /// The next start of the app: what is owed has run when this returns.
        @MainActor
        func restart() async throws {
            await plugin.deactivate()
            try await plugin.activate()
            await idle()
        }

        /// The job's meeting: its mark, the status of its notes and their text.
        @MainActor
        func row() throws -> (mark: Int, status: String, markdown: String?) {
            let store = try #require(plugin.library.store)
            return try store.read { db in
                let row = try #require(
                    try Row.fetchOne(
                        db,
                        sql: "SELECT notes_awaiting_model, notes_status, notes_markdown FROM meeting WHERE id = ?",
                        arguments: [subject]))
                return (row["notes_awaiting_model"], row["notes_status"], row["notes_markdown"])
            }
        }
    }

    private func mark(of writer: Writer) -> Int { writer == .claude ? 2 : 1 }

    @Test(arguments: Writer.allCases, [Hold.beforeRead, .afterRead])
    func aJobTakenBeforeQuittingStartsNothingAndIsOwed(_ writer: Writer, _ hold: Hold) async throws {
        let rig = try await Rig(writer, hold: hold)
        rig.plugin.notes.meetingBecameReady(rig.subject)

        await rig.quit()

        #expect(rig.starts == 0)
        #expect(!rig.llm.isLoaded)
        #expect(try rig.row().mark == mark(of: writer))
        #expect(try rig.row().status == "none")

        try await rig.restart()
        #expect(rig.starts > 0)
        await rig.plugin.deactivate()
    }

    /// Before the names pass or before the notes themselves: the process waits for its turn when the user quits.
    @Test(arguments: [false, true])
    func aJobWaitingForTheProviderStartsNothingAndIsOwed(_ diarized: Bool) async throws {
        let rig = try await Rig(.claude, hold: .nowhere, diarized: diarized)
        let busy = LintelTestSupport.Latch()
        let free = LintelTestSupport.Latch()
        let other = Task {
            try await rig.providerGate.withSlot(.claudeCode) {
                busy.open()
                await free.wait("the quit")
            }
        }
        await busy.wait("the slot to be taken")
        rig.plugin.notes.meetingBecameReady(rig.subject)
        #expect(await pollUntil("the job to ask") { rig.plugin.notes.board.phase(of: rig.subject) != .queued })

        await rig.plugin.stopCapture()
        free.open()
        try await other.value
        await rig.idle()

        #expect(rig.starts == 0)
        #expect(try rig.row().mark == 2)
        #expect(try rig.row().status == "none")
        await rig.plugin.deactivate()
    }

    /// The quit comes while `activate()` is on its way to the notes: no process of any kind starts, neither for what
    /// is owed nor to look at the provider's program.
    @Test func quittingDuringActivationStartsNoProcess() async throws {
        let harness = try MeetingsHarness(settings: ProviderFixtures.chosen)
        let seeder = MeetingsPlugin(context: harness.context, authorizer: nil, system: .quiet)
        try await seeder.activate()
        let store = try #require(seeder.library.store)
        let id = try store.insertMeeting(uuid: "owed", startedAt: .now - 3_600, speechModelID: "m", status: .ready)
        try store.insertSegment(
            meetingID: id, channel: .system, startMs: 1_000, endMs: 4_000,
            text: "Zatwierdzamy budżet na marketing bez zmian.")
        try store.markNotesOwed(id, mark: 2)
        await seeder.deactivate()

        let process = CountingProviderProcess()
        var system = MeetingsSystem.quiet
        let gate = ProviderGate()
        system.makeProviderRunner = { _, _ in ProviderFixtures.runner(process, gate: gate) }
        let reached = LintelTestSupport.Latch()
        let release = LintelTestSupport.Latch()
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: nil, system: system,
            adjustActionsDependencies: { dependencies in
                dependencies.isReleased = true
                dependencies.statusesReadPause = {
                    reached.open()
                    await release.wait("the quit")
                }
            })
        let activation = Task { try await plugin.activate() }
        await reached.wait("the activation to reach the actions")
        await plugin.stopCapture()
        release.open()
        try await activation.value

        #expect(await pollUntil("notes idle") { !plugin.notes.isBusy })
        #expect(plugin.ui.model.provider.check == .unknown, "the provider's program was looked at")
        #expect(process.contentRuns == 0 && process.probeRuns == 0)
        let mark = try #require(plugin.library.store).read { db in
            try Int.fetchOne(db, sql: "SELECT notes_awaiting_model FROM meeting WHERE id = ?", arguments: [id])
        }
        #expect(mark == 2)

        await plugin.deactivate()
        try await plugin.activate()
        #expect(await pollUntil("the owed notes") { process.contentRuns == 1 && !plugin.notes.isBusy })
        await plugin.deactivate()
    }

    /// The names pass on this Mac: the model is neither loaded nor asked.
    @Test func theNamesPassOnThisMacStartsNothingAfterQuitting() async throws {
        let rig = try await Rig(.builtIn, hold: .afterRead, diarized: true)
        rig.plugin.notes.meetingBecameReady(rig.subject)

        await rig.quit()

        #expect(rig.starts == 0)
        #expect(!rig.llm.isLoaded)
        #expect(try rig.row().mark == 1)
        #expect(try rig.row().status == "none")
        await rig.plugin.deactivate()
    }

    /// A hand-picked binary that was not checked yet: the check is a process too.
    @Test func aBinaryPickedByHandIsNotCheckedAfterQuitting() async throws {
        let directory = try TestDirectory.make("picked-binary")
        let binary = directory.appending(path: "claude")
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let rig = try await Rig(.claude, hold: .nowhere, pickedBinary: binary)
        // The look at the program at activation is over; its answer names no version, so the program stays unchecked.
        #expect(await pollUntil("the status") { rig.plugin.ui.model.provider.status != nil })
        let before = rig.process.probeRuns
        let busy = LintelTestSupport.Latch()
        let free = LintelTestSupport.Latch()
        let other = Task {
            try await rig.providerGate.withSlot(.claudeCode) {
                busy.open()
                await free.wait("the quit")
            }
        }
        await busy.wait("the slot to be taken")
        rig.plugin.notes.meetingBecameReady(rig.subject)
        #expect(await pollUntil("the job to ask") { rig.plugin.notes.board.phase(of: rig.subject) != .queued })

        await rig.plugin.stopCapture()
        free.open()
        try await other.value
        await rig.idle()

        #expect(rig.process.probeRuns == before && rig.process.contentRuns == 0)
        #expect(try rig.row().mark == 2)
        #expect(try rig.row().status == "none")
        await rig.plugin.deactivate()
    }

    @Test func aClosedGateStartsNothingAndKeepsWhatWasSent() {
        let gate = JobStartGate()
        #expect(gate.send(1))
        #expect(gate.close() == [1])
        #expect(!gate.send(2))
        #expect(!gate.isOpen)
        gate.open()
        #expect(gate.send(2))
        #expect(gate.close() == [1, 2])
    }

    /// The speaker names pass is under way: the notes' process, with the whole transcript, never starts.
    @Test(arguments: Writer.allCases)
    func nothingStartsAfterTheNamesPassThatRunsAtQuit(_ writer: Writer) async throws {
        let rig = try await Rig(writer, hold: .start(1), diarized: true)
        rig.plugin.notes.meetingBecameReady(rig.subject)

        await rig.quit()

        #expect(rig.starts == 1)
        // What has left the Mac is not sent again; what stayed on it is written at the next start.
        #expect(try rig.row().mark == (writer == .claude ? 0 : 1))
        #expect(try rig.row().status == "none")

        try await rig.restart()
        #expect(writer == .claude ? rig.starts == 1 : rig.starts > 1)
        await rig.plugin.deactivate()
    }

    @Test(arguments: Writer.allCases)
    func noFurtherPartStartsAfterQuitting(_ writer: Writer) async throws {
        // Past the provider's input budget; for the model on this Mac a small chunk is enough.
        let utterances = NotesFixtures.filler(count: writer == .claude ? 5_000 : 40)
        let rig = try await Rig(
            writer, hold: .start(1), utterances: utterances, chunkTokens: writer == .claude ? nil : 200)
        rig.plugin.notes.meetingBecameReady(rig.subject)

        await rig.quit()

        #expect(rig.starts == 1)
        let first =
            writer == .claude
            ? String(decoding: rig.process.specs.first?.stdin ?? Data(), as: UTF8.self)
            : NotesFake.lastUser(rig.llm.calls.first?.messages ?? [])
        #expect(!first.contains("punkt numer \(utterances.count - 1) "), "the transcript was not in parts")
        #expect(try rig.row().mark == (writer == .claude ? 0 : 1))
        #expect(try rig.row().status == "none")
        await rig.plugin.deactivate()
    }

    /// The model's last answer arrives after the quit began: the notes are stored and nothing is owed.
    @Test func notesFinishedOnThisMacWhileQuittingAreNotWrittenAgain() async throws {
        let dry = try await Rig(.builtIn, hold: .nowhere)
        dry.plugin.notes.meetingBecameReady(dry.subject)
        await dry.idle()
        let calls = dry.starts
        await dry.plugin.deactivate()

        let rig = try await Rig(.builtIn, hold: .start(calls))
        rig.plugin.notes.meetingBecameReady(rig.subject)
        await rig.quit()

        #expect(try rig.row().status == "ok")
        #expect(try rig.row().mark == 0)
        try await rig.restart()
        #expect(rig.starts == calls)
        await rig.plugin.deactivate()
    }

    @Test func aJobThatStoredItsNotesAsQuittingBeginsOwesNothing() async throws {
        let rig = try await Rig(.builtIn, hold: .nowhere, stored: { $0.notes.stopAccepting() })
        rig.plugin.notes.meetingBecameReady(rig.subject)
        await rig.idle()

        #expect(try rig.row().status == "ok")
        #expect(try rig.row().mark == 0)
        await rig.plugin.deactivate()
    }

    @Test(arguments: Writer.allCases)
    func aRequestedJobCutByQuittingKeepsTheNotesAndOwesNothing(_ writer: Writer) async throws {
        let rig = try await Rig(writer, hold: .afterRead)
        try rig.plugin.library.store?.write { db in
            try db.execute(
                sql: "UPDATE meeting SET notes_markdown = 'Written before', notes_status = 'ok' WHERE id = ?",
                arguments: [rig.subject])
        }
        rig.plugin.notes.regenerate(rig.subject)

        await rig.quit()

        #expect(rig.starts == 0)
        #expect(try rig.row() == (0, "ok", "Written before"))
        await rig.plugin.deactivate()
    }

    /// What was asked while the job ran decides the mark as it does for a waiting one.
    @Test(arguments: [false, true])
    func theRunningJobTheUserAskedAboutIsOwedUnlessItStaysOnThisMac(_ onThisMac: Bool) async throws {
        let rig = try await Rig(.claude, hold: .afterRead)
        let notes = rig.plugin.notes
        notes.meetingBecameReady(rig.subject)
        await rig.reached.wait("the job to read")
        if onThisMac { notes.writeOnThisMac(rig.subject) } else { notes.regenerate(rig.subject) }

        await rig.quit()

        #expect(rig.starts == 0)
        #expect(try rig.row().mark == (onThisMac ? 0 : 2))
        await rig.plugin.deactivate()
    }
}

/// Takes the path the user picked as it is; the runner still looks at the file.
private struct PickedLocator: ProviderLocating {
    func locate(_ descriptor: ProviderDescriptor, manualPath: String?) -> URL? {
        manualPath.map { URL(filePath: $0) }
    }
}
