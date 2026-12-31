import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelUI
@testable import NotesPlugin

/// LIN-145: the panel beside the list. The store, the writer and the library are the real ones; the clock is manual,
/// so the writer's debounce never fires and every write below comes from a save point.
@MainActor
@Suite(.finishesRigs, .timeLimit(.minutes(5))) struct RecordingPanelTests {
    /// The meetings recorder as the panel sees it: it counts what it is asked for and says what the test sets.
    @MainActor final class PanelRecorder: LiveRecorder {
        let pluginID: PluginID = "meetings"
        private(set) var starts = 0
        private(set) var stops: [Bool] = []
        private(set) var retries = 0
        private(set) var callAudioOpens = 0
        var refusal: LiveRecordingFailure?
        /// The recordings whose removal is confirmed.
        var removed: Set<NoteKey> = []
        func confirmsRemoval(of key: NoteKey) -> Bool { removed.contains(key) }
        private var current = LiveRecordingStatus.idle
        private var currentDetails = LiveRecordingDetails()
        private var statusStreams: [AsyncStream<LiveRecordingStatus>.Continuation] = []
        private var detailStreams: [AsyncStream<LiveRecordingDetails>.Continuation] = []

        func status() -> AsyncStream<LiveRecordingStatus> {
            let (stream, continuation) = AsyncStream.makeStream(of: LiveRecordingStatus.self)
            continuation.yield(current)
            statusStreams.append(continuation)
            return stream
        }

        func details() -> AsyncStream<LiveRecordingDetails> {
            let (stream, continuation) = AsyncStream.makeStream(of: LiveRecordingDetails.self)
            continuation.yield(currentDetails)
            detailStreams.append(continuation)
            return stream
        }

        func set(_ new: LiveRecordingStatus) {
            current = new
            for stream in statusStreams { stream.yield(new) }
        }

        func set(_ new: LiveRecordingDetails) {
            currentDetails = new
            for stream in detailStreams { stream.yield(new) }
        }

        func start() async throws {
            starts += 1
            if let refusal { throw refusal }
        }
        func start(saysRefusal: @escaping @MainActor () -> Bool) async throws {
            starts += 1
            if let refusal {
                _ = saysRefusal()
                throw refusal
            }
        }
        func stop(writeNotes: Bool) async { stops.append(writeNotes) }
        func retryNotes(_ key: NoteKey) async throws {}
        func retryMicrophone() async { retries += 1 }
        func openCallAudioSettings() async { callAudioOpens += 1 }
    }

    final class Said {
        var sentences: [String] = []
        var typing = false
        var onScreen = true
        var urls: [URL] = []
        var models = 0
    }

    func model(_ r: ReconRig, _ recorder: PanelRecorder, _ said: Said = Said()) -> NotesWorkspaceModel {
        var environment = NotesWorkspaceModel.Environment(library: r.library, pasteboard: RecordingPasteboard())
        environment.registry = r.registry
        environment.liveRecorder = { recorder }
        environment.openURL = { said.urls.append($0) }
        environment.openModels = { said.models += 1 }
        let store = r.store
        environment.overlayHeads = { item in (try? NoteOverlayContent.heads(for: item, in: store)) ?? [] }
        environment.installWriting(
            store: { store }, registry: r.registry, settings: r.rig.harness.settings, clock: r.rig.clock,
            exists: { true })
        let model = NotesWorkspaceModel(environment: environment)
        model.recording.isTyping = { said.typing }
        model.recording.isOnScreen = { said.onScreen }
        model.recording.announce = { said.sentences.append($0) }
        return model
    }

    func running(
        _ r: ReconRig, _ warning: LiveRecordingStatus.Warning? = nil
    ) -> LiveRecordingStatus {
        .recording(key: r.key, since: r.rig.started, hearing: .everyone, warning: warning)
    }

    let other = NoteKey(pluginID: "meetings", id: "earlier")

    /// A meeting that records has no transcript and no notes yet.
    func publishRecording(_ r: ReconRig) {
        r.publish([], state: .recording)
    }

    func publishOther(_ r: ReconRig) {
        r.publish(
            [r.rig.layer("Ship it.")], key: other, startedAt: r.rig.started.addingTimeInterval(-3_600))
    }

    /// The panel on screen with its My notes read.
    func panelPad(_ r: ReconRig, _ model: NotesWorkspaceModel) async throws -> MyNotesPad {
        publishRecording(r)
        await model.refresh()
        model.recording.take(running(r))
        await model.loadRecordingNotes(.live(r.key))
        return try #require(model.previewDocument?.myNotes)
    }

    func type(_ pad: MyNotesPad, _ text: String) {
        pad.edit(NoteEditorEdit(text: text, range: 0..<text.utf16.count, changeInLength: text.utf16.count))
    }

    func mine(_ r: ReconRig) throws -> String? {
        guard let document = try r.store.liveDocument(key: r.key, layer: NotesStore.mineLayer) else { return nil }
        return try r.store.headRevision(of: document.id)?.body
    }

    func written(_ pad: MyNotesPad) async {
        await waitUntil { !pad.isSaving }
    }

    // MARK: Where the panel stands

    @Test func theRecordingMeetingIsChosenAndItsPanelStandsBesideTheList() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        let model = model(r, recorder)
        publishOther(r)
        publishRecording(r)
        await model.refresh()
        model.select(row: .live(other))
        model.recording.take(running(r))
        #expect(model.explorer.selection == .live(r.key))
        #expect(model.recordingPanel?.recording?.key == r.key)
        // Choosing another note takes the panel away, and choosing the row "Now" brings it back.
        model.select(row: .live(other))
        #expect(model.recordingPanel == nil)
        model.recording.take(running(r, .silence))
        #expect(model.explorer.selection == .live(other), "the same recording never takes the choice again")
        model.select(row: .live(r.key))
        #expect(model.recordingPanel?.title == "Lintel can’t hear the other people in this call.")
        #expect(recorder.starts == 0)
        #expect(recorder.stops.isEmpty)
    }

    @Test func somebodyTypingKeepsTheirNote() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        publishOther(r)
        publishRecording(r)
        await model.refresh()
        model.select(row: .live(other))
        said.typing = true
        model.recording.take(running(r))
        #expect(model.explorer.selection == .live(other))
        #expect(model.recordingPanel == nil)
    }

    @Test func openingTheRecordingMeetingShowsTheListAndThePanel() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        publishOther(r)
        publishRecording(r)
        await model.refresh()
        model.recording.take(running(r))
        model.open(.live(other))
        #expect(model.isFullWindow)
        #expect(model.handle(NoteRoute.route(for: r.key)))
        #expect(!model.isFullWindow)
        #expect(model.explorer.selection == .live(r.key))
        #expect(model.recordingPanel != nil)
        model.select(row: .live(other))
        model.open(.live(r.key))
        #expect(!model.isFullWindow)
        #expect(model.recordingPanel != nil)
    }

    @Test func aRouteThatCameBeforeTheStatusEndsAtThePanel() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        publishRecording(r)
        await model.refresh()
        model.open(.live(r.key))
        #expect(model.isFullWindow)
        said.typing = true
        model.recording.take(running(r))
        #expect(!model.isFullWindow)
        #expect(model.recordingPanel != nil)
    }

    // MARK: My notes

    @Test func myNotesWorkBeforeThereIsATranscript() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        #expect(model.previewDocument?.layers.isEmpty == true)
        #expect(pad.isEditable)
        type(pad, "Ask Ola about the date")
        await pad.flush()
        #expect(try mine(r) == "Ask Ola about the date")
    }

    @Test func typedTextSurvivesChoosingAnotherNote() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        publishOther(r)
        let pad = try await panelPad(r, model)
        type(pad, "kept across notes")
        await model.refresh()
        model.select(row: .live(other))
        await written(pad)
        #expect(try mine(r) == "kept across notes")
        model.select(row: .live(r.key))
        await model.loadRecordingNotes(.live(r.key))
        #expect(model.previewDocument?.myNotes?.text == "kept across notes")
    }

    @Test func typedTextSurvivesClosingTheWindow() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        type(pad, "typed before the window closed")
        // What the section's `willHide` and quitting do.
        await r.registry.flushAll()
        #expect(try mine(r) == "typed before the window closed")
    }

    @Test func typedTextSurvivesTheEndOfTheRecording() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        type(pad, "said at the end")
        model.recording.take(.processing(key: r.key, progress: nil))
        await written(pad)
        #expect(try mine(r) == "said at the end")
        // The panel and its pad stay while the meeting is processed.
        #expect(model.recordingPanel?.recording?.key == r.key)
        #expect(model.previewDocument?.myNotes === pad)
    }

    @Test func anEndWithNothingTypedLeavesThePreviewOnItsNotes() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        model.recording.take(.idle)
        #expect(model.previewTab == .notes)
    }

    // MARK: Buttons

    @Test func theEndButtonEndsOnce() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        let model = model(r, recorder)
        _ = try await panelPad(r, model)
        model.recording.end()
        model.recording.end()
        await model.recording.attempt?.value
        #expect(model.recording.isEnding)
        model.recording.end()
        await model.recording.attempt?.value
        #expect(recorder.stops == [true])
        model.recording.take(.processing(key: r.key, progress: nil))
        #expect(!model.recording.isEnding)
    }

    @Test func theFixButtonsGoWhereTheyAreFixed() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        let said = Said()
        let model = model(r, recorder, said)
        model.recording.take(running(r, .microphoneLost))
        model.recording.perform(.retryMicrophone)
        await model.recording.attempt?.value
        model.recording.perform(.fixCallAudio)
        await model.recording.attempt?.value
        #expect(recorder.retries == 1)
        #expect(recorder.callAudioOpens == 1)
        model.recording.perform(.microphoneSettings)
        model.recording.perform(.models)
        #expect(said.urls == [StartRecording.microphoneSettings])
        #expect(said.models == 1)
        #expect(recorder.starts == 0)
        #expect(recorder.stops.isEmpty)
    }

    @Test func aRefusedStartStaysUntilAnotherNoteIsChosen() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        publishOther(r)
        await model.refresh()
        model.select(row: .live(other))
        // The shortcut's start fails: the recorder asks the panel to say it, and the status is at rest.
        #expect(model.recording.takesRefusal(.lowDisk, fromWindow: true))
        model.recording.take(.idle)
        #expect(model.recordingPanel?.title == "Not enough free disk space to record")
        #expect(!model.highlights(.live(other)), "no row is chosen beside \"New meeting\"")
        model.select(row: .live(other))
        #expect(model.recordingPanel == nil)
        #expect(model.highlights(.live(other)))
    }

    @Test func aRefusalNobodyCouldSeeIsNotKept() async throws {
        let r = try ReconRig()
        let said = Said()
        said.onScreen = false
        let model = model(r, PanelRecorder(), said)
        #expect(!model.recording.takesRefusal(.lowDisk, fromWindow: true), "the pill says it")
        model.recording.take(.failed(key: nil, reason: .lowDisk))
        model.recording.take(.idle)
        #expect(model.recordingPanel == nil)
        said.onScreen = true
        #expect(model.recordingPanel == nil, "not kept for later either")
    }

    @Test func theRouteOfARecordingGivesThePanelItsPlaceBack() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        publishOther(r)
        await model.refresh()

        model.showInbox()
        #expect(model.handle(.showLiveRecording))
        #expect(!model.explorer.showsInbox)

        model.select(row: .live(other))
        model.open(.live(other))
        #expect(model.isFullWindow)
        #expect(model.handle(.showLiveRecording))
        #expect(!model.isFullWindow)
    }

    @Test func thePanelRemindsOnlyWhileItIsDrawn() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        publishOther(r)
        publishRecording(r)
        await model.refresh()
        #expect(!model.recording.showsReminder(fromWindow: true), "nothing is drawn yet")
        model.recording.take(running(r))
        model.select(row: .live(r.key))
        #expect(model.recording.showsReminder(fromWindow: true))

        model.select(row: .live(other))
        #expect(!model.recording.showsReminder(fromWindow: true), "another note has the place")
        model.select(row: .live(r.key))
        model.showInbox()
        #expect(!model.recording.showsReminder(fromWindow: true), "the inbox has the place")
        model.select(row: .live(r.key))
        said.onScreen = false
        #expect(!model.recording.showsReminder(fromWindow: true), "the section is not on screen")
    }

    @Test func aStartNobodyIsShownDoesNotRemind() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        publishOther(r)
        await model.refresh()
        said.typing = true
        model.recording.take(.starting)
        #expect(model.recordingPanel == nil)
        #expect(!model.recording.showsReminder(fromWindow: true))
    }

    /// A window that is only visible may show a strip of itself behind a call, so a start made outside it is the
    /// panel's only while the user is in that window.
    @Test func aStartFromOutsideIsThePanelsOnlyWithTheUserInTheWindow() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        var active = false
        var key = false
        model.recording.isAppActive = { active }
        model.recording.isWindowKey = { key }
        for (isActive, isKey) in [(false, false), (false, true), (true, false)] {
            (active, key) = (isActive, isKey)
            #expect(!model.recording.takesRefusal(.lowDisk, fromWindow: false), "\(isActive) \(isKey)")
            #expect(model.recording.takesRefusal(.lowDisk, fromWindow: true), "made in the window")
        }
        (active, key) = (true, true)
        #expect(model.recording.takesRefusal(.lowDisk, fromWindow: false))
    }

    /// The search panel has the keyboard while a command is run from it.
    @Test func anotherWindowOfTheAppWithTheKeyboardIsNotTheMainOne() throws {
        final class KeyWindow: NSWindow {
            var held = false
            override var isKeyWindow: Bool { held }
        }
        func window() -> KeyWindow {
            let window = KeyWindow(
                contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100), styleMask: .borderless,
                backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let main = window()
        let search = window()
        let place = NSView()
        try #require(main.contentView).addSubview(place)
        model.recording.place.view = place
        model.recording.isAppActive = { true }

        search.held = true
        #expect(!model.recording.takesRefusal(.lowDisk, fromWindow: false))
        (main.held, search.held) = (true, false)
        #expect(model.recording.takesRefusal(.lowDisk, fromWindow: false))
    }

    @Test func thePanelLeavesARefusalToOthersWhileItWouldNotBeRead() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        publishOther(r)
        await model.refresh()

        said.typing = true
        #expect(!model.recording.takesRefusal(.lowDisk, fromWindow: true), "somebody types in the window")
        said.typing = false
        model.showInbox()
        #expect(!model.recording.takesRefusal(.lowDisk, fromWindow: true), "the inbox has the preview's place")
        model.select(row: .live(other))
        model.open(.live(other))
        #expect(!model.recording.takesRefusal(.lowDisk, fromWindow: true), "a note fills the window")
        model.closeFullWindow()
        #expect(model.recording.takesRefusal(.lowDisk, fromWindow: true))
        #expect(model.recordingPanel?.title == "Not enough free disk space to record")
    }

    @Test func tryAgainSaysTheNextRefusal() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        recorder.refusal = .noAudioInput
        let model = model(r, recorder)
        #expect(model.recording.takesRefusal(.other, fromWindow: true))
        model.recording.perform(.tryAgain)
        await model.recording.attempt?.value
        #expect(recorder.starts == 1)
        #expect(model.recordingPanel?.title == "No audio source could be started")
    }

    @Test func theRowNowCarriesThePanelsAmberRing() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        publishOther(r)
        publishRecording(r)
        await model.refresh()
        model.recording.take(running(r))
        #expect(model.ring(of: .live(r.key), otherwise: .listening) == .listening)
        model.recording.take(running(r, .silence))
        #expect(model.ring(of: .live(r.key), otherwise: .listening) == .warning)
        #expect(model.ring(of: .live(other), otherwise: .idle) == .idle)
    }

    /// A panel shorter than an 880 pt window gives, at the largest text with a warning: the pad stays whole above
    /// the end button, so the line with the cursor is on screen while it is typed.
    @Test func inAShortPanelTheLineBeingTypedStaysAboveTheEndButton() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        var details = LiveRecordingDetails()
        details.remindsToTellOthers = true
        model.recording.take(running(r, .silence))
        let content = try #require(model.recordingPanel)
        let window = try await PanelWindow(
            RecordingPanelView(model: model, content: content), size: NSSize(width: 420, height: 330),
            textSize: .extraLarge)
        defer { window.close() }
        let editor = try #require(window.textView)
        let end = try #require(window.button(containing: "Stop Recording"))
        let button = try #require(end.object.value(forKey: "accessibilityFrame") as? NSValue).rectValue
        window.window.makeFirstResponder(editor)
        let typed = String(repeating: "another line\n", count: 40) + "the last line"
        editor.insertText(typed, replacementRange: editor.selectedRange())
        window.host.layoutSubtreeIfNeeded()
        let caret = editor.firstRect(
            forCharacterRange: NSRange(location: (editor.string as NSString).length, length: 0), actualRange: nil)
        let scroll = try #require(editor.enclosingScrollView)
        let pad = window.window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        // Screen coordinates grow upwards.
        #expect(pad.minY >= button.maxY, "the pad ends above the end button")
        #expect(caret.height > 0)
        #expect(pad.contains(NSPoint(x: caret.minX + 1, y: caret.midY)), "the cursor's line is on screen")
    }

    /// Once the recording has ended there is no button under My notes: the field keeps the button's gap to the
    /// bottom, beside the list in the default window and in the smallest one, at every text size.
    @Test(arguments: TextSize.allCases)
    func theFieldNeverTouchesTheBottomAfterTheRecording(textSize: TextSize) async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        model.recording.take(.processing(key: r.key, progress: nil))
        let content = try #require(model.recordingPanel)
        for size in [NSSize(width: 720, height: 690), NSSize(width: 445, height: 530)] {
            let window = try await PanelWindow(
                RecordingPanelView(model: model, content: content), size: size, textSize: textSize)
            defer { window.close() }
            let scroll = try #require(window.textView?.enclosingScrollView)
            let field = window.window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            // The text stands inside the field's card, a little above its edge.
            let gap = field.minY - window.window.frame.minY
            let expected = (LintelSpacing.l + LintelSpacing.xs) * textSize.scale
            #expect(abs(gap - expected) <= 1, "\(size.width): \(gap) instead of \(expected)")
        }
    }

    /// The reminder to tell the others is never cut and never scrolled away: beside the list in an 880 pt window, every text size,
    /// every recording state, the state's texts in both languages.
    @Test(arguments: ["en", "pl"]) func theReminderIsWholeInTheSmallestWindow(language: String) async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        let states: [(LiveRecordingStatus.Hearing, LiveRecordingStatus.Warning?)] = [
            (.everyone, nil), (.everyone, .silence), (.everyone, .callAudioMissing), (.everyone, .microphoneLost),
            (.everyone, .microphoneSilent), (.callOnly, nil),
        ]
        let translate = try Translation(language)
        for size in [TextSize.small, .medium, .large, .extraLarge] {
            for (hearing, warning) in states {
                for fallback in [false, true] {
                    var details = LiveRecordingDetails()
                    details.remindsToTellOthers = true
                    details.writesNotes = true
                    if fallback {
                        details.microphoneFallback = .init(chosen: "Studio", used: "MacBook Pro")
                    }
                    var content = try #require(
                        RecordingPanelContent.make(
                            status: .recording(key: r.key, since: r.rig.started, hearing: hearing, warning: warning),
                            details: details, failure: nil))
                    content.title = translate(content.title)
                    content.detail = content.detail.map(translate.callAsFunction)
                    if let title = content.fix?.title { content.fix?.title = translate(title) }
                    if let title = content.recording?.endTitle { content.recording?.endTitle = translate(title) }
                    if fallback { content.microphoneFallback = translate.fallback(used: "MacBook Pro") }
                    let window = try await PanelWindow(
                        RecordingPanelView(model: model, content: content), size: NSSize(width: 420, height: 480),
                        textSize: size)
                    defer { window.close() }
                    let name = "\(language) \(size) \(hearing) \(String(describing: warning)) fallback \(fallback)"
                    let reminder = try #require(window.frame(containing: "Remember to tell"), "\(name)")
                    let visible = try #require(window.visibleTop, "\(name)")
                    #expect(visible.insetBy(dx: -1, dy: -1).contains(reminder), "\(name): \(reminder) in \(visible)")
                }
            }
        }
    }

    /// The panel under the list in a narrow window at Extra Large (600 and 640 pt wide, 560 high) is much shorter:
    /// the reminder is still whole there, above the title when nothing else would leave it so. A warning takes that
    /// place while it lasts (`aWarningIsWholeInALowPanel`).
    @Test(arguments: [NSSize(width: 527, height: 250), NSSize(width: 353, height: 270)])
    func theReminderIsWholeInAStackedPanel(size: NSSize) async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        let translate = try Translation("pl")
        var details = LiveRecordingDetails()
        details.remindsToTellOthers = true
        details.writesNotes = true
        var content = try #require(
            RecordingPanelContent.make(
                status: .recording(key: r.key, since: r.rig.started, hearing: .everyone, warning: nil),
                details: details, failure: nil))
        content.title = translate(content.title)
        content.detail = content.detail.map(translate.callAsFunction)
        if let title = content.recording?.endTitle { content.recording?.endTitle = translate(title) }
        let window = try await PanelWindow(
            RecordingPanelView(model: model, content: content, compact: true), size: size, textSize: .extraLarge)
        defer { window.close() }
        let reminder = try #require(window.frame(containing: "Remember to tell"))
        let visible = try #require(window.visibleTop)
        #expect(visible.insetBy(dx: -1, dy: -1).contains(reminder), "\(reminder) in \(visible)")
    }

    /// The panels of the low windows of 600, 640 and 756 pt, as the window gives them (width, height, text size).
    nonisolated static let lowPanels: [(CGFloat, CGFloat, TextSize)] = [
        (420, 285, .medium), (387, 282, .large), (503, 282, .large), (503, 326, .large), (527, 261, .extraLarge),
        (354, 280, .extraLarge), (470, 280, .extraLarge), (470, 324, .extraLarge), (470, 368, .extraLarge),
    ]

    /// A warning asks for an answer: its words and its button are whole without scrolling, also with the line about
    /// the microphone used in place of the chosen one, and the button that ends the recording stays.
    @Test(arguments: ["en", "pl"], lowPanels.indices)
    func aWarningIsWholeInALowPanel(language: String, panel: Int) async throws {
        let (width, height, size) = Self.lowPanels[panel]
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        let translate = try Translation(language)
        let warnings: [(LiveRecordingStatus.Hearing, LiveRecordingStatus.Warning?)] = [
            (.everyone, .silence), (.everyone, .callAudioMissing), (.everyone, .microphoneLost), (.callOnly, nil),
            (.everyone, .microphoneSilent),
        ]
        for (hearing, warning) in warnings {
            for fallback in [false, true] {
                var details = LiveRecordingDetails()
                details.remindsToTellOthers = true
                details.writesNotes = true
                if fallback { details.microphoneFallback = .init(chosen: "Studio", used: "MacBook Pro") }
                var content = try #require(
                    RecordingPanelContent.make(
                        status: .recording(key: r.key, since: r.rig.started, hearing: hearing, warning: warning),
                        details: details, failure: nil))
                content.title = translate(content.title)
                content.detail = content.detail.map(translate.callAsFunction)
                if let title = content.fix?.title { content.fix?.title = translate(title) }
                if let title = content.recording?.endTitle { content.recording?.endTitle = translate(title) }
                if fallback { content.microphoneFallback = translate.fallback(used: "MacBook Pro") }
                let window = try await PanelWindow(
                    RecordingPanelView(model: model, content: content, compact: true),
                    size: NSSize(width: width, height: height), textSize: size)
                defer { window.close() }
                let visible = try #require(window.visibleTop).insetBy(dx: -1, dy: -1)
                let name = "\(language) \(size) \(Int(width))x\(Int(height)) \(content.title) fallback \(fallback)"
                let fix = try #require(content.fix).title
                for text in [content.title, content.detail, fix].compactMap({ $0 }) {
                    let frame = try #require(window.frame(containing: text), "\(name)")
                    #expect(visible.contains(frame), "\(name): \(text) \(frame) in \(visible)")
                }
                let endTitle = try #require(content.recording?.endTitle)
                let end = try #require(window.frame(containing: endTitle), "\(name)")
                #expect(window.window.frame.contains(end) && end.maxY <= visible.minY + 2, "\(name): \(end)")
            }
        }
    }

    /// The warning comes and goes while the user types: the same editor, the same cursor, every character, and the
    /// line with the cursor on screen.
    @Test(
        arguments: [NSSize(width: 354, height: 280), NSSize(width: 527, height: 261), NSSize(width: 420, height: 480)]
    )
    func typingGoesOnWhileAWarningComesAndGoes(size: NSSize) async throws {
        struct Live: View {
            let model: NotesWorkspaceModel
            var body: some View {
                if let content = model.recordingPanel {
                    RecordingPanelView(model: model, content: content, compact: true)
                }
            }
        }
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        let pad = try await panelPad(r, model)
        var details = LiveRecordingDetails()
        details.remindsToTellOthers = true
        details.writesNotes = true
        model.recording.take(details)
        let window = try await PanelWindow(Live(model: model), size: size, textSize: .extraLarge)
        defer { window.close() }
        let editor = try #require(window.textView)
        window.window.makeFirstResponder(editor)
        var expected = ""
        // The height of a line, as the pad shows it before any warning.
        var line: CGFloat = 0
        for warning in [nil, LiveRecordingStatus.Warning.silence, nil, .microphoneLost, nil] {
            model.recording.take(running(r, warning))
            model.recording.take(details)
            try await window.settle()
            let typed = "one line\nand \(warning == nil ? "calm" : "warned")\n"
            editor.insertText(typed, replacementRange: editor.selectedRange())
            expected += typed
            try await window.settle()
            #expect(window.textView === editor, "\(String(describing: warning)): the same editor")
            #expect(window.window.firstResponder === editor, "\(String(describing: warning)): the cursor stays")
            #expect(editor.string == expected)
            #expect(pad.text == expected)
            let caret = editor.firstRect(
                forCharacterRange: NSRange(location: (editor.string as NSString).length, length: 0), actualRange: nil)
            let scroll = try #require(editor.enclosingScrollView)
            let shown = window.window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            #expect(
                shown.insetBy(dx: 0, dy: -1).contains(NSPoint(x: caret.minX + 1, y: caret.midY)),
                "\(String(describing: warning)): the cursor's line \(caret) in \(shown)")
            if line == 0 { line = caret.height }
            let seen = "\(String(describing: warning)): \(caret.height) of \(line)"
            #expect(caret.height >= line - 1, "a whole line, \(seen)")
            // The pad's own bounds say nothing of what is cut off it: the line stands above the end button and under
            // the state's button.
            let end = try #require(window.frame(containing: "Stop and Write Notes"))
            #expect(caret.midY > end.maxY, "\(String(describing: warning)): \(caret) under \(end)")
            if warning != nil {
                let fix = try #require(window.frame(containing: warning == .silence ? "Fix Call Audio" : "Try Again"))
                #expect(caret.midY < fix.minY, "\(String(describing: warning)): \(caret) over \(fix)")
            }
        }
    }

    @Test func theSharingOfTheHeight() {
        func layout(_ height: CGFloat, reminder: CGFloat? = 50) -> RecordingPanelLayout {
            .make(height: height, header: 60, status: 120, reminder: reminder, spacing: 10, scale: 1)
        }
        // Room for everything: the reminder stays under the state.
        #expect(layout(600) == RecordingPanelLayout(isShort: false, reminderFirst: false, topHeight: 250))
        // The line above the pad goes first, and that is enough.
        #expect(layout(370) == RecordingPanelLayout(isShort: true, reminderFirst: false, topHeight: 250))
        // Then the reminder goes above the state.
        #expect(layout(300) == RecordingPanelLayout(isShort: true, reminderFirst: true, topHeight: 215))
        #expect(layout(300, reminder: nil) == RecordingPanelLayout(isShort: true, reminderFirst: false, topHeight: 190))
        // Too short for the title and the reminder together: the reminder goes above the title.
        #expect(
            layout(180)
                == RecordingPanelLayout(isShort: true, reminderFirst: true, reminderOnTop: true, topHeight: 95))
        // A warning: left where it is while it is seen whole, first and with room from My notes when it would not be.
        func warned(_ height: CGFloat) -> RecordingPanelLayout {
            .make(height: height, header: 60, status: 120, reminder: 50, spacing: 10, scale: 1, warningInset: 8)
        }
        #expect(warned(600) == layout(600))
        #expect(warned(370) == layout(370))
        func first(_ topHeight: CGFloat) -> RecordingPanelLayout {
            RecordingPanelLayout(isShort: true, reminderFirst: false, statusFirst: true, topHeight: topHeight)
        }
        #expect(warned(200) == first(128))
        #expect(warned(100) == first(100))
    }

    /// The sentence above the pad is not drawn where there is no room, and VoiceOver still has it.
    @Test func inAShortPanelTheSentenceAboveThePadIsOnlySpoken() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        model.recording.take(running(r, .silence))
        let content = try #require(model.recordingPanel)
        let sentence = "Only you write here"
        for (height, drawn) in [(700.0, true), (380.0, false)] {
            let window = try await PanelWindow(
                RecordingPanelView(model: model, content: content), size: NSSize(width: 420, height: height),
                textSize: .extraLarge)
            defer { window.close() }
            #expect(window.texts(containing: sentence).contains { $0.hasPrefix(sentence) } == drawn, "\(height)")
            #expect(!window.texts(containing: sentence).isEmpty, "\(height)")
        }
    }

    // MARK: Following and saying

    @Test func theStateIsReadOnce() async throws {
        let r = try ReconRig()
        let said = Said()
        let model = model(r, PanelRecorder(), said)
        model.recording.take(running(r))
        model.recording.take(running(r))
        #expect(said.sentences == ["Lintel hears you and the other people in this call."])
        model.recording.take(running(r, .microphoneLost))
        #expect(said.sentences.last == "Microphone disconnected Lintel keeps recording only the others.")
        #expect(said.sentences.count == 2)
    }

    @Test func followingTakesWhatTheRecorderSaysAndTouchesNothing() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        let model = model(r, recorder)
        let following = Task { await model.recording.follow() }
        recorder.set(running(r))
        var details = LiveRecordingDetails()
        details.writesNotes = true
        recorder.set(details)
        await waitForObserved("the recording and its details") {
            model.recording.key == r.key && model.recording.details?.writesNotes == true
        }
        #expect(model.recordingPanel?.recording?.endTitle == "Stop and Write Notes")
        following.cancel()
        await following.value
        #expect(recorder.starts == 0)
        #expect(recorder.stops.isEmpty)
    }

    @Test func hiddenContentMasksTheHeading() async throws {
        let r = try ReconRig()
        let model = model(r, PanelRecorder())
        _ = try await panelPad(r, model)
        let recording = try #require(model.recordingPanel?.recording)
        #expect(model.recordingHeading(recording) == "t")
        model.hidesContent = true
        #expect(model.recordingHeading(recording) == NotesWorkspaceModel.maskedTitle)
    }

    // MARK: Accessibility

    @Test func theEndAndFixButtonsArePressableByAccessibility() async throws {
        let r = try ReconRig()
        let recorder = PanelRecorder()
        let model = model(r, recorder)
        _ = try await panelPad(r, model)
        model.recording.take(running(r, .silence))
        let content = try #require(model.recordingPanel)
        let window = try await PanelWindow(RecordingPanelView(model: model, content: content))
        defer { window.close() }
        let fix = try #require(window.button(containing: "Fix Call Audio"))
        fix.press()
        await model.recording.attempt?.value
        let end = try #require(window.button(containing: "Stop Recording"))
        end.press()
        await model.recording.attempt?.value
        #expect(recorder.callAudioOpens == 1)
        #expect(recorder.stops == [true])
    }
}

/// The catalog's own words: `swift test` has no compiled catalog, so the state's texts are put in by hand.
private struct Translation {
    private let language: String
    private let strings: [String: Any]

    init(_ language: String) throws {
        self.language = language
        var url = URL(filePath: #filePath).deletingLastPathComponent()
        while url.path != "/", !FileManager.default.fileExists(atPath: url.appending(path: "Package.swift").path) {
            url = url.deletingLastPathComponent()
        }
        let data = try Data(contentsOf: url.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        strings = try #require(catalog["strings"] as? [String: Any])
    }

    func callAsFunction(_ text: String) -> String {
        let entry = strings[text] as? [String: Any]
        let localizations = entry?["localizations"] as? [String: Any]
        let unit = (localizations?[language] as? [String: Any])?["stringUnit"] as? [String: Any]
        return unit?["value"] as? String ?? text
    }

    func fallback(used: String) -> String {
        callAsFunction("Chosen microphone unavailable – using “%@”").replacingOccurrences(of: "%@", with: used)
    }
}

/// The panel in a window that is never shown, read and pressed the way VoiceOver does it (`StartWindow`).
@MainActor private struct PanelWindow {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(
        _ view: some View, size: NSSize = NSSize(width: 700, height: 700), textSize: TextSize = .medium
    ) async throws {
        _ = NSApplication.shared
        Self.assistive(true)
        // The frame holds the asked size: a hosting view in a window else grows it to its own smallest one.
        host = NSHostingView(
            rootView: AnyView(view.lintelTextSize(textSize).frame(width: size.width, height: size.height)))
        window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        // Twice: the heights of the panel's parts are measured in the first pass and used in the next. The wait
        // between them lets the main actor go: a run loop run here would hold up every other test of the process.
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
        host.layoutSubtreeIfNeeded()
    }

    /// Lets the panel measure its parts and lay itself out again.
    func settle() async throws {
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        host.layoutSubtreeIfNeeded()
    }

    private static func assistive(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }

    /// Everything VoiceOver can read that has `text` in it.
    func texts(containing text: String) -> [String] {
        Self.assistive(true)
        host.layoutSubtreeIfNeeded()
        return StartElement(object: host).andBelow.flatMap(\.names).filter { $0.contains(text) }
    }

    /// The frame on screen of the element that says `text`.
    func frame(containing text: String) -> NSRect? {
        // Said again at every read: the flag is the process's, and a suite that ran while this one waited may have
        // taken it back, which empties the tree.
        Self.assistive(true)
        host.layoutSubtreeIfNeeded()
        let element = StartElement(object: host).andBelow.first { $0.names.contains { $0.contains(text) } }
        return (element?.object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
    }

    /// The part of the screen where what stands above My notes can be seen without scrolling.
    var visibleTop: NSRect? {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, !(scroll.documentView is NSTextView) { return scroll }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let scroll = find(host) else { return nil }
        return window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
    }

    var textView: NSTextView? {
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        return find(host)
    }

    func button(containing text: String) -> StartElement? {
        Self.assistive(true)
        host.layoutSubtreeIfNeeded()
        return StartElement(object: host).andBelow.first {
            $0.role == "AXButton" && $0.names.contains { $0.contains(text) }
        }
    }

    func close() {
        window.contentView = nil
        window.close()
        Self.assistive(false)
    }
}
