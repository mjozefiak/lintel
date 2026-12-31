import AppKit
import LintelUI
import Observation
import SwiftUI

/// Shows the meeting HUD. The window in the app, a recording fake in tests. Internal to the plugin: only
/// `MeetingsPlugin` uses it (spec: Architecture).
@MainActor
protocol HUDPresenter: AnyObject {
    func show(_ state: MeetingHUDState)
    func hide()
    /// What the ✕ of the message on screen does ("Hide Recording Message"); nothing without such a message.
    func dismissMessage()
}

/// Decides what VoiceOver hears. The pill is shown again for every level and second while recording, so each notice
/// is said once per session (until `reset()`), and the countdown once, when it begins. A state that ends by itself is
/// shown once per event, so it is said every time.
struct MeetingAnnouncementGate {
    private var spoken: Set<String> = []
    private var countingDown = false

    mutating func announce(_ state: MeetingHUDState) -> String? {
        var parts: [String] = []
        if let text = state.announcement, spoken.insert(text).inserted || state.hidesAfter != nil {
            parts.append(text)
        }
        let countdown = state.countdownAnnouncement
        if let countdown, !countingDown { parts.append(countdown) }
        countingDown = countdown != nil
        return parts.isEmpty ? nil : parts.joined(separator: ". ")
    }

    mutating func reset() {
        spoken = []
        countingDown = false
    }
}

/// Everything the pill does besides its window: the state, the hover, how long the recording pill's line has stood,
/// when a final state goes, what VoiceOver hears and where Hum is, so tests build no panel. The timers are the
/// model's, not the controller's: the controller only reports states.
@MainActor @Observable
final class MeetingHUDModel {
    /// How long a problem's line stands before only the amber dot is left (OD-8).
    static let lineDuration: Duration = .seconds(10)
    /// The same for "Using <microphone>" (OD-11).
    static let fallbackLineDuration: Duration = .seconds(4)

    /// What the window still has to do after `show`.
    struct Showing: Equatable {
        /// The pill was not on the screen: the window chooses its screen.
        var appears: Bool
        var announcement: String?
    }

    private(set) var state = MeetingHUDState.finishing
    /// The line of the recording pill has not had its time yet.
    private(set) var lineVisible = true
    /// Which showing of the panel this is. The pill takes a new identity with it: the panel is kept while it is
    /// hidden, and a pill that appears again must not cross-fade from the face Hum had before.
    private(set) var presentation = 0
    /// How the pill moves: the system's Reduce Motion (the panel reads it on every state) or, for QA, a fixed look.
    var motion: LintelRingMotion = .system
    @ObservationIgnored var onAction: (MeetingHUDState.Action) -> Void = { _ in }
    @ObservationIgnored let hover: PillHoverModel
    /// Where this pill says it is on the screen, so Lintel's windows and older pills draw no second Hum.
    @ObservationIgnored let stage: HumStage
    /// A final state has had its time: the window goes off the screen.
    @ObservationIgnored var onExpired: () -> Void = {}
    @ObservationIgnored private let usesAssistiveTechnology: () -> Bool
    @ObservationIgnored private var shownState: MeetingHUDState?
    @ObservationIgnored private var announcements = MeetingAnnouncementGate()
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var wasCleared = false
    @ObservationIgnored private var lineNotice: MeetingHUDState.Notice?
    @ObservationIgnored private var lineTask: Task<Void, Never>?

    /// - Parameters:
    ///   - stage: the app's `HumStage`; a test passes its own.
    ///   - usesAssistiveTechnology: VoiceOver or Switch Control runs.
    ///   - sleep: the time until a final state goes, of the line and of the hover; a test passes a manual clock's.
    init(
        stage: HumStage = .shared,
        usesAssistiveTechnology: @escaping () -> Bool = {
            NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
        },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.stage = stage
        self.usesAssistiveTechnology = usesAssistiveTechnology
        self.sleep = sleep
        hover = PillHoverModel(sleep: sleep)
    }

    /// What is drawn now: hovering brings a gone line back.
    var pill: PillContent { state.pill(lineVisible: lineVisible || hover.isExpanded) }

    /// Shows `new`. A change of state (not an update of the running recording) collapses the hover, so a pill that
    /// appears under the pointer does not expand until the pointer moves.
    func apply(_ new: MeetingHUDState) {
        if wasCleared {
            wasCleared = false
            presentation += 1
        }
        if !(state.isRecording && new.isRecording) { hover.reset() }
        state = new
        followLine(of: new)
    }

    /// The pill is on the screen with `new`; the running recording comes here again for every level.
    func show(_ new: MeetingHUDState) -> Showing {
        // A different screen (or a different problem) restarts the hide timer, and so does a state that ends by
        // itself and is shown again; the recording refreshes every second and has no timer.
        let restarts =
            shownState.map { MeetingHUDPanel.screen($0) != MeetingHUDPanel.screen(new) } ?? true
            || new.hidesAfter != nil
        let appears = shownState == nil
        shownState = new
        apply(new)
        stage.pillAppeared(self)
        if restarts { restartHideTimer(for: new) }
        return Showing(appears: appears, announcement: announcements.announce(new))
    }

    /// The panel went away: forget the hover and the timers.
    func hide() {
        hideTask?.cancel()
        hideTask = nil
        shownState = nil
        announcements.reset()
        wasCleared = true
        hover.reset()
        lineTask?.cancel()
        lineTask = nil
        lineNotice = nil
        lineVisible = true
        stage.pillLeft(self)
    }

    /// What the ✕ of the message on screen does; nothing without such a message.
    func dismissMessage() {
        guard let shownState,
            let close = shownState.actions.first(where: { $0 == .dismiss || $0 == .close })
        else { return }
        onAction(close)
    }

    /// A button of the pill was pressed (or its accessibility action ran).
    func perform(_ id: String) {
        guard let action = MeetingHUDState.Action(rawValue: id), state.actions.contains(action) else { return }
        onAction(action)
    }

    private func restartHideTimer(for state: MeetingHUDState) {
        hideTask?.cancel()
        hideTask = nil
        // Asked each time: VoiceOver and Switch Control are switched on and off while Lintel runs.
        guard let delay = state.hidesAfter(assisted: usesAssistiveTechnology()) else { return }
        let sleep = self.sleep
        hideTask = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.hide()
            self?.onExpired()
        }
    }

    /// A line starts when the recording gets another notice, not with every level. The countdown is a clock and the
    /// reminder's time is the controller's.
    private func followLine(of state: MeetingHUDState) {
        var notice: MeetingHUDState.Notice?
        if case .recording(let recording) = state { notice = recording.notice }
        if case .limitCountdown? = notice { notice = nil }
        if notice == .consent { notice = nil }
        guard notice != lineNotice else { return }
        lineNotice = notice
        lineTask?.cancel()
        lineTask = nil
        lineVisible = true
        guard let notice else { return }
        let duration: Duration
        if case .microphoneFallback = notice {
            duration = Self.fallbackLineDuration
        } else {
            duration = Self.lineDuration
        }
        let sleep = self.sleep
        lineTask = Task { [weak self] in
            do { try await sleep(duration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.lineVisible = false
        }
    }
}

/// The meeting pill, at the top of the screen with the mouse: a non-activating panel that never takes the focus from
/// the app the user is meeting in. A fixed transparent 580 × 56 pt frame, of which only the pill takes the mouse. It
/// is visible in screen sharing on purpose: the people on the call can see that the meeting is being recorded.
@MainActor
final class MeetingHUDPanel: HUDPresenter {
    private let model = MeetingHUDModel()
    private var panel: NSPanel?
    /// The screen the pill stands on: chosen when the pill appears, and again only when that screen goes away.
    private var screen: Screen?
    private var screenObserver: (any NSObjectProtocol)?
    private let reducesMotion: () -> Bool

    init(
        onAction: @escaping (MeetingHUDState.Action) -> Void,
        reducesMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.reducesMotion = reducesMotion
        model.onAction = onAction
        model.onExpired = { [weak self] in self?.orderOut() }
        // A message that no update follows ("Ready", 8 s) has to move too.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    func show(_ state: MeetingHUDState) {
        model.motion = reducesMotion() ? .reduced : .system
        let showing = model.show(state)
        let panel = panel ?? makePanel()
        self.panel = panel
        // Chosen anew when the pill appears; while it stays, it does not follow the mouse.
        if showing.appears { screen = nil }
        place(panel)
        panel.orderFrontRegardless()
        if let announcement = showing.announcement { Self.post(announcement, from: panel) }
    }

    func hide() {
        model.hide()
        orderOut()
    }

    func dismissMessage() {
        model.dismissMessage()
    }

    private func orderOut() {
        panel?.orderOut(nil)
    }

    private func screensChanged() {
        if let panel, panel.isVisible { place(panel) }
    }

    /// One screen of the Mac: its display number and where windows may stand on it now.
    struct Screen: Equatable {
        var id: UInt32
        var visibleFrame: CGRect
    }

    /// The screen the pill stands on, as that screen is now: the one it had while it is connected, else the one with
    /// the mouse, as when the pill appears. The stop button must stay where it can be pressed.
    static func standing(on kept: Screen?, connected: [Screen], withMouse: () -> Screen?) -> Screen? {
        connected.first { $0.id == kept?.id } ?? withMouse()
    }

    /// Which screen the state is: the recording and its updates are one screen, every problem its own.
    static func screen(_ state: MeetingHUDState) -> String {
        switch state {
        case .allowMicrophone: "allowMicrophone"
        case .recording: "recording"
        case .finishing: "finishing"
        case .processing: "processing"
        case .saved: "saved"
        case .savedIncomplete: "savedIncomplete"
        case .ready: "ready"
        case .problem(let problem): "problem.\(problem)"
        }
    }

    /// The pill's window, still empty and off the screen. Internal so a test sees that it cannot take the keyboard.
    static func makeWindow() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: PillMetrics.panelSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isFloatingPanel = true
        // Lintel is usually not the active app, and the short button's tooltip still has to show.
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        return panel
    }

    private func makePanel() -> NSPanel {
        let panel = Self.makeWindow()
        panel.contentView = PillHoverHost(
            rootView: HumPillScope(model.stage, pill: model) { MeetingHUDView(model: model) }, hover: model.hover)
        return panel
    }

    /// Top centre of the chosen screen, under the menu bar; the dictation pill sits at the bottom.
    private func place(_ panel: NSPanel) {
        // Asked each time: the Dock, the resolution and the screens change while a meeting is recorded.
        screen = Self.standing(
            on: screen, connected: NSScreen.screens.compactMap(Screen.init), withMouse: Self.screenWithTheMouse)
        guard let screen else { return }
        panel.setFrameOrigin(
            SuggestionPlacement.origin(
                visibleFrame: screen.visibleFrame, panelSize: PillMetrics.panelSize,
                pillHeight: PillMetrics.height(AppTextSize.current()), under: nil))
    }

    private static func screenWithTheMouse() -> Screen? {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        return screen.flatMap(Screen.init)
    }

    private static func post(_ text: String, from panel: NSPanel) {
        NSAccessibility.post(
            element: panel, notification: .announcementRequested,
            userInfo: [
                NSAccessibility.NotificationUserInfoKey.announcement: text,
                NSAccessibility.NotificationUserInfoKey.priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }
}

extension MeetingHUDPanel.Screen {
    /// `nil` for a screen without a number, which no screen of a Mac is.
    fileprivate init?(_ screen: NSScreen) {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber else { return nil }
        self.init(id: number.uint32Value, visibleFrame: screen.visibleFrame)
    }
}

struct MeetingHUDView: View {
    let model: MeetingHUDModel

    var body: some View {
        LintelTextSizeScope(size: AppTextSize.current) {
            PillHoverRoot(model.pill, hover: model.hover, onAction: { model.perform($0) })
                .id(model.presentation)
                .environment(\.lintelRingMotion, model.motion)
        }
    }
}
