#if DEBUG
import AppKit
import LintelSpeech
import LintelUI
import SwiftUI

/// DEBUG only, `--qa-hud dictation:<state>` (`plugins.dictation.qaHUD`): draws the real `DictationHUDView` in the given
/// state in a QA panel, without a microphone, a model or any permission, so `--qa-snapshot` can write it to a file.
/// The panel has the identifier the shell looks for (`QAHUDRequest.identifier`). Not a contract.
///
/// The one moving fixture, `recording-moving` (the cost measurement, `docs/perf.md`), draws no QA panel: it plays
/// scripted levels through the product's own `DictationHUDPanel.show`, so what the panel does on every level is in the
/// measured cost. `--qa-snapshot` and `qaHUDHover` do not apply to it.
@MainActor
final class DictationHUDQA {
    static let settingName = "qaHUD"
    static let panelIdentifier = "lintel.qa.hud"
    /// `plugins.dictation.qaHUDHover` (DEBUG): the pill is drawn in its hover state.
    static let hoverSettingName = "qaHUDHover"
    /// `plugins.dictation.qaHUDReduceMotion` (DEBUG): the pill in its Reduce Motion look.
    static let reduceMotionSettingName = "qaHUDReduceMotion"

    /// A state to draw. `lineCollapsed` is the replaced-microphone line after its 3 s (the amber dot only), set directly
    /// in the model: a fixture never waits for a timer.
    struct Fixture {
        let name: String
        let state: HUDState
        var lineCollapsed = false
        /// Full motion and a new scripted level about 12 times a second, on the product's panel, until `hide()`.
        var moving = false
    }

    /// What a moving fixture plays in a loop: two phrases with a silence between them. No value equals the one before
    /// it (the silence too), so every update changes the state, as a microphone's does.
    static let movingLevels: [Float] = [
        0.15, 0.35, 0.6, 0.8, 0.55, 0.7, 0.9, 0.65, 0.4, 0.75, 0.5, 0.25,
        0.04, 0.02, 0.01, 0.02, 0.01, 0.03, 0.01, 0.02, 0.01, 0.02, 0.03, 0.05,
        0.3, 0.55, 0.85, 1, 0.7, 0.45, 0.6, 0.8, 0.5, 0.35, 0.2, 0.1,
    ]
    /// About 12 levels a second, what the microphone gives the pill while it records.
    static let movingLevelInterval: Duration = .seconds(1) / 12

    private static let usb = InputFallback(requestedName: "USB MICROPHONE", usingName: "MacBook Pro Microphone")

    /// Every state name `--qa-hud dictation:<name>` accepts.
    static let states: [Fixture] = [
        Fixture(name: "allow-microphone", state: .allowMicrophone),
        Fixture(name: "recording", state: .recording(.init(level: 0.6))),
        Fixture(name: "recording-moving", state: .recording(.init(level: 0.6)), moving: true),
        Fixture(name: "recording-escape-unclaimed", state: .recording(.init(level: 0.6, escapeCancels: false))),
        Fixture(name: "recording-microphone-fallback", state: .recording(.init(level: 0.6, fallback: usb))),
        Fixture(
            name: "recording-microphone-fallback-unnamed",
            state: .recording(
                .init(level: 0.6, fallback: InputFallback(requestedName: "USB MICROPHONE", usingName: nil)))),
        Fixture(
            name: "recording-microphone-fallback-collapsed",
            state: .recording(.init(level: 0.6, fallback: usb)), lineCollapsed: true),
        Fixture(name: "loading-model", state: .recording(.init(level: 0.6, loadingModel: true))),
        Fixture(name: "countdown", state: .recording(.init(level: 0.4, secondsLeft: 10))),
        Fixture(name: "finishing", state: .finishing),
        Fixture(name: "pasted", state: .pasted),
        Fixture(name: "pasted-unformatted", state: .pastedUnformatted(all: true)),
        Fixture(name: "pasted-partly-unformatted", state: .pastedUnformatted(all: false)),
        Fixture(name: "provider-too-slow", state: .pastedAsSpoken(.init(.tooSlow, name: "Claude"))),
        Fixture(name: "provider-signed-out", state: .pastedAsSpoken(.init(.notSignedIn, name: "Claude"))),
        Fixture(name: "provider-limit", state: .pastedAsSpoken(.init(.rateLimited, name: "Claude"))),
        Fixture(name: "provider-no-network", state: .pastedAsSpoken(.init(.network, name: "Claude"))),
        Fixture(name: "provider-unavailable", state: .pastedAsSpoken(.init(.unavailable, name: "Claude"))),
        Fixture(name: "copied-no-accessibility", state: .copied(.noAccessibility)),
        Fixture(name: "copied", state: .copied(.targetGone)),
        Fixture(name: "sent-outside", state: .sentOutside),
        Fixture(name: "interrupted-in-history", state: .interrupted(.inHistory)),
        Fixture(name: "interrupted-copied", state: .interrupted(.copied)),
        Fixture(name: "model-missing", state: .problem(.modelMissing)),
        Fixture(name: "model-unavailable", state: .problem(.modelUnavailable)),
        Fixture(name: "model-failed", state: .problem(.modelFailedToLoad)),
        Fixture(name: "speech-model-busy", state: .problem(.speechModelBusy)),
        Fixture(name: "microphone-denied", state: .problem(.microphoneDenied)),
        Fixture(name: "no-microphone", state: .problem(.noMicrophone)),
        Fixture(name: "nothing-heard", state: .problem(.nothingHeard)),
        Fixture(name: "nothing-to-paste", state: .problem(.nothingToPaste)),
    ]

    static func state(named name: String) -> HUDState? { fixture(named: name)?.state }

    static func fixture(named name: String) -> Fixture? { states.first { $0.name == name } }

    private let model = HUDModel()
    private var panel: NSPanel?
    private let sleep: @Sendable (Duration) async throws -> Void
    private let livePresenter: @MainActor (_ reduceMotion: Bool) -> any HUDPresenter
    private var playing: (presenter: any HUDPresenter, task: Task<Void, Never>)?
    private let stage: HumStage

    /// - Parameters:
    ///   - sleep: the time between two levels of a moving fixture; a test passes a manual clock's.
    ///   - presenter: where a moving fixture plays. A test passes a fake, so no window is put on screen.
    ///   - stage: where a still fixture says it is on the screen (the moving one says it through the product's panel).
    init(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        presenter: @escaping @MainActor (_ reduceMotion: Bool) -> any HUDPresenter = {
            DictationHUDQA.productPanel(reduceMotion: $0)
        },
        stage: HumStage = .shared
    ) {
        self.sleep = sleep
        livePresenter = presenter
        self.stage = stage
    }

    /// The product's HUD panel, with no-op buttons. It follows the system's Reduce Motion as in the product, and
    /// `reduceMotion` forces that look.
    static func productPanel(reduceMotion: Bool) -> any HUDPresenter {
        DictationHUDPanel(
            onCancel: {}, onOpenSettings: {},
            reducesMotion: { reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion })
    }

    /// Puts `model` in the state of `fixture`. No fixture depends on a timer: the 3 s line's own timer is off (a
    /// collapsed fixture is set directly) and the hover is the settled one (`hover`) or the real pointer's
    /// (`PillHoverHost`). `reduceMotion` is the Reduce Motion look; otherwise the normal look frozen at one frame, so a
    /// snapshot is the same every run. A moving fixture has full motion and a running clock instead.
    static func configure(_ model: HUDModel, fixture: Fixture, hover: Bool, reduceMotion: Bool) {
        model.lineTimerEnabled = false
        model.motion = reduceMotion ? .reduced : fixture.moving ? .system : .frozen
        model.apply(fixture.state)
        model.microphoneLineVisible = !fixture.lineCollapsed
        // A fixed running time, so a snapshot is the same every run.
        model.qaElapsed = fixture.state.offersCancel && !fixture.moving ? 83 : nil
        model.hover.settle(expanded: hover)
    }

    /// Shows the state; `false` for a name this HUD does not have. `hover` draws the pill in its hover state
    /// (`plugins.dictation.qaHUDHover`); `reduceMotion` its Reduce Motion look (`plugins.dictation.qaHUDReduceMotion`).
    @discardableResult
    func show(named name: String, hover: Bool = false, reduceMotion: Bool = false) -> Bool {
        guard let fixture = Self.fixture(named: name) else { return false }
        hide()
        if fixture.moving {
            play(fixture, reduceMotion: reduceMotion)
            return true
        }
        Self.configure(model, fixture: fixture, hover: hover, reduceMotion: reduceMotion)
        let panel = panel ?? makePanel()
        self.panel = panel
        if let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setFrameOrigin(
                HUDPlacement.origin(
                    visibleFrame: frame, panelSize: panel.frame.size,
                    pillHeight: PillMetrics.height(AppTextSize.current())))
        }
        panel.orderFrontRegardless()
        // A state without a pill shows nothing, so it takes no Hum.
        if fixture.state.pill() != nil { stage.pillAppeared(self) }
        return true
    }

    func hide() {
        playing?.task.cancel()
        playing?.presenter.hide()
        playing = nil
        panel?.orderOut(nil)
        stage.pillLeft(self)
    }

    /// Shows the fixture's recording again for every scripted level, as the controller does while it records.
    private func play(_ fixture: Fixture, reduceMotion: Bool) {
        guard case .recording(var recording) = fixture.state else { return }
        let presenter = livePresenter(reduceMotion)
        let sleep = self.sleep
        let task = Task {
            var index = 0
            while !Task.isCancelled {
                recording.level = Self.movingLevels[index]
                presenter.show(.recording(recording))
                index = (index + 1) % Self.movingLevels.count
                do { try await sleep(Self.movingLevelInterval) } catch { return }
            }
        }
        playing = (presenter, task)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: DictationHUDView.panelSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.identifier = NSUserInterfaceItemIdentifier(Self.panelIdentifier)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isFloatingPanel = true
        // The panel is transparent like the real one. Only `cacheDisplay` (the `--qa-snapshot` PNG) gets a backdrop,
        // cut to the pill (its frame, which the hover model keeps), because it does not draw the glass. A state with
        // no pill has no backdrop either.
        let hover = model.hover
        let host = PillHoverHost(rootView: DictationHUDView(model: model), hover: hover)
        host.backdropShape = { [weak host] bounds in
            let frame = hover.pillFrame
            guard !frame.isEmpty else { return NSBezierPath() }
            let flipped = host?.isFlipped ?? true
            let rect = NSRect(
                x: frame.minX, y: flipped ? frame.minY : bounds.height - frame.maxY, width: frame.width,
                height: frame.height)
            return SnapshotBackdropHostingView<DictationHUDView>.roundedPath(rect, radius: rect.height / 2)
        }
        panel.contentView = host
        return panel
    }
}
#endif
