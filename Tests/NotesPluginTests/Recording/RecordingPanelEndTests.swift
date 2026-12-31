import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// LIN-145, the end of a recording: what the panel says while the meeting is processed, how it gives way to the
/// preview, and what becomes of the typed text when the recording is thrown away.
extension RecordingPanelTests {
    private func details(
        _ stage: LiveRecordingDetails.Stage?, lowDisk: Bool = false
    ) -> LiveRecordingDetails {
        var details = LiveRecordingDetails()
        details.stage = stage
        details.endedForLowDisk = lowDisk
        return details
    }

    private var processing: LiveRecordingStatus {
        .processing(key: NoteKey(pluginID: "meetings", id: "m1"), progress: nil)
    }

    // MARK: While the meeting is processed

    @Test func theEndTakesTheReminderAndTheButtonAway() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        let model = model(r, recorder)
        _ = try await panelPad(r, model)
        var recording = LiveRecordingDetails()
        recording.remindsToTellOthers = true
        recording.writesNotes = true
        model.recording.take(recording)
        #expect(model.recordingPanel?.recording?.remindsToTellOthers == true)
        #expect(model.recordingPanel?.recording?.endTitle != nil)
        // The details of the recording can still be the last ones when the status already says it ended.
        model.recording.take(processing)
        #expect(model.recordingPanel?.recording?.remindsToTellOthers == false)
        #expect(model.recordingPanel?.recording?.endTitle == nil)
        #expect(model.recordingPanel?.recording?.since == r.rig.started)
        #expect(model.recordingPanel?.ring == .work)
    }

    @Test func theNumberOfPiecesComesFromTheDetailsOnly() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        model.recording.take(processing)
        #expect(model.recordingPanel?.title == "Saving the meeting")
        model.recording.take(details(.saving))
        #expect(model.recordingPanel?.title == "Saving the meeting")
        for count in [1, 2, 5, 22] {
            model.recording.take(details(.transcribing(remaining: count)))
            #expect(model.recordingPanel?.title == "Transcribing, \(count) left")
        }
        model.recording.take(details(.transcribing(remaining: 0)))
        #expect(model.recordingPanel?.title == "Transcribing")
        model.recording.take(details(.recognisingSpeakers))
        #expect(model.recordingPanel?.title == "Processing: recognising speakers…")
    }

    @Test func voiceOverHearsAStageOnceAndNotEveryNumber() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        _ = try await panelPad(r, model)
        said.sentences = []
        model.recording.take(processing)
        model.recording.take(details(.saving))
        model.recording.take(details(.transcribing(remaining: 3)))
        model.recording.take(details(.transcribing(remaining: 2)))
        model.recording.take(details(.transcribing(remaining: 1)))
        #expect(said.sentences == ["Saving the meeting", "Transcribing, 3 left"])
    }

    /// The Polish forms, read from the catalog the app is built from.
    @Test func thePolishNumberHasItsForm() throws {
        var folder = URL(filePath: #filePath).deletingLastPathComponent()
        while folder.path != "/",
            !FileManager.default.fileExists(atPath: folder.appending(path: "Package.swift").path)
        {
            folder = folder.deletingLastPathComponent()
        }
        let data = try Data(contentsOf: folder.appending(path: "Resources/Localizable.xcstrings"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: Any])
        let entry = try #require(strings["Transcribing, %lld left"] as? [String: Any])
        let languages = try #require(entry["localizations"] as? [String: Any])
        let polish = try #require(languages["pl"] as? [String: Any])
        let variations = try #require(polish["variations"] as? [String: Any])
        let forms = try #require(variations["plural"] as? [String: [String: [String: String]]])
        // CLDR's rule for Polish integers.
        func category(_ count: Int) -> String {
            if count == 1 { return "one" }
            if (2...4).contains(count % 10), !(12...14).contains(count % 100) { return "few" }
            return "many"
        }
        let shown = [1, 2, 5, 22].map { count in
            forms[category(count)]?["stringUnit"]?["value"]?.replacingOccurrences(of: "%lld", with: "\(count)")
        }
        #expect(
            shown == [
                "Transkrybuję, został 1", "Transkrybuję, zostały 2", "Transkrybuję, zostało 5",
                "Transkrybuję, zostały 22",
            ])
    }

    @Test func aLowDiskIsSaidOnce() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        _ = try await panelPad(r, model)
        said.sentences = []
        let sentence = "Disk space ran low, so the recording ended."
        model.recording.take(processing)
        model.recording.take(details(.saving, lowDisk: true))
        let panel = try #require(model.recordingPanel)
        #expect(panel.diskLine == sentence)
        #expect(panel.title != sentence)
        #expect(panel.detail == nil)
        model.recording.take(details(.saving, lowDisk: true))
        model.recording.take(processing)
        #expect(said.sentences.filter { $0.contains(sentence) }.count == 1)
    }

    // MARK: Ready

    @Test func theReadyMeetingGetsTodaysPreviewOnItsNotes() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        let document = try #require(model.previewDocument)
        type(pad, "typed while recording")
        model.recording.take(processing)
        model.recording.take(.idle)
        #expect(model.recordingPanel == nil)
        #expect(model.explorer.selection == .live(r.key))
        #expect(model.previewTab == .notes)
        #expect(model.previewDocument === document, "the same document: nothing is read anew, so nothing flickers")
        #expect(document.myNotes === pad)
    }

    @Test func whoeverIsTypingKeepsTheFieldWhenTheMeetingIsReady() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        let pad = try await panelPad(r, model)
        model.recording.take(processing)
        said.typing = true
        type(pad, "typed while it is transcribed")
        model.recording.take(.idle)
        #expect(model.previewTab == .mine)
        #expect(model.previewDocument?.myNotes === pad)
    }

    @Test func notesThatArriveLaterNeverMoveWhoeverStayedOnMyNotes() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        let pad = try await panelPad(r, model)
        model.recording.take(processing)
        said.typing = true
        type(pad, "typed while it is transcribed")
        model.recording.take(.idle)
        said.typing = false
        r.publish([], state: .writing(done: 0, of: 0))
        await model.refresh()
        r.publish([r.rig.layer("Ship it.")])
        await model.refresh()
        #expect(model.previewDocument?.state == .ready)
        #expect(model.previewTab == .mine)
        #expect(model.previewDocument?.myNotes === pad)
    }

    @Test(arguments: [false, true])
    func onlyWithNoteWritingOnDoesAnythingSayTheNotesAreWritten(writesNotes: Bool) async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        var saving = details(.saving)
        saving.writesNotes = writesNotes
        model.recording.take(saving)
        model.recording.take(processing)
        r.publish([], state: .processing)
        await model.refresh()
        model.recording.take(.idle)
        // The recorder is done before the library is read again.
        let early = try #require(model.previewDocument)
        #expect(early.state == .processing)
        #expect(model.previewTab == .notes)
        #expect(model.previewNotice(early) == (writesNotes ? .writing : .noText))
        guard !writesNotes else { return }
        r.publish([], state: .ready)
        await model.refresh()
        let document = try #require(model.previewDocument)
        #expect(model.previewNotice(document) == .notesOff(canWrite: model.canRetryNotes(document.id)))
    }

    @Test func aMeetingThatIsReadyNeverTakesTheChoice() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        publishOther(r)
        _ = try await panelPad(r, model)
        model.recording.take(processing)
        model.select(row: .live(other))
        said.typing = true
        model.recording.take(.idle)
        #expect(model.explorer.selection == .live(other))
        #expect(model.previewTab == .notes)
    }

    @Test func openingAProcessedMeetingKeepsItsPanel() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        publishOther(r)
        _ = try await panelPad(r, model)
        model.recording.take(processing)
        model.select(row: .live(other))
        model.open(.live(r.key))
        #expect(!model.isFullWindow)
        #expect(model.recordingPanel != nil)
    }

    @Test func typedTextSurvivesClosingTheWindowWhileSaving() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        model.recording.take(processing)
        type(pad, "typed while it is saved")
        await r.registry.flushAll()
        #expect(try mine(r) == "typed while it is saved")
    }

    // MARK: The recorder and the section

    @Test func aRecorderThatComesAfterTheViewIsFollowed() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        @MainActor final class Box { var recorder: (any LiveRecorder)? }
        let box = Box()
        let (changes, signal) = AsyncStream.makeStream(of: Void.self)
        var environment = NotesWorkspaceModel.Environment(library: r.library, pasteboard: RecordingPasteboard())
        environment.liveRecorder = { box.recorder }
        environment.sourceSetChanges = { changes }
        let model = NotesWorkspaceModel(environment: environment)
        model.recording.isTyping = { false }
        model.recording.announce = { _ in }
        publishRecording(r)
        await model.refresh()
        let follow = Task { await model.recording.follow() }
        recorder.set(running(r))
        box.recorder = recorder
        signal.yield()
        await waitUntil { model.recording.key == r.key }
        #expect(model.recordingPanel?.recording?.key == r.key)
        follow.cancel()
        await follow.value
    }

    @Test func leavingTheSectionAndComingBackKeepsTheNoteAndTheChoice() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        let model = model(r, recorder)
        publishOther(r)
        publishRecording(r)
        await model.refresh()
        recorder.set(running(r))
        let first = Task { await model.recording.follow() }
        await waitUntil { model.recording.key == r.key }
        await model.loadRecordingNotes(.live(r.key))
        let pad = try #require(model.previewDocument?.myNotes)
        type(pad, "before leaving")
        first.cancel()
        await first.value
        #expect(model.recording.content == nil, "nobody follows, so nothing is claimed")
        model.select(row: .live(other))
        await written(pad)
        #expect(try mine(r) == "before leaving")
        let second = Task { await model.recording.follow() }
        await waitUntil { model.recording.key == r.key }
        #expect(model.explorer.selection == .live(other), "coming back takes no choice")
        model.select(row: .live(r.key))
        await model.loadRecordingNotes(.live(r.key))
        #expect(model.previewDocument?.myNotes?.text == "before leaving")
        second.cancel()
        await second.value
        #expect(recorder.stops.isEmpty)
    }

    // MARK: A recording that is thrown away

    private var thrownAway: LiveRecordingStatus {
        .failed(key: NoteKey(pluginID: "meetings", id: "m1"), reason: .discarded)
    }

    /// Meetings removes a silent short meeting: the source no longer has it.
    private func remove(_ r: ReconRig) {
        r.source.items = r.source.items.filter { $0.id != r.key }
        r.source.contents[r.key] = nil
        r.source.existing = Set(r.source.items.map(\.id))
    }

    private func manualNotes(_ r: ReconRig) throws -> [(title: String?, body: String)] {
        try r.store.manualOverlays().map { record in
            let document = try #require(try r.store.liveDocument(key: record.key, layer: NotesStore.manualLayer))
            return (record.title, try r.store.headRevision(of: document.id)?.body ?? "")
        }
    }

    private func copies(_ r: ReconRig) throws -> Int {
        try r.store.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note_doc WHERE key = ?", arguments: [r.key.rawValue]) ?? 0
        }
    }

    private func discard(_ r: ReconRig, _ model: NotesWorkspaceModel) async {
        remove(r)
        model.recording.take(thrownAway)
        await model.discarding?.value
    }

    private func title(_ r: ReconRig, _ model: NotesWorkspaceModel) -> String {
        "Notes from \(model.presentation.longDay(r.rig.started)), \(model.presentation.time(r.rig.started))"
    }

    @Test func theTypedTextBecomesANewNoteAndTheCopyGoes() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        let manual = try r.store.createManualNote(body: "an older note", now: r.rig.started)
        let pad = try await panelPad(r, model)
        // Words of the meeting and of Lintel's notes: none of them may move.
        r.publish([r.rig.layer("Lintel wrote this.")], state: .recording)
        type(pad, "typed in the meeting\nand a last line")
        model.recording.take(processing)
        await discard(r, model)

        let notes = try manualNotes(r)
        #expect(notes.count == 2)
        #expect(notes.contains { $0.body == "an older note" && $0.title == nil }, "nothing is added to a note")
        let made = try #require(notes.first { $0.title != nil })
        #expect(made.title == title(r, model))
        #expect(made.body == "typed in the meeting\nand a last line")
        #expect(try copies(r) == 0)
        let key = try #require(model.explorer.selection?.key)
        #expect(key.pluginID == NotesStore.manualPluginID)
        #expect(key != manual)
        let document = try #require(try r.store.liveDocument(key: key, layer: NotesStore.manualLayer))
        #expect(try r.store.revisions(of: document.id).count == 1, "written once")
        #expect(model.recordingPanel == nil)
        #expect(model.strips.map(\.text) == ["Nothing heard"])
        #expect(model.explorerStrips.map(\.text) == ["Nothing heard"])
        model.select(row: .live(manual))
        #expect(model.strips.isEmpty)
    }

    /// A write that runs and newer text behind it: the note gets the newest.
    @Test func theLastCharactersAreSavedFirst() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        type(pad, "abc")
        let writing = Task { await pad.flush() }
        type(pad, "abcdef")
        model.recording.take(processing)
        await discard(r, model)
        await writing.value
        #expect(try manualNotes(r).map(\.body) == ["abcdef"])
        #expect(try copies(r) == 0)
    }

    /// The new note holds the lines as the field had them, so it looks like a note the same lines were typed into.
    @Test(arguments: [
        "first line\nsecond line", "- a\n- b\n1. c\n```\nx\n\ny\n```", "first\n\nsecond\n\n\nthird",
        "* starred at the start\n# not a heading for the user\n#tag",
    ])
    func theLinesAreKeptAsTheyWereTyped(typed: String) async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        type(pad, typed)
        await discard(r, model)
        let made = try #require(try manualNotes(r).first)
        #expect(made.body == typed)
        let ordinary = try r.store.createManualNote(body: typed, now: r.rig.started)
        let document = try #require(try r.store.liveDocument(key: ordinary, layer: NotesStore.manualLayer))
        #expect(made.body == (try r.store.headRevision(of: document.id)?.body))
    }

    @Test func nothingCanBeAddedThroughTheFieldAfterwards() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        type(pad, "kept")
        await discard(r, model)
        type(pad, "kept and a late key")
        await pad.flush()
        await r.registry.flushAll()
        #expect(pad.text == "kept")
        #expect(r.registry.openWriters(of: r.key).isEmpty)
        #expect(try copies(r) == 0)
        #expect(try manualNotes(r).map(\.body) == ["kept"])
    }

    @Test func theRecordingLeftByTheListFirstStillGivesTheNote() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        publishOther(r)
        let pad = try await panelPad(r, model)
        type(pad, "the list was faster")
        model.recording.take(processing)
        // The source says it has the meeting, as it does while it records.
        await model.refresh()
        remove(r)
        await model.refresh()
        #expect(model.explorer.selection == .live(other))
        model.recording.take(thrownAway)
        await model.discarding?.value
        #expect(model.explorer.selection?.key.pluginID == NotesStore.manualPluginID)
        #expect(try manualNotes(r).map(\.body) == ["the list was faster"])
        #expect(try copies(r) == 0)
    }

    @Test func somebodyWhoChoseAnotherNoteStaysThere() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        publishOther(r)
        let pad = try await panelPad(r, model)
        type(pad, "typed, then left")
        model.recording.take(processing)
        model.select(row: .live(other))
        await discard(r, model)
        await model.refresh()
        #expect(model.explorer.selection == .live(other))
        #expect(model.strips.isEmpty)
        #expect(model.recordingPanel == nil)
        #expect(try manualNotes(r).map(\.body) == ["typed, then left"])
        #expect(try copies(r) == 0)
    }

    @Test(arguments: ["", "  \n\n "]) func noTextMakesNoNote(typed: String) async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        let pad = try await panelPad(r, model)
        if !typed.isEmpty {
            type(pad, "x")
            await pad.flush()
            type(pad, typed)
        }
        model.recording.take(processing)
        said.sentences = []
        await discard(r, model)
        #expect(try manualNotes(r).isEmpty)
        #expect(try copies(r) == 0)
        let panel = try #require(model.recordingPanel)
        #expect(panel.title == "Nothing heard")
        #expect(panel.recording == nil)
        #expect(panel.fix == nil)
        #expect(said.sentences == ["Nothing heard"])
    }

    @Test(arguments: [false, true])
    func theRemovalIsSaidOnlyWhenConfirmed(confirmed: Bool) async throws {
        let r = try ReconRig()
        let said = Said()
        let recorder = PanelRecorder()
        if confirmed { recorder.removed = [r.key] }
        let model = model(r, recorder, said)
        _ = try await panelPad(r, model)
        model.recording.take(processing)
        said.sentences = []
        await discard(r, model)
        let panel = try #require(model.recordingPanel)
        let sentence = confirmed ? "Nothing was heard, so the recording was removed." : "Nothing heard"
        #expect(panel.title == sentence)
        #expect(panel.detail == nil, "nothing was typed, so there are no notes to speak of")
        #expect(said.sentences == [sentence])
    }

    @Test(arguments: [false, true])
    func overTheTypedNoteTheNotesStayOnlyWithTheRemoval(confirmed: Bool) async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        if confirmed { recorder.removed = [r.key] }
        let model = model(r, recorder)
        publishOther(r)
        let pad = try await panelPad(r, model)
        type(pad, "typed in the meeting")
        model.recording.take(processing)
        await discard(r, model)
        let strip = try #require(model.strips.first)
        #expect(model.strips.count == 1)
        #expect(strip.text == (confirmed ? "Nothing was heard, so the recording was removed." : "Nothing heard"))
        #expect(strip.detail == (confirmed ? "Your notes stay." : nil))
        #expect(strip.tone == .attention)
        #expect(model.explorerStrips == [strip])
        model.select(row: .live(other))
        #expect(model.strips.isEmpty, "it is about the note it stands over")
    }

    /// The copy stays, and nothing says whether something was typed.
    @Test func aConfirmedRemovalWithACopyThatStaysSaysNothingAboutNotes() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        recorder.removed = [r.key]
        let model = model(r, recorder)
        let pad = try await panelPad(r, model)
        type(pad, "typed")
        await pad.flush()
        try r.store.write { db in
            try db.execute(
                sql: "CREATE TRIGGER fail_here BEFORE DELETE ON note_doc BEGIN SELECT RAISE(ABORT, 'fail'); END")
        }
        model.recording.take(processing)
        await discard(r, model)
        let strip = try #require(model.strips.first { $0.id == "feedback" })
        #expect(strip.text == "Nothing was heard, so the recording was removed.")
        #expect(strip.detail == nil)
    }

    @Test(arguments: [
        ("Nothing was heard, so the recording was removed.", "Nic nie usłyszano, więc nagranie zostało usunięte."),
        ("Your notes stay.", "Twoje notatki zostają."),
    ])
    func theSentencesOfARemovedRecordingInTheCatalog(english: String, polish: String) throws {
        var folder = URL(filePath: #filePath).deletingLastPathComponent()
        while folder.path != "/",
            !FileManager.default.fileExists(atPath: folder.appending(path: "Package.swift").path)
        {
            folder = folder.deletingLastPathComponent()
        }
        let data = try Data(contentsOf: folder.appending(path: "Resources/Localizable.xcstrings"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: Any])
        let entry = try #require(strings[english] as? [String: Any])
        let languages = try #require(entry["localizations"] as? [String: [String: [String: String]]])
        #expect(languages["en"]?["stringUnit"]?["value"] == english)
        #expect(languages["pl"]?["stringUnit"]?["value"] == polish)
    }

    /// Neither half of the step happens without the other, so an interrupted one never leaves two of the text.
    @Test(arguments: [
        "BEFORE INSERT ON note_doc WHEN NEW.source_plugin_id = 'notes'", "BEFORE DELETE ON note_doc",
    ]) func aFailureKeepsTheCopyAndMakesNoNote(event: String) async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        type(pad, "must not be lost")
        await pad.flush()
        try r.store.write { db in
            try db.execute(sql: "CREATE TRIGGER fail_here \(event) BEGIN SELECT RAISE(ABORT, 'fail'); END")
        }
        model.recording.take(processing)
        await discard(r, model)
        #expect(try manualNotes(r).isEmpty)
        #expect(try copies(r) == 1)
        try r.store.write { db in try db.execute(sql: "DROP TRIGGER fail_here") }
        await r.reconciler.sweep()
        await r.registry.flushAll()
        #expect(try r.store.detachedOverlays().map(\.key) == [r.key], "kept, under Recording removed")
        #expect(try mine(r) == nil)
        let bodies = try r.store.read { db in
            try String.fetchAll(db, sql: "SELECT body_markdown FROM note_revision")
        }
        #expect(bodies.filter { $0 == "must not be lost" }.count == 1)
    }

    @Test func textThatCannotBeSavedStaysWithItsWriter() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        try r.store.write { db in
            try db.execute(
                sql: "CREATE TRIGGER fail_here BEFORE INSERT ON note_revision BEGIN SELECT RAISE(ABORT, 'fail'); END")
        }
        type(pad, "not in the store yet")
        model.recording.take(processing)
        await discard(r, model)
        #expect(try manualNotes(r).isEmpty)
        try r.store.write { db in try db.execute(sql: "DROP TRIGGER fail_here") }
        await r.registry.flushAll()
        let bodies = try r.store.read { db in
            try String.fetchAll(db, sql: "SELECT body_markdown FROM note_revision")
        }
        #expect(bodies.contains("not in the store yet"))
        // The retry and the idle timer of the written note end by themselves in the app; the test's clock stands.
        r.rig.clock.advance(by: .seconds(600))
    }

    /// The recorder says the same again after the section was away, also to a model made anew after a restart.
    @Test func saidAgainItMakesNoSecondNote() async throws {
        let r = try ReconRig()
        let first = model(r, PanelRecorder())
        let pad = try await panelPad(r, first)
        type(pad, "only once")
        await discard(r, first)
        first.recording.take(.idle)
        first.recording.take(thrownAway)
        await first.discarding?.value
        let second = model(r, PanelRecorder())
        await second.refresh()
        second.recording.take(thrownAway)
        await second.discarding?.value
        #expect(try manualNotes(r).map(\.body) == ["only once"])
        #expect(second.recordingPanel == nil)
    }

    @Test func thePolishTitleHasTheDayAsADateHasIt() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let presentation = NoteRowPresentation(calendar: calendar, locale: Locale(identifier: "pl_PL"))
        // 25 December 2026, 11:48 UTC.
        let started = Date(timeIntervalSince1970: 1_798_199_280)
        #expect(presentation.longDay(started) == "25 grudnia")
        #expect(presentation.time(started) == "11:48")
    }
}
