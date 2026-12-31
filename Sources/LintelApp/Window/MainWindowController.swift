import AppKit
import LintelKit
import LintelUI
import SwiftUI

/// The main window (spec `2026-11-04-lintel-main-window`): one `NSWindow` with SwiftUI content in two modes,
/// Workspace (a plugin's `WorkspaceSection`) and Settings (a pane). Built once and reused; it restores its mode,
/// section and pane from `MainWindowState` and its frame from AppKit frame autosave (`MainWindow`).
///
/// Exists in every build since step 6.3a removed the release gate of ADR 0008 (`ReleaseGateTests`).
final class MainWindowController {
    static let autosaveName = "MainWindow"
    /// Narrow enough for half a laptop screen (756 pt of 1512, 640 of 1280), which works and must go on working
    /// (LIN-144); the Notes section stacks and the sidebar turns into a rail on the way there.
    static let minimumSize = NSSize(width: 600, height: 560)
    static let defaultSize = NSSize(width: 1180, height: 720)
    /// The strip of the transparent title bar the content runs under, in both modes (LIN-144): room for the window
    /// buttons above a sidebar's first row, and where a section starts. The one number of the shell, a little more
    /// than the bar's own height.
    static let titleBarInset: CGFloat = 34

    private let settings: any SettingsStore
    private let sections: () -> [WorkspaceSection]
    private let settingsPanes: () -> [String]
    private let screens: () -> [NSRect]
    private let frameAutosaveName: String?
    private let makeContent: (MainWindowState, [WorkspaceSection]) -> AnyView
    /// The pills on the screen: the window draws no Hum while there is one.
    private let humStage: HumStage
    private var hosting: NSHostingController<AnyView>?
    private var screenObserver: ScreenObserver?
    /// The pending close (Command-W or the title bar's close button) while the section's `willHide` runs.
    private var closeTask: Task<Void, Never>?
    /// Bumped by every change of state and every presentation, so a pending close or mode switch that waited on
    /// `willHide` does nothing when the window was reopened or switched meanwhile.
    private var generation = 0
    /// Until something opens the window: a plain first opening after launch shows Start (spec
    /// `2026-12-23-start-screen`, S5). A route or "Settings…" uses it up and keeps its own place.
    private var isFirstOpening = true

    private(set) var window: NSWindow?
    private(set) var state: MainWindowState?

    /// Called after the state changed (mode, section or pane), so the main menu can follow.
    var onChange: (() -> Void)?
    /// Called when what the Workspace showed is put away: the window switched to Settings or closed.
    var onWorkspaceLeft: (() -> Void)?

    /// False in QA mode: the window is ordered front without activating Lintel.
    var activatesApp = true
    /// `NSApp.activate()`; a test counts the calls instead.
    var activate: () -> Void = { NSApp.activate() }
    /// Whether the user hid the app (⌘H); a test answers itself.
    var isAppHidden: () -> Bool = { !MainWindowController.appMayShowUnasked() }
    /// The app's text size (`app.textSize`), read while the content renders so a change applies at once.
    var textSize: () -> TextSize = { .default }
    /// The window over the content; a test gives one that stays off every screen.
    var makeWindow: @MainActor (NSViewController) -> ShellWindow = { ShellWindow(contentViewController: $0) }

    /// - Parameters:
    ///   - settings: where the mode, section and pane are stored.
    ///   - sections: the active plugins' workspace sections, in order.
    ///   - settingsPanes: the ids of the panes Settings mode can show.
    ///   - screens: the screens' visible frames, main screen first (injected for tests).
    ///   - frameAutosaveName: `nil` in QA mode and tests, so the frame never reaches the user's defaults.
    ///   - makeContent: the window content for a state (step 1.3 hosts the Settings panes here).
    ///   - humStage: the app's `HumStage`; a test passes its own.
    init(
        settings: any SettingsStore,
        sections: @escaping () -> [WorkspaceSection],
        settingsPanes: @escaping () -> [String],
        screens: @escaping () -> [NSRect] = { NSScreen.screens.map(\.visibleFrame) },
        frameAutosaveName: String? = MainWindowController.autosaveName,
        makeContent: @escaping (MainWindowState, [WorkspaceSection]) -> AnyView,
        humStage: HumStage = .shared
    ) {
        self.settings = settings
        self.sections = sections
        self.settingsPanes = settingsPanes
        self.screens = screens
        self.frameAutosaveName = frameAutosaveName
        self.makeContent = makeContent
        self.humStage = humStage
    }

    var isVisible: Bool { window?.isVisible ?? false }

    /// Switching the activation policy to `.accessory` (Dock icon off) deactivates the app; this brings the open
    /// window back to the front so the toggle in Settings → General does not make it disappear behind other apps.
    func bringToFrontIfVisible() {
        guard let window, window.isVisible, activatesApp else { return }
        activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens the window in the restored state. The first opening after launch shows the Start section when there is
    /// one, also over a stored Settings mode; the stored pane stays for Command-comma.
    ///
    /// Every change that leaves the visible Workspace section (another mode or section) first awaits that
    /// section's `willHide`; the returned task is that pending change, `nil` when it applied at once.
    @discardableResult
    func show() -> Task<Void, Never>? {
        var state = restoredState()
        if isFirstOpening, sections().contains(where: { $0.id == StartScreenFlag.sectionID }) {
            state.mode = .workspace
            state.section = StartScreenFlag.sectionID
        }
        isFirstOpening = false
        return transition(to: state, presenting: true)
    }

    /// Opens Workspace mode on a section (the stored or first one for `nil`); without any section, Settings mode.
    @discardableResult
    func showWorkspace(_ sectionID: String? = nil) -> Task<Void, Never>? {
        isFirstOpening = false
        var state = restoredState()
        let ids = sections().map(\.id)
        if let first = ids.first {
            state.mode = .workspace
            state.section = sectionID.flatMap { ids.contains($0) ? $0 : nil } ?? state.section ?? first
        } else {
            state.mode = .settings
        }
        return transition(to: state, presenting: true)
    }

    /// A hidden app (⌘H) keeps its windows away until the user brings them back.
    static func appMayShowUnasked() -> Bool { NSApp?.isHidden != true }

    /// Whether the window is closed, so it may come up by itself: not on screen, not minimised, not hidden.
    var mayShowUnasked: Bool {
        window?.isVisible != true && window?.isMiniaturized != true && !isAppHidden()
    }

    /// Puts a closed window on screen in Workspace mode on a section without activating Lintel or making the window
    /// key, so the keyboard stays where it is (a call). `false`, and nothing changes, when the window is up or away
    /// by the user's choice, or there is no such section.
    func showWithoutActivating(_ sectionID: String) -> Bool {
        guard mayShowUnasked, sections().contains(where: { $0.id == sectionID }) else { return false }
        isFirstOpening = false
        var state = restoredState()
        state.mode = .workspace
        state.section = sectionID
        apply(state)
        window?.orderFrontRegardless()
        return true
    }

    /// Opens Settings mode on a pane (the stored one for `nil`); an unknown id opens General.
    @discardableResult
    func showSettings(_ paneID: String? = nil) -> Task<Void, Never>? {
        isFirstOpening = false
        var state = restoredState()
        state.mode = .settings
        if let paneID {
            state.settingsPane = settingsPanes().contains(paneID) ? paneID : MainWindowState.defaultSettingsPane
        }
        return transition(to: state, presenting: true)
    }

    /// Selects a Settings pane while the window is open (the adapter's list calls this); an unknown id is ignored.
    @discardableResult
    func selectSettingsPane(_ paneID: String) -> Task<Void, Never>? {
        guard var state, settingsPanes().contains(paneID) else { return nil }
        state.settingsPane = paneID
        return transition(to: state, presenting: false)
    }

    func close() {
        window?.close()
    }

    /// The active workspace section in Workspace mode, `nil` in Settings mode.
    var activeSection: WorkspaceSection? {
        guard state?.mode == .workspace else { return nil }
        return sections().first { $0.id == state?.section }
    }

    /// Command-W. In Workspace mode the section is asked first (`handleClose`: it may close a tab itself and keep
    /// the window open), then the window closes after the section's `willHide`. Returns the pending close; a
    /// second Command-W while it waits returns the same task.
    @discardableResult
    func requestClose() -> Task<Void, Never>? {
        guard let window else { return nil }
        if let closeTask { return closeTask }
        guard let section = visibleSection else {
            window.close()
            return nil
        }
        if section.handleClose() { return nil }
        return hideThenClose(section)
    }

    /// The app is quitting: awaits the visible section's `willHide` (`applicationShouldTerminate` replies later).
    func prepareForTermination() async {
        if let closeTask {
            await closeTask.value
            return
        }
        guard let section = visibleSection else { return }
        generation += 1
        await section.willHide()
    }

    /// The title bar's close button: like Command-W without asking `handleClose` (it closes the window, not a
    /// tab). `false` keeps the window open until `willHide` finished.
    private func windowShouldClose() -> Bool {
        guard closeTask == nil else { return false }
        guard let section = visibleSection else { return true }
        hideThenClose(section)
        return false
    }

    /// The active section while the window is on screen; a hidden window's section was already told.
    private var visibleSection: WorkspaceSection? {
        guard isVisible else { return nil }
        return activeSection
    }

    @discardableResult
    private func hideThenClose(_ section: WorkspaceSection) -> Task<Void, Never> {
        let expected = generation
        let task = Task { @MainActor [weak self] in
            await section.willHide()
            guard let self else { return }
            self.closeTask = nil
            guard self.generation == expected else { return }
            self.window?.close()
        }
        closeTask = task
        return task
    }

    /// Applies `state`, first awaiting `willHide` of the visible section it leaves. A later change or a reopen
    /// while that runs wins.
    private func transition(to state: MainWindowState, presenting: Bool) -> Task<Void, Never>? {
        let leaving = visibleSection.flatMap { section in
            state.mode != .workspace || state.section != section.id ? section : nil
        }
        guard let leaving else {
            apply(state)
            if presenting { present() }
            return nil
        }
        generation += 1
        closeTask = nil
        let expected = generation
        return Task { @MainActor [weak self] in
            await leaving.willHide()
            guard let self, self.generation == expected else { return }
            self.apply(state)
            if presenting { self.present() }
        }
    }

    private func restoredState() -> MainWindowState {
        MainWindowState.restore(
            from: settings, sections: sections().map(\.id), settingsPanes: settingsPanes())
    }

    private func apply(_ state: MainWindowState) {
        generation += 1
        self.state = state
        state.save(to: settings)
        if state.mode == .settings { onWorkspaceLeft?() }
        defer { onChange?() }
        // The window's Hum leaves while a pill is on the screen; the scope changes only that, never the content.
        let content = LintelTextSizeScope(size: textSize) {
            HumStageScope(humStage) { makeContent(state, sections()) }
        }
        .buttonStyle(LintelSecondaryButtonStyle())
        .lintelBrand()
        if let hosting {
            hosting.rootView = AnyView(content)
        } else {
            build(AnyView(content))
        }
    }

    /// Both modes have a transparent title bar without a title, and the content runs under it: a sidebar reaches the
    /// top of the window with the traffic lights over it, and switching modes leaves the window's frame alone. The
    /// views keep `titleBarInset` free above what they draw. The title stays set for the Window menu and VoiceOver,
    /// and the bar still drags the window.
    static func applyChrome(to window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
    }

    private func build(_ content: AnyView) {
        let hosting = NSHostingController(rootView: content)
        hosting.sizingOptions = []
        let window = makeWindow(Self.container(of: hosting))
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.title = "Lintel"
        // The prototype's `--win` wherever the content does not draw (the title bar, live resize).
        window.backgroundColor = LintelBrand.windowBackgroundColor
        window.isReleasedWhenClosed = false
        // Before the size: the content runs under the title bar, so the default size is the whole window, as the
        // prototype draws it.
        Self.applyChrome(to: window)
        window.setContentSize(Self.defaultSize)
        // AppKit's own restoration would reopen the window at launch; it opens only from the Dock, ⌘, and the menus.
        window.isRestorable = false
        var isRestored = false
        if let frameAutosaveName {
            isRestored = window.setFrameUsingName(frameAutosaveName)
            window.setFrameAutosaveName(frameAutosaveName)
        }
        let frame = Self.validatedFrame(window.frame, screens: screens(), isRestored: isRestored)
        window.setFrame(frame, display: false)
        window.contentMinSize = Self.smallestSize(
            on: Self.screen(showing: frame, among: screens()) ?? screens().first)
        screenObserver = ScreenObserver(window: window) { [weak self] screensChanged in
            self?.fitToScreen(screensChanged: screensChanged)
        }
        window.closeHandler = { [weak self] in
            self?.requestClose()
            return true
        }
        window.shouldClose = { [weak self] in self?.windowShouldClose() ?? true }
        window.didClose = { [weak self] in self?.onWorkspaceLeft?() }
        self.window = window
        self.hosting = hosting
    }

    private func present() {
        guard let window else { return }
        generation += 1
        if activatesApp {
            activate()
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
    }

    /// A plain view between the window and SwiftUI. A hosting view that is the window's content view writes the
    /// window's smallest size from its own `sizingOptions`, 0 × 0 for none, over the shell's.
    private static func container(of hosting: NSViewController) -> NSViewController {
        let container = NSViewController()
        container.view = NSView(frame: NSRect(origin: .zero, size: defaultSize))
        container.addChild(hosting)
        hosting.view.frame = container.view.bounds
        hosting.view.autoresizingMask = [.width, .height]
        container.view.addSubview(hosting.view)
        return container
    }

    /// The window changed screens, or the screens changed. The smallest size follows the screen; only a change of
    /// the screens may move the window, and only to bring back one that no longer fits. It is never grown here, so
    /// a window a tiling tool made small stays so.
    private func fitToScreen(screensChanged: Bool) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let screens = screens()
        guard let screen = Self.screen(showing: window.frame, among: screens) ?? screens.first else { return }
        window.contentMinSize = Self.smallestSize(on: screen)
        let frame = window.frame
        guard screensChanged,
            frame.width > screen.width || frame.height > screen.height || !Self.showsButtons(of: frame, on: screens)
        else { return }
        let size = NSSize(width: min(frame.width, screen.width), height: min(frame.height, screen.height))
        window.setFrame(Self.frame(of: size, keepingTopLeftOf: frame, inside: screen), display: true)
    }

    /// The smallest part of a frame that must lie on a screen for the window to count as on screen.
    static let minimumVisiblePart = NSSize(width: 100, height: 50)

    /// The part of the title bar that holds the window buttons: it must be on a screen.
    private static let buttonsWidth: CGFloat = 80

    /// The minimum size, but never more than the screen shows: a small screen wins over the minimum.
    static func smallestSize(on screen: NSRect?) -> NSSize {
        guard let screen else { return minimumSize }
        return NSSize(width: min(minimumSize.width, screen.width), height: min(minimumSize.height, screen.height))
    }

    /// The screen that shows the most of `frame`, when it shows enough of it to count.
    static func screen(showing frame: NSRect, among screens: [NSRect]) -> NSRect? {
        func shown(_ screen: NSRect) -> CGFloat {
            let visible = frame.intersection(screen)
            guard !visible.isNull, visible.width >= minimumVisiblePart.width,
                visible.height >= minimumVisiblePart.height
            else { return 0 }
            return visible.width * visible.height
        }
        return screens.filter { shown($0) > 0 }.max { shown($0) < shown($1) }
    }

    private static func showsButtons(of frame: NSRect, on screens: [NSRect]) -> Bool {
        let buttons = NSRect(
            x: frame.minX, y: frame.maxY - titleBarInset, width: buttonsWidth, height: titleBarInset)
        return screens.contains { $0.contains(buttons) }
    }

    /// `size` where `frame`'s top-left corner was, moved as little as it takes to lie inside `screen`.
    private static func frame(of size: NSSize, keepingTopLeftOf frame: NSRect, inside screen: NSRect) -> NSRect {
        let left = min(max(frame.minX, screen.minX), screen.maxX - size.width)
        let top = min(max(frame.maxY, screen.minY + size.height), screen.maxY)
        return NSRect(x: left, y: top - size.height, width: size.width, height: size.height)
    }

    /// The frame the window opens with. A restored frame on a screen is kept when it has an allowed size and its
    /// window buttons can be seen; otherwise it gets an allowed size and moves inside that screen, staying as close
    /// to where it was as it can. A frame outside every screen (a disconnected display, an older layout), and one
    /// that was not restored, is centered on the main screen, shrunk to fit it.
    ///
    /// - Parameter screens: the screens' visible frames, main screen first.
    static func validatedFrame(_ frame: NSRect, screens: [NSRect], isRestored: Bool = true) -> NSRect {
        if isRestored, let screen = screen(showing: frame, among: screens) {
            let smallest = smallestSize(on: screen)
            let size = NSSize(
                width: min(max(frame.width, smallest.width), screen.width),
                height: min(max(frame.height, smallest.height), screen.height))
            if size == frame.size, showsButtons(of: frame, on: screens) { return frame }
            return Self.frame(of: size, keepingTopLeftOf: frame, inside: screen)
        }
        guard let main = screens.first else { return frame }
        let size = NSSize(width: min(frame.width, main.width), height: min(frame.height, main.height))
        return NSRect(
            x: (main.midX - size.width / 2).rounded(), y: (main.midY - size.height / 2).rounded(),
            width: size.width, height: size.height)
    }
}

/// Tells the main window's controller that its window is on another screen, or that the screens changed (`true`).
/// The notification center lets go of it when it is freed.
@MainActor
private final class ScreenObserver: NSObject {
    private let changed: (Bool) -> Void

    init(window: NSWindow, changed: @escaping (Bool) -> Void) {
        self.changed = changed
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged), name: NSWindow.didChangeScreenNotification, object: window)
    }

    @objc private func screensChanged() { changed(true) }
    @objc private func screenChanged() { changed(false) }
}
