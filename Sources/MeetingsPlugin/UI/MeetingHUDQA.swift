#if DEBUG
import AppKit
import LintelUI
import SwiftUI

/// DEBUG only, `--qa-hud meeting:<state>` (`plugins.meetings.qaHUD`): draws the real `MeetingHUDView` in the given
/// state in a QA panel, without a microphone, system audio, a model or any permission, so `--qa-snapshot` can write
/// it to a file. The panel has the identifier the shell looks for (`QAHUDRequest.identifier`). Not a contract.
///
/// The one moving fixture, `recording-moving` (the cost measurement, `docs/perf.md`), draws no QA panel: it plays
/// scripted levels through the product's own `MeetingHUDPanel.show`, so what the panel does on every level is in the
/// measured cost. `--qa-snapshot` does not apply to it.
@MainActor
final class MeetingHUDQA {
    static let settingName = "qaHUD"
    static let panelIdentifier = "lintel.qa.hud"

    private static func recording(_ change: (inout MeetingHUDState.Recording) -> Void = { _ in })
        -> MeetingHUDState
    {
        var value = MeetingHUDState.Recording(elapsedSeconds: 754, micLevel: 0.55, systemLevel: 0.35)
        change(&value)
        return .recording(value)
    }

    static let movingName = "recording-moving"
    /// What the moving fixture plays in a loop on both tracks (the system's half a loop behind): two phrases with a
    /// silence between them. No value equals the one before it, so every update changes the state, as a
    /// microphone's does.
    static let movingLevels: [Float] = [
        0.15, 0.35, 0.6, 0.8, 0.55, 0.7, 0.9, 0.65, 0.4, 0.75, 0.5, 0.25,
        0.04, 0.02, 0.01, 0.02, 0.01, 0.03, 0.01, 0.02, 0.01, 0.02, 0.03, 0.05,
        0.3, 0.55, 0.85, 1, 0.7, 0.45, 0.6, 0.8, 0.5, 0.35, 0.2, 0.1,
    ]
    /// About 12 levels a second, what a recording gives the pill.
    static let movingLevelInterval: Duration = .seconds(1) / 12

    /// Every state name `--qa-hud meeting:<name>` accepts.
    static let states: [(name: String, state: MeetingHUDState)] = [
        ("allow-microphone", .allowMicrophone),
        ("recording", recording()),
        (movingName, recording()),
        ("recording-consent", recording { $0.showsConsent = true }),
        ("recording-loading-model", recording { $0.loadingModel = true }),
        ("recording-model-unavailable", recording { $0.modelUnavailable = false }),
        ("recording-countdown", recording { $0.secondsLeft = 120 }),
        ("recording-no-system-audio", recording { $0.noSystemAudio = true }),
        ("recording-no-microphone-audio", recording { $0.noMicrophoneAudio = true }),
        ("recording-low-disk", recording { $0.lowDisk = true }),
        ("recording-write-problem", recording { $0.writeProblem = true }),
        ("recording-detection-failed", recording { $0.detectionFailed = true }),
        ("recording-device-disconnected", recording { $0.lost = [.mic] }),
        ("recording-microphone-not-recorded", recording { $0.unavailable = [.mic] }),
        (
            "recording-microphone-retrying",
            recording {
                $0.unavailable = [.mic]
                $0.retryingMicrophone = true
            }
        ),
        (
            "recording-microphone-fallback",
            recording {
                $0.microphoneFallback = MeetingHUDState.MicrophoneFallback(
                    requested: "USB Microphone", using: "MacBook Pro Microphone")
            }
        ),
        ("recording-system-audio-lost", recording { $0.lost = [.system] }),
        ("recording-microphone-only", recording { $0.recordsSystem = false }),
        ("finishing", .finishing),
        ("processing-transcribing", .processing(.transcribing(remaining: 12))),
        ("processing-speakers", .processing(.recognisingSpeakers)),
        ("processing-closing", .processing(.closing)),
        ("saved", .saved),
        ("saved-incomplete", .savedIncomplete),
        ("ready", .ready(actions: 5)),
        ("model-missing", .problem(.modelMissing)),
        ("model-unavailable", .problem(.modelUnavailable)),
        ("library-unavailable", .problem(.libraryUnavailable)),
        ("microphone-denied", .problem(.microphoneDenied(offersSystemOnly: false))),
        ("microphone-denied-system-only", .problem(.microphoneDenied(offersSystemOnly: true))),
        ("no-audio-input", .problem(.noAudioInput)),
        ("low-disk-at-start", .problem(.lowDiskAtStart)),
        ("still-processing", .problem(.stillProcessing)),
        ("model-being-removed", .problem(.modelBeingRemoved)),
        ("note-recording", .problem(.noteRecording)),
        ("nothing-heard", .problem(.nothingHeard)),
        ("could-not-start", .problem(.couldNotStart)),
        ("failed", .problem(.failed)),
    ]

    static func state(named name: String) -> MeetingHUDState? { states.first { $0.name == name }?.state }

    /// The suggestion pill ("Looks like a meeting in …", "End the recording?") with a fixture app name, so QA can
    /// look at it without a call app that uses the microphone. `--qa-hud meeting:suggestion-meeting`.
    static let suggestions: [(name: String, prompt: SuggestionPrompt)] = [
        ("suggestion-meeting", .meeting(bundleID: "com.google.Chrome", appName: "Google Chrome")),
        ("suggestion-end-recording", .endRecording(appName: "Google Chrome")),
    ]

    static func suggestion(named name: String) -> SuggestionPrompt? { suggestions.first { $0.name == name }?.prompt }

    private let model = MeetingHUDModel()
    private let suggestionModel = SuggestionHUDModel()
    private var panel: NSPanel?
    private let sleep: @Sendable (Duration) async throws -> Void
    private let livePresenter: @MainActor () -> any HUDPresenter
    private var playing: (presenter: any HUDPresenter, task: Task<Void, Never>)?
    private let stage: HumStage

    /// - Parameters:
    ///   - sleep: the time between two levels of the moving fixture; a test passes a manual clock's.
    ///   - presenter: where the moving fixture plays: the plugin's own pill, so what the pill does on every level is
    ///     measured. A test passes a fake, so no window is put on screen.
    ///   - stage: where a still fixture says it is on the screen (the moving one says it through the product's panel).
    init(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        presenter: @escaping @MainActor () -> any HUDPresenter,
        stage: HumStage = .shared
    ) {
        self.sleep = sleep
        livePresenter = presenter
        self.stage = stage
    }

    /// Shows the state; `false` for a name this HUD does not have.
    @discardableResult
    func show(named name: String) -> Bool {
        if let prompt = Self.suggestion(named: name) { return showSuggestion(prompt) }
        guard let state = Self.state(named: name) else { return false }
        hide()
        if name == Self.movingName {
            play()
            return true
        }
        model.motion = .frozen
        model.apply(state)
        let panel = panel ?? makePanel()
        self.panel = panel
        if let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setFrameOrigin(
                SuggestionPlacement.origin(
                    visibleFrame: frame, panelSize: PillMetrics.panelSize,
                    pillHeight: PillMetrics.height(AppTextSize.current()), under: nil))
        }
        panel.orderFrontRegardless()
        stage.pillAppeared(self)
        return true
    }

    /// Shows a running recording again for every scripted level, as the controller does.
    private func play() {
        let presenter = livePresenter()
        let sleep = self.sleep
        let task = Task {
            var recording = MeetingHUDState.Recording(elapsedSeconds: 754)
            var index = 0
            while !Task.isCancelled {
                let levels = Self.movingLevels
                recording.micLevel = levels[index % levels.count]
                recording.systemLevel = levels[(index + levels.count / 2) % levels.count]
                recording.elapsedSeconds = 754 + index / 12
                presenter.show(.recording(recording))
                index += 1
                do { try await sleep(Self.movingLevelInterval) } catch { return }
            }
        }
        playing = (presenter, task)
    }

    private func showSuggestion(_ prompt: SuggestionPrompt) -> Bool {
        suggestionModel.reducesMotion = true
        suggestionModel.prompt = prompt
        let size = NSSize(width: 440, height: 78)
        let panel = panel ?? makeSuggestionPanel(size)
        self.panel = panel
        panel.setContentSize(size)
        if let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 8))
        }
        panel.orderFrontRegardless()
        return true
    }

    private func makeSuggestionPanel(_ size: NSSize) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.identifier = NSUserInterfaceItemIdentifier(Self.panelIdentifier)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isFloatingPanel = true
        let host = SnapshotBackdropHostingView(rootView: SuggestionHUDView(model: suggestionModel))
        host.backdropShape = { SnapshotBackdropHostingView<SuggestionHUDView>.roundedPath($0, radius: 22) }
        panel.contentView = host
        return panel
    }

    func hide() {
        playing?.task.cancel()
        playing?.presenter.hide()
        playing = nil
        panel?.orderOut(nil)
        stage.pillLeft(self)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: PillMetrics.panelSize),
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
        // cut to the pill (its frame, which the hover model keeps), because it does not draw the glass.
        let hover = model.hover
        let host = PillHoverHost(rootView: MeetingHUDView(model: model), hover: hover)
        host.backdropShape = { [weak host] bounds in
            let frame = hover.pillFrame
            guard !frame.isEmpty else { return NSBezierPath() }
            let flipped = host?.isFlipped ?? true
            let rect = NSRect(
                x: frame.minX, y: flipped ? frame.minY : bounds.height - frame.maxY, width: frame.width,
                height: frame.height)
            return SnapshotBackdropHostingView<MeetingHUDView>.roundedPath(rect, radius: rect.height / 2)
        }
        panel.contentView = host
        return panel
    }
}
#endif
