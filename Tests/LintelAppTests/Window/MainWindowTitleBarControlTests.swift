#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import LintelUI
import SwiftUI
import Testing

@testable import LintelApp
@testable import NotesPlugin

/// The Notes section starts at the top of the window beside the wide sidebar, so its headings are level with the
/// window buttons and some of its controls lie in the title bar (LIN-144). No press on a control may move the
/// window, and each must answer the first click: the real section in the real window, off the display.
///
/// SwiftUI leaves a control up there out of what drags the window only while no fill that takes hits lies behind
/// it, so the columns are drawn with `lintelColumnFill` (the empty space: `MainWindowDragAreaTests`).
///
/// What a press does there is asked of AppKit (`NSWindow.dragsAt`, `MainWindowDragAreaTests`).
@MainActor @Suite(.serialized) struct MainWindowTitleBarControlTests {
    nonisolated enum Scene: String, CaseIterable, Sendable {
        case list, recording, inbox, inboxHidden, hidden, full, start
    }

    private actor Created {
        private(set) var count = 0
        func note() -> NoteKey? {
            count += 1
            return nil
        }
    }

    @MainActor private final class Pasteboard: PasteboardClient {
        private(set) var writes = 0
        var changeCount: Int { writes }
        func string() -> String? { nil }
        @discardableResult func setString(_ string: String) -> Int { wrote() }
        func types() -> [String] { [] }
        @discardableResult func write(_ items: [PasteboardItem]) -> Int { wrote() }
        @discardableResult func write(_ items: [PasteboardItem], options: PasteboardWriteOptions) -> Int { wrote() }
        private func wrote() -> Int {
            writes += 1
            return writes
        }
    }

    // MARK: The window

    private final class Stage {
        let controller: MainWindowController
        let model: NotesWorkspaceModel
        let created = Created()
        let pasteboard = Pasteboard()

        init(_ scene: Scene, textSize: TextSize = .medium) async throws {
            var body: AnyView
            let now = Date(timeIntervalSince1970: 1_730_635_200)
            var environment = NotesWorkspaceModel.Environment(
                library: NoteLibrary(
                    sources: { NotesQAFixtureSource.all(now: now) }, overlays: NoOverlays(), detacher: NoOverlays(),
                    budget: .seconds(3600)),
                pasteboard: pasteboard, now: { now }, calendar: .current, locale: .current)
            // A busy machine must not make a source late: the list and the note would then change under the click.
            environment.contentBudget = .seconds(3600)
            let actions = NotesQAStartActions(mode: .waiting, now: now)
            environment.actionSources = { [actions] }
            environment.createManualNote = { [created] in await created.note() }
            environment.canCreateNotes = true
            switch scene {
            case .inbox, .inboxHidden:
                model = NotesWorkspaceModel(environment: environment)
                await model.refresh()
                model.showInbox()
                model.hidesContent = scene == .inboxHidden
                body = AnyView(NotesSectionView(model: model))
            case .recording:
                model = galleryModel(NotesExplorerGalleryCase())
                let states = RecordingPanelGallery.states
                body = try #require(states.first { $0.id == "recording" }).make()
            case .start:
                model = galleryModel(NotesExplorerGalleryCase())
                body = AnyView(StartGalleryCase().view())
            case .list, .hidden, .full:
                model = NotesWorkspaceModel(environment: environment)
                await model.refresh()
                let id = NoteItemID.live(NotesQAFixtures.summaryID)
                model.select(row: id)
                await model.loadPreview(id)
                model.hidesContent = scene == .hidden
                if scene == .full {
                    model.open(id)
                    await model.loadContent(id)
                }
                body = AnyView(NotesSectionView(model: model))
            }
            model.animationsDisabled = true
            let section = WorkspaceSection(
                id: "notes", title: "Notes", symbolName: "doc", order: 0, makeView: { body },
                hidesSidebar: { [model] in model.isFullWindow })
            controller = MainWindowController(
                settings: InMemorySettingsStore(), sections: { [section] }, settingsPanes: { ["general"] },
                screens: { [NSRect(x: -10_000, y: -10_000, width: 1440, height: 875)] }, frameAutosaveName: nil,
                makeContent: { _, sections in
                    AnyView(
                        MainWorkspaceView(
                            sections: sections, section: sections[0], select: { _ in }, openSettings: {}))
                })
            controller.makeWindow = OffScreenShellWindow.holding
            controller.activatesApp = false
            controller.textSize = { textSize }
            Self.asAnAssistiveClient(true)
            await controller.showWorkspace("notes")?.value
            // On screen for AppKit, never for the person at the Mac.
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.setFrame(
                NSRect(x: -10_000, y: -10_000, width: 1180, height: 720), display: true)
            await settle()
        }

        var window: NSWindow { controller.window! }
        private var content: NSView { window.contentView! }

        func resize(width: CGFloat, height: CGFloat) async {
            window.setFrame(NSRect(x: -10_000, y: -10_000, width: width, height: height), display: true)
            await settle()
        }

        static func asAnAssistiveClient(_ on: Bool) {
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
                with: "AXEnhancedUserInterface" as NSString)
        }

        func close() {
            controller.close()
            Self.asAnAssistiveClient(false)
        }

        func settle(_ seconds: Double = 0.4) async {
            let end = ContinuousClock.now + .seconds(seconds)
            while ContinuousClock.now < end {
                content.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        /// Waits for what a click does, with the window laid out and drawn meanwhile.
        func waitFor(_ what: String, _ isDone: @MainActor () async -> Bool) async {
            await pollUntil(what, guard: .seconds(10)) {
                content.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                return await isDone()
            }
        }

        /// How far a rectangle of the window starts under the window's upper edge.
        func top(_ frame: NSRect) -> CGFloat { window.frame.height - frame.maxY }

        func point(x: CGFloat, top: CGFloat) -> NSPoint { NSPoint(x: x, y: window.frame.height - top) }

        var elements: [(role: String, name: String, frame: NSRect)] {
            // Said again at every read: the flag is the process's, and a suite that runs beside this one may have
            // taken it back, which empties the tree.
            Self.asAnAssistiveClient(true)
            content.layoutSubtreeIfNeeded()
            return ProbeElement(object: content).andBelow.compactMap { element in
                guard element.object.responds(to: NSSelectorFromString("accessibilityFrame")),
                    let frame = (element.object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue,
                    !frame.isEmpty
                else { return nil }
                return (element.role ?? "", element.name ?? "", window.convertFromScreen(frame))
            }
        }

        func element(_ role: String, _ name: String) throws -> NSRect {
            try #require(
                elements.first { $0.role == role && $0.name.contains(name) }, "no \(role) named \(name)"
            ).frame
        }

        /// Whether the element that says `text` is whole where it can be seen: inside the window and, when it stands
        /// in the recording panel's scroll view (the lowest one of the rightmost column), inside what that shows.
        func seen(_ text: String) -> Bool {
            guard
                let found = elements.first(where: {
                    ["AXButton", "AXStaticText", "AXHeading"].contains($0.role) && $0.name.contains(text)
                })
            else { return false }
            func scrolls(_ view: NSView) -> [NSScrollView] {
                if let scroll = view as? NSScrollView { return scroll.documentView is NSTextView ? [] : [scroll] }
                return view.subviews.flatMap(scrolls)
            }
            let columns = scrolls(content).map { scroll in
                (
                    clip: scroll.contentView.convert(scroll.contentView.bounds, to: nil),
                    whole: scroll.documentView.map { $0.convert($0.bounds, to: nil) } ?? .zero
                )
            }
            let panel = columns.max { ($0.clip.minX, -$0.clip.maxY) < ($1.clip.minX, -$1.clip.maxY) }
            let frame = found.frame
            guard content.bounds.insetBy(dx: -1, dy: -1).contains(frame) else { return false }
            // In the panel's scroll view (shown or scrolled away), or below it as the end button.
            guard let panel, frame.midY >= panel.clip.minY || panel.whole.minY < panel.clip.minY - 1,
                panel.whole.insetBy(dx: -1, dy: -1).contains(frame), !text.hasPrefix("Stop")
            else { return true }
            return panel.clip.insetBy(dx: -1, dy: -1).contains(frame)
        }

        /// Everything a person presses or types in.
        var controls: [(role: String, name: String, frame: NSRect)] {
            let roles: Set<String> = [
                "AXButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXTextField", "AXTextArea",
                "AXRadioButton",
            ]
            return elements.filter { roles.contains($0.role) }
        }

        /// How much of the window's top is its title bar, where a press belongs to the window.
        var titleBarHeight: CGFloat { window.frame.height - window.contentLayoutRect.height }

        /// The points of a control where a press would move the window: its middle and just inside its edges. The
        /// top four points of the window are its resize edge and are not asked.
        func dragging(_ frame: NSRect) throws -> [String] {
            let top = top(frame)
            var found: [String] = []
            for x in [frame.minX + 3, frame.midX, frame.maxX - 3] {
                for y in [max(top + 1, 5), top + frame.height / 2, top + frame.height - 1] {
                    if try window.dragsAt(x: x, top: y) { found.append("x \(Int(x - frame.minX)), \(y) from the top") }
                }
            }
            return found
        }

        func event(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1)!
        }

        /// What can take a click away from a control, for the message of a click that did nothing.
        func situation(_ control: String) -> String {
            let place = controls.first { $0.name.contains(control) }.map { "\($0.frame)" } ?? "not there"
            let note = model.explorer.selection.map { "\($0)" } ?? "none"
            return "\(place), note \(note), key \(window.isKeyWindow), active \(NSApplication.shared.isActive)"
        }

        /// The view a press at `point` goes to.
        func hit(_ point: NSPoint) -> NSView? { content.superview?.hitTest(point) }

        func click(_ point: NSPoint) async {
            await SharedMouse.hold {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(event(type, point))
                    await settle(0.05)
                }
            }
            await settle(0.2)
        }
    }

    @Test(arguments: Scene.allCases) func noPressOnAControlMovesTheWindow(scene: Scene) async throws {
        let stage = try await Stage(scene)
        defer { stage.close() }
        // The window has a title bar and its empty space drags, so the question below is a real one.
        #expect(stage.titleBarHeight > 20)
        #expect(
            await pollUntil("the drag area", guard: .seconds(10)) {
                (try? stage.window.dragsAt(x: 180, top: 16)) == true
            })
        let controls = stage.controls
        #expect(!controls.isEmpty)
        for control in controls {
            #expect(try stage.dragging(control.frame) == [], "\(control.role) \(control.name)")
        }
        // Banners, cards and the Start page have fills of their own or scroll, and beside one note the window
        // buttons are over the section: there nothing to read or press is in the bar at all.
        if scene != .list, scene != .recording {
            let shown: Set<String> = ["AXButton", "AXTextField", "AXStaticText", "AXHeading"]
            let elements = stage.elements.filter { shown.contains($0.role) }
            #expect(!elements.isEmpty)
            for element in elements {
                #expect(stage.top(element.frame) >= stage.titleBarHeight, "\(element.role) \(element.name.prefix(30))")
            }
        }
        guard scene == .list else { return }
        #expect(controls.contains { $0.role == "AXTextField" }, "the search field: \(controls.map(\.role))")
        // The change itself: the headings' row is in the title bar.
        for name in ["New note", "Open"] {
            #expect(stage.top(try stage.element("AXButton", name)) < stage.titleBarHeight, "\(name)")
        }
    }

    /// The panel of a recording scrolls, and its top is where the window buttons are: beside and under its words
    /// the window is still dragged (LIN-144).
    @Test(arguments: [CGFloat(1180), 756, 600]) func theEmptyTopOfTheRecordingPanelDrags(width: CGFloat) async throws {
        let stage = try await Stage(.recording)
        defer { stage.close() }
        await stage.resize(width: width, height: 560)
        #expect(
            await pollUntil("the drag area", guard: .seconds(10)) {
                (try? stage.window.dragsAt(x: 180, top: 16)) == true
            })
        // Right of the rows of the list and of the panel's words.
        for x in [width - 12, width - 40] {
            for top in [16.0, 29] {
                #expect(try stage.window.dragsAt(x: x, top: top), "x \(x), \(top) from the top")
            }
        }
    }

    /// The command palette lies over the whole section: the empty title bar still drags the window, and the card is
    /// whole in a narrow section (640 pt is the narrowest one, beside the wide sidebar). That a press beside the
    /// card closes it is checked by hand: synthetic events drive no tap gesture in this process.
    @Test(arguments: [CGFloat(1180), 756, 640, 600])
    func thePaletteFitsAndLeavesTheTitleBarToTheWindow(width: CGFloat) async throws {
        let stage = try await Stage(.list, textSize: .extraLarge)
        defer { stage.close() }
        await stage.resize(width: width, height: 560)
        stage.model.showPalette()
        await stage.settle()
        try #require(stage.model.palette != nil)
        #expect(
            await pollUntil("the drag area", guard: .seconds(10)) {
                (try? stage.window.dragsAt(x: width - 12, top: 16)) == true
            })
        #expect(try stage.window.dragsAt(x: width - 12, top: 29))
        let name = "Harbor sprint planning, "
        await pollUntil("the palette's rows in the accessibility tree", guard: .seconds(10)) {
            stage.elements.contains { $0.name.contains(name) }
        }
        let row = try stage.element("AXButton", name)
        #expect(row.minX >= 0 && row.maxX <= width, "the card's rows are at \(row.minX)…\(row.maxX)")
        #expect(stage.top(row) > stage.titleBarHeight)
    }

    /// A warning while recording asks for an answer (LIN-144): in a low window, where the panel stands under the list,
    /// the whole warning and its button are seen without scrolling, and so is the button that ends the recording.
    /// The longest texts in both languages are asked of the panel itself (`RecordingPanelTests`).
    @Test(
        arguments: [
            NSSize(width: 600, height: 560), NSSize(width: 640, height: 560), NSSize(width: 756, height: 560),
            NSSize(width: 756, height: 640), NSSize(width: 756, height: 720),
        ], [TextSize.medium, .large, .extraLarge])
    func aRecordingWarningIsSeenWithoutScrolling(size: NSSize, textSize: TextSize) async throws {
        let stage = try await Stage(.list, textSize: textSize)
        defer { stage.close() }
        await stage.resize(width: size.width, height: size.height)
        let model = stage.model
        model.recording.isOnScreen = { true }
        model.recording.isTyping = { false }
        model.recording.announce = { _ in }
        var details = LiveRecordingDetails()
        details.remindsToTellOthers = true
        details.writesNotes = true
        let states: [(LiveRecordingStatus.Hearing, LiveRecordingStatus.Warning?, String, String)] = [
            (.everyone, .silence, "hear the other", "Fix Call Audio"),
            (.everyone, .callAudioMissing, "hear the other", "Fix Call Audio"),
            (.everyone, .microphoneLost, "Microphone disconnected", "Try Again"),
            (.callOnly, nil, "not being recorded", "Try Again"),
            (.everyone, .microphoneSilent, "No microphone audio", "Open Privacy"),
        ]
        for (hearing, warning, title, fix) in states {
            model.recording.take(
                .recording(key: NotesQAFixtures.summaryID, since: Date(), hearing: hearing, warning: warning))
            model.recording.take(details)
            await stage.settle(0.3)
            await pollUntil("the warning on screen", guard: .seconds(10)) {
                stage.elements.contains { $0.name.contains(title) } && stage.seen(title) && stage.seen(fix)
                    || stage.elements.contains { $0.name.contains(title) }
            }
            await stage.settle(0.2)
            let name = "\(Int(size.width))x\(Int(size.height)) \(textSize) \(title)"
            #expect(stage.seen(title), "\(name): the warning")
            #expect(stage.seen(fix), "\(name): its button")
            #expect(stage.seen("Stop and Write Notes"), "\(name): the button that ends the recording")
        }
    }

    /// The window is not the key one here, as at a first click coming from another app.
    @Test(arguments: ["New note", "Open", "Copy", "Search", "Show content"])
    func theFirstClickAnswers(control: String) async throws {
        let stage = try await Stage(control == "Show content" ? .hidden : .list)
        defer { stage.close() }
        try #require(!stage.window.isKeyWindow)
        let frame =
            control == "Search"
            ? try #require(stage.controls.first { $0.role == "AXTextField" }).frame
            : try stage.element("AXButton", control)
        if control == "Search" { stage.window.makeFirstResponder(nil) }
        // The highest point of the control that the resize edge leaves to it.
        let point = stage.point(x: frame.midX, top: max(stage.top(frame) + 2, 6))
        var situations = ["pressed at \(point)", "before: \(stage.situation(control))"]
        await stage.click(point)
        situations.append("after: \(stage.situation(control))")
        await stage.waitFor("what \(control) does") {
            switch control {
            case "New note": await stage.created.count > 0
            case "Open": stage.model.isFullWindow
            case "Copy": stage.pasteboard.writes > 0
            case "Search": stage.window.firstResponder is NSText
            default: !stage.model.hidesContent
            }
        }
        // It happened once, and it stays so.
        await stage.settle()
        situations.append("at the end: \(stage.situation(control))")
        let told = Comment(rawValue: situations.joined(separator: "\n"))
        switch control {
        case "New note": #expect(await stage.created.count == 1, told)
        case "Open": #expect(stage.model.isFullWindow, told)
        case "Copy": #expect(stage.pasteboard.writes == 1, told)
        case "Search": #expect(stage.window.firstResponder is NSText, told)
        default: #expect(!stage.model.hidesContent, told)
        }
    }
}
#endif
