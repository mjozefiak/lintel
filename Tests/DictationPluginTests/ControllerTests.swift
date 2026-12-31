import Foundation
import LintelCore
import LintelKit
import LintelTestSupport
import Synchronization
import Testing
import os

@testable import DictationPlugin
@testable import LintelSpeech

@MainActor final class FakeHUD: HUDPresenter {
    private(set) var states: [HUDState] = []
    private(set) var hidden = 0
    /// Told about every state as it is shown.
    var onShow: ((HUDState) -> Void)?
    var onHide: (() -> Void)?
    func show(_ state: HUDState) {
        states.append(state)
        onShow?(state)
    }
    func hide() {
        hidden += 1
        onHide?()
    }

    var last: HUDState? { states.last }
    /// The states without the level updates of a recording.
    var milestones: [String] {
        states.compactMap { state in
            switch state {
            case .recording: "recording"
            case .finishing: "finishing"
            case .pasted: "pasted"
            case .pastedUnformatted(let all): "pastedUnformatted:\(all)"
            case .pastedAsSpoken(let notice): "pastedAsSpoken:\(notice.kind)"
            case .copied: "copied"
            case .sentOutside: "sentOutside"
            case .interrupted(let text): "interrupted:\(text)"
            case .problem(let problem): "problem:\(problem)"
            case .allowMicrophone: "allow"
            }
        }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }
}

final class FakeAuthorizer: MicrophoneAuthorizer, @unchecked Sendable {
    let access = Mutex<MicrophoneAccess>(.granted)
    let grantsWhenAsked = Mutex(true)
    let asked = Mutex(0)

    func status() -> MicrophoneAccess { access.withLock { $0 } }

    func requestAccess() async -> Bool {
        asked.withLock { $0 += 1 }
        return grantsWhenAsked.withLock { $0 }
    }
}

@MainActor
@Suite struct DictationControllerTests {
    @MainActor final class Rig {
        let hud = FakeHUD()
        /// The next controller's HUD instead of the fake: a real panel.
        var presenter: (any HUDPresenter)?
        let authorizer = FakeAuthorizer()
        let engine = FakeEngine()
        var lease: SpeechEngineLease
        let directory: TemporaryDirectory
        let paste = TextPasterTests.Rig()
        let models: ModelManager
        let package: ModelPackage
        var escapeHandler: (@MainActor @Sendable () -> Void)?
        var escapeReleases = 0
        var escapeAvailable = true
        var settingsOpened = 0
        var audioSeconds = 5.0
        var ranges = [(1 * AudioFormat.sampleRate)..<(2 * AudioFormat.sampleRate)]
        var audioStarted = 0
        var inputFallback: InputFallback?
        /// The next recordings' microphone does not start, or goes away right after the audio.
        var microphoneFails = false
        var microphoneEndsEarly = false
        let claim = RecordingClaim()
        /// The next recording's microphone, instead of the scripted one.
        var makeInput: (@MainActor () -> any AudioInput)?
        /// The next recording's speech detector, instead of the scripted one.
        var makeVAD: (@MainActor () -> any VoiceActivityDetector)?
        /// Measures how long switching off waits for a microphone; by default it waits until the microphone answers.
        var closeClock: any Clock<Duration> = NeverClock()
        /// Told when a recording reads its model package, right after the permission check.
        var onPackage: (@MainActor () -> Void)?
        /// How each recording's session tells the controller something, in the order they were made.
        var sessionEvents: [@Sendable (DictationSession.Event) -> Void] = []
        var formatter: (any TextFormatter)?
        var beforeFlush: @Sendable () async -> Void = {}
        /// A formatter made anew for each dictation, as the plugin makes it; wins over `formatter`.
        var makeFormatter: (() -> (any TextFormatter)?)?
        var takeOutsideNotice: () -> Bool = { false }
        var replaceTerms: @Sendable (String) -> String = { $0 }
        var recorded: [DictationEntry] = []
        /// Whether the history takes what it is handed (off, or a failed write, when `false`).
        var historySaves = true
        /// Holds back the history's answer about an entry until opened.
        var historyGate: Gate?
        /// Whether the history is on, as a quit asks.
        var historyOn = true
        /// Rung when the history is handed an entry.
        let historyBell = ChangeBell()
        var mode = FormatMode.raw
        var now = ContinuousClock.now
        var installed = true
        var formatterModelName: String? = "qwen"

        init() throws {
            directory = try TemporaryDirectory()
            let clock = paste.clock
            lease = SpeechEngineLease(sleep: { try await clock.sleep(for: $0) })
            let data = Data("model".utf8)
            package = ModelPackage(
                id: "fixture", title: "Fixture", license: "MIT", attribution: "",
                sources: [
                    ModelSource(
                        repository: "test/x", revision: "r", into: "",
                        files: [ModelFile(path: "weights.bin", size: data.count, sha256: "unused")])
                ])
            models = ModelManager(directory: directory.url.appending(path: "Models"))
            let folder = directory.url.appending(path: "Models/fixture", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: "weights.bin"))
        }

        func removeModel() throws {
            try FileManager.default.removeItem(at: directory.url.appending(path: "Models/fixture"))
        }

        func controller(keepWarm: Duration = .seconds(600), paster: TextPaster? = nil) -> DictationController {
            let hud = hud
            let engine = engine
            let lease = lease
            let rig = self
            return DictationController(
                .init(
                    authorizer: authorizer, models: models,
                    package: { [package] in
                        rig.onPackage?()
                        return package
                    },
                    customFolder: { nil },
                    makeSession: { folder, onEvent in
                        rig.audioStarted += 1
                        rig.sessionEvents.append(onEvent)
                        return DictationSession(
                            audio: rig.makeInput?()
                                ?? ScriptedAudioInput(
                                    seconds: rig.audioSeconds, failsToStart: rig.microphoneFails,
                                    endsEarly: rig.microphoneEndsEarly, fallback: rig.inputFallback),
                            vad: rig.makeVAD?() ?? RangeVAD(rig.ranges),
                            engine: engine, formatter: rig.makeFormatter?() ?? rig.formatter,
                            beforeFlush: rig.beforeFlush,
                            replaceTerms: rig.replaceTerms,
                            modelFolder: folder, lease: lease,
                            keepWarm: { keepWarm }, onEvent: onEvent)
                    },
                    lease: lease, paster: paster ?? paste.paster(), hud: presenter ?? hud,
                    claimEscape: { handler in
                        rig.escapeHandler = handler
                        guard rig.escapeAvailable else { return .inactive }
                        return EscapeKeyClaim(isActive: true) { rig.escapeReleases += 1 }
                    },
                    openSettings: { rig.settingsOpened += 1 },
                    clock: paste.clock, now: { rig.now },
                    recordHistory: {
                        rig.recorded.append($0)
                        rig.historyBell.ring()
                        let saves = rig.historySaves
                        let gate = rig.historyGate
                        return Task {
                            await gate?.wait()
                            return saves
                        }
                    },
                    keepsHistory: { rig.historyOn },
                    isUserAway: { rig.paste.workspace.isUserAway },
                    observeUserAway: { rig.paste.workspace.observeUserAway($0) },
                    frontmostBundleID: { "com.example.target" },
                    formatMode: { rig.mode }, speechModelID: { "fixture" }, formatterModel: { rig.formatterModelName },
                    takeOutsideNotice: { rig.takeOutsideNotice() }, claim: claim, closeClock: rig.closeClock))
        }

        func tearDown() { paste.pasteboard.release() }
    }

    /// Polls until `condition` holds, for at most ten seconds. A fixed sleep is not enough on a loaded runner.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// Waits until the HUD shows a final state.
    private func settle(_ rig: Rig) async {
        await waitUntil {
            if let last = rig.hud.last, last.hidesAfter != nil { return true }
            return false
        }
    }

    /// Waits until recording has started (the controller starts it asynchronously).
    private func recording(_ rig: Rig) async {
        await waitUntil { rig.hud.milestones.contains("recording") }
    }

    @Test func theCountdownOnThePillIsTheCurrentOneAndIsSaidOnceARecording() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        func secondsLeft() -> Int? {
            if case .recording(let state) = rig.hud.last { state.secondsLeft } else { nil }
        }
        for round in 0..<2 {
            controller.menu()
            await waitUntil { rig.sessionEvents.count == round + 1 }
            // A new recording starts without a number.
            #expect(secondsLeft() == nil)
            rig.sessionEvents[round](.limitApproaching(secondsLeft: 120))
            rig.sessionEvents[round](.limitApproaching(secondsLeft: 119))
            await waitUntil { secondsLeft() == 119 }
            #expect(rig.hud.last?.accessibilityLabel().contains("Stops in 119 s") == true)
            controller.cancel()
        }
        var gate = AnnouncementGate()
        let said = rig.hud.states.compactMap { gate.announce($0) }.filter { $0.contains("Stops in") }
        #expect(said == ["Stops in 120 s", "Stops in 120 s"])
    }

    @Test func tapToStartTapToStopPastesTheText() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.keyEvent(.down)
        rig.now += .milliseconds(100)
        controller.keyEvent(.up)
        await recording(rig)
        controller.keyEvent(.down)
        controller.keyEvent(.up)
        await settle(rig)

        #expect(rig.hud.milestones == ["recording", "finishing", "pasted"])
        #expect(rig.paste.pasteboard.string() == "segment 1")
        #expect(rig.paste.events.posts == 1)
        #expect(rig.escapeReleases == 1)
        #expect(controller.lastRawText == "segment 1")
        #expect(!controller.isBusy)
    }

    @Test func theControllerStaysProcessingUntilTheClipboardIsRestored() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.paste.pasteboard.setString("what I copied before")
        let paster = rig.paste.paster()
        let controller = rig.controller(paster: paster)
        var duringDelay: [BusyReason?] = []
        rig.paste.clock.onSleep { duration in
            if duration == TextPaster.restoreDelay { duringDelay.append(controller.busyReason) }
        }
        // The dictation itself is over (the gesture is idle); only the restore of the clipboard is left.
        #expect(controller.busyReason == nil)
        await paster.paste("dictated")
        #expect(controller.busyReason == .processing)
        await paster.pendingRestore?.value
        #expect(duringDelay == [.processing])
        #expect(rig.paste.pasteboard.string() == "what I copied before")
        #expect(controller.busyReason == nil)
    }

    @Test func holdToTalkPastesAtKeyUp() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.keyEvent(.down)
        await recording(rig)
        rig.now += .milliseconds(900)
        controller.keyEvent(.up)
        await settle(rig)
        #expect(rig.hud.milestones == ["recording", "finishing", "pasted"])
        #expect(rig.paste.pasteboard.string() == "segment 1")
    }

    @Test func escapeCancelsAndNothingIsPasted() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.keyEvent(.down)
        await recording(rig)
        let escape = try #require(rig.escapeHandler)
        escape()
        await waitUntil { rig.hud.hidden >= 1 }
        #expect(rig.hud.hidden == 1)
        #expect(rig.paste.events.posts == 0)
        #expect(rig.paste.pasteboard.string() == nil)
        #expect(rig.escapeReleases == 1)
        #expect(!controller.isBusy)
        // The key-up of the cancelled press does nothing.
        controller.keyEvent(.up)
        #expect(!controller.isBusy)
    }

    @Test func anUnavailableMicrophoneIsSaidInTheHUDWhileRecordingGoesOn() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.inputFallback = InputFallback(requestedName: "USB MICROPHONE", usingName: "MacBook Pro Microphone")
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        await waitUntil {
            rig.hud.states.contains { if case .recording(let r) = $0 { r.fallback != nil } else { false } }
        }
        guard
            case .recording(let recording)? = rig.hud.states.last(where: {
                if case .recording(let r) = $0 { r.fallback != nil } else { false }
            })
        else {
            Issue.record("no recording state with a fallback")
            return
        }
        let state = HUDState.recording(recording)
        // The pill shows the input that is used; VoiceOver and the announcement also name the missing device.
        let message = "“USB MICROPHONE” unavailable – using “MacBook Pro Microphone”"
        #expect(state.pill()?.text == "Using MacBook Pro Microphone")
        #expect(state.announcement == message)
        #expect(state.accessibilityLabel().contains("USB MICROPHONE"))
        #expect(!state.accessibilityLabel().contains("AppleUSBAudioEngine"))
        #expect(state.offersCancel)
        controller.cancel()
    }

    @Test func aRecordingOnTheChosenMicrophoneHasNoNotice() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        #expect(rig.hud.states.allSatisfy { $0.pill()?.text == nil })
        controller.cancel()
    }

    @Test func theHUDSaysWhenEscapeCouldNotBeClaimed() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.escapeAvailable = false
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        guard case .recording(let recording)? = rig.hud.states.first(where: { $0.offersCancel }) else {
            Issue.record("no recording state")
            return
        }
        #expect(!recording.escapeCancels)
        #expect(HUDState.recording(recording).accessibilityLabel().contains("✕ cancels"))
        #expect(HUDState.recording(recording).pill()?.close?.visibility == .always)
        controller.cancel()
    }

    @Test func theMenuStartsAToggleRecordingAndEndsIt() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)
        #expect(rig.hud.milestones == ["recording", "finishing", "pasted"])
    }

    @Test func withoutAModelNothingIsRecorded() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        try rig.removeModel()
        let controller = rig.controller()
        controller.keyEvent(.down)
        await settle(rig)
        #expect(rig.hud.milestones == ["problem:modelMissing"])
        #expect(rig.audioStarted == 0)
        #expect(!controller.isBusy)
        #expect(HUDState.problem(.modelMissing).pill()?.action?.id == HUDPillAction.openModels)
    }

    @Test func aDeniedMicrophoneShowsAMessageAndNeverRecords() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.authorizer.access.withLock { $0 = .denied }
        let controller = rig.controller()
        controller.keyEvent(.down)
        await settle(rig)
        #expect(rig.hud.milestones == ["problem:microphoneDenied"])
        #expect(rig.audioStarted == 0)
        #expect(rig.authorizer.asked.withLock { $0 } == 0)
    }

    @Test func theMicrophoneIsAskedForOnTheKeyPressOnly() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.authorizer.access.withLock { $0 = .notDetermined }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        #expect(rig.authorizer.asked.withLock { $0 } == 1)
        #expect(rig.hud.milestones.first == "allow")
        #expect(rig.hud.milestones.contains("recording"))
        controller.cancel()

        let refused = try Rig()
        defer { refused.tearDown() }
        refused.authorizer.access.withLock { $0 = .notDetermined }
        refused.authorizer.grantsWhenAsked.withLock { $0 = false }
        let second = refused.controller()
        second.keyEvent(.down)
        await settle(refused)
        #expect(refused.hud.milestones == ["allow", "problem:microphoneDenied"])
        #expect(refused.audioStarted == 0)
    }

    @Test func aRecordingWithoutSpeechSaysNothingWasHeard() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.ranges = []
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)
        #expect(rig.hud.milestones == ["recording", "finishing", "problem:nothingHeard"])
        #expect(rig.paste.events.posts == 0)
        #expect(controller.lastRawText == nil)
    }

    @Test func aSecondPressWhileFinishingIsIgnored() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.engine.delays = [1: .milliseconds(200)]
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await waitUntil { rig.hud.milestones.contains("finishing") }
        controller.keyEvent(.down)
        controller.keyEvent(.up)
        controller.menu()
        await settle(rig)
        #expect(rig.hud.milestones == ["recording", "finishing", "pasted"])
        #expect(rig.audioStarted == 1)
        #expect(rig.paste.events.posts == 1)
    }

    @Test func theModelIsUnloadedAfterTheKeepWarmTime() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller(keepWarm: .seconds(600))
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)
        // The test clock returns at once, so the keep-warm timer fires right away.
        await waitUntil { rig.engine.state.withLock { $0.unloads } >= 1 }
        #expect(rig.engine.state.withLock { $0.unloads } >= 1)
        #expect(rig.paste.clock.sleeps.contains(.seconds(600)))
    }

    @Test func shuttingDownDropsTheRecording() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        await controller.shutDown()
        #expect(rig.escapeReleases == 1)
        #expect(rig.paste.events.posts == 0)
        #expect(rig.engine.state.withLock { $0.unloads } == 1)
    }

    // MARK: Formatting

    @Test func formattedTextIsPastedAndTheRawTextIsKept() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.formatter = StubFormatter { chunk, _ in FormatResult(text: "Clean: \(chunk)", outcome: .formatted) }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)

        #expect(rig.paste.pasteboard.string() == "Clean: segment 1")
        #expect(controller.lastRawText == "segment 1")
        #expect(rig.hud.milestones == ["recording", "finishing", "pasted"])
    }

    @Test func aFallbackIsAnnouncedAndTheRawTextIsPasted() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.formatter = StubFormatter { chunk, _ in FormatResult(text: chunk, outcome: .fellBack(.unreachable)) }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)

        #expect(rig.paste.pasteboard.string() == "segment 1")
        #expect(rig.hud.last == .pastedUnformatted(all: true))
    }

    @Test func aProviderThatWasTooSlowIsAnnouncedInOneLineAndTheRawTextIsPasted() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.formatter = StubFormatter { chunk, _ in FormatResult(text: chunk, outcome: .fellBack(.tooSlow)) }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)

        #expect(rig.paste.pasteboard.string() == "segment 1")
        #expect(rig.hud.last == .pastedAsSpoken(.init(.tooSlow, name: "Claude")))
        #expect(rig.hud.milestones.last == "pastedAsSpoken:tooSlow")
    }

    @Test func aSignedOutProviderIsAnnouncedWithItsOwnLine() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.formatter = StubFormatter { chunk, _ in
            FormatResult(text: chunk, outcome: .fellBack(.provider(.notSignedIn)))
        }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)
        #expect(rig.hud.last == .pastedAsSpoken(.init(.notSignedIn, name: "Claude")))
    }

    @Test func aProviderThatTidiedEverythingShowsTheNormalPastedState() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.formatter = StubFormatter { chunk, _ in FormatResult(text: "Clean: \(chunk)", outcome: .formatted) }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)
        // No provider line in the normal state: it looks like any other dictation.
        #expect(rig.hud.milestones == ["recording", "finishing", "pasted"])
    }

    @Test func pasteLastRawPastesTheTranscriptWithoutFormatting() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.formatter = StubFormatter { _, _ in FormatResult(text: "Formatted", outcome: .formatted) }
        // What each Command-V pastes. Read as it goes out: the paste gives the clipboard back right after it, here
        // with no delay, so a later look finds the text that was there before.
        var pasted: [String?] = []
        let posts = CountLatch()
        rig.paste.events.onPost = {
            pasted.append(rig.paste.pasteboard.string())
            posts.increment()
        }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)

        controller.pasteLastRaw()
        await posts.wait(atLeast: 2, "the second paste")
        #expect(pasted == ["Formatted", "segment 1"])
    }

    @Test func pasteLastRawWithNothingDictatedSaysSo() throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.pasteLastRaw()
        #expect(rig.hud.last == .problem(.nothingToPaste))
        #expect(rig.paste.events.posts == 0)
    }

    // MARK: History

    private func dictate(_ rig: Rig, _ controller: DictationController) async throws {
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)
    }

    @Test func aRawDictationIsRecordedAfterThePaste() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        try await dictate(rig, controller)

        await waitUntil { !rig.recorded.isEmpty }
        let entry = try #require(rig.recorded.first)
        #expect(rig.recorded.count == 1)
        #expect(entry.rawText == "segment 1")
        #expect(entry.formattedText == nil)
        #expect(entry.formatMode == .raw)
        #expect(entry.formatStatus == .none)
        #expect(entry.pasteResult == .pasted)
        #expect(entry.targetBundleID == "com.example.target")
        #expect(entry.speechModelID == "fixture")
        #expect(entry.formatterModel == nil)
    }

    @Test func aRawDictationChangedByTheVocabularyKeepsThePastedTextAsFormatted() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let replacer = TermReplacer(entries: [.init(term: "Seg-One", aliases: ["segment 1"])])
        rig.replaceTerms = { replacer.apply(to: $0) }
        let controller = rig.controller()
        try await dictate(rig, controller)

        await waitUntil { !rig.recorded.isEmpty }
        let entry = try #require(rig.recorded.first)
        #expect(rig.paste.pasteboard.string() == "Seg-One")
        #expect(entry.rawText == "segment 1")
        #expect(entry.formattedText == "Seg-One")
        #expect(entry.formatMode == .raw)
        #expect(entry.formatStatus == .none)
    }

    @Test func aRawDictationTheVocabularyDidNotChangeHasNoFormattedText() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let replacer = TermReplacer(entries: [.init(term: "Kafka", aliases: ["kafka"])])
        rig.replaceTerms = { replacer.apply(to: $0) }
        let controller = rig.controller()
        try await dictate(rig, controller)

        await waitUntil { !rig.recorded.isEmpty }
        let entry = try #require(rig.recorded.first)
        #expect(entry.rawText == "segment 1")
        #expect(entry.formattedText == nil)
    }

    @Test func aCleanedDictationKeepsBothVersions() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.mode = .clean
        rig.formatter = StubFormatter { chunk, _ in FormatResult(text: "Clean \(chunk)", outcome: .formatted) }
        let controller = rig.controller()
        try await dictate(rig, controller)

        await waitUntil { !rig.recorded.isEmpty }
        let entry = try #require(rig.recorded.first)
        #expect(entry.rawText == "segment 1")
        #expect(entry.formattedText == "Clean segment 1")
        #expect(entry.formatMode == .clean)
        #expect(entry.formatStatus == .ok)
        #expect(entry.formatterModel == "qwen")
    }

    @Test func theHistoryNamesTheModelThatWasChosenWhenTheDictationStarted() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.mode = .clean
        rig.formatterModelName = "cli:claude-code/sonnet"
        rig.formatter = StubFormatter { chunk, _ in FormatResult(text: "Clean \(chunk)", outcome: .formatted) }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        // The source is switched while the dictation runs: this dictation still went to the provider.
        rig.formatterModelName = "qwen"
        controller.menu()
        await settle(rig)

        await waitUntil { !rig.recorded.isEmpty }
        let entry = try #require(rig.recorded.first)
        #expect(entry.formatterModel == "cli:claude-code/sonnet")
    }

    @Test func aFailedFormattingIsRecordedAsFailedWithoutAFormattedText() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.mode = .clean
        rig.formatter = StubFormatter { chunk, _ in FormatResult(text: chunk, outcome: .fellBack(.unreachable)) }
        let controller = rig.controller()
        try await dictate(rig, controller)

        await waitUntil { !rig.recorded.isEmpty }
        let entry = try #require(rig.recorded.first)
        #expect(entry.formatStatus == .failed)
        #expect(entry.formattedText == nil)
        #expect(entry.bestText == "segment 1")
    }

    @Test func aCopyOnlyResultIsRecordedWithoutATarget() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.paste.permissions.states[.accessibility] = .denied
        let controller = rig.controller()
        try await dictate(rig, controller)

        await waitUntil { !rig.recorded.isEmpty }
        let entry = try #require(rig.recorded.first)
        #expect(entry.pasteResult == .copied)
        #expect(entry.targetBundleID == nil)
    }

    @Test func aCancelledOrSilentRecordingLeavesNoEntry() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.cancel()
        await waitUntil { rig.hud.hidden >= 1 }
        #expect(rig.recorded.isEmpty)
    }

    @Test func pastingTheRawVersionAndFromTheHistoryGiveTheClipboardBack() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.paste.pasteboard.writeTypes(["public.utf8-plain-text": Data("X".utf8)])
        let controller = rig.controller()
        controller.menu()
        await recording(rig)
        controller.menu()
        await settle(rig)
        await waitUntil { rig.paste.pasteboard.string() == "X" }
        #expect(rig.paste.pasteboard.string() == "X")

        controller.pasteLastRaw()
        await waitUntil { rig.paste.events.posts == 2 && rig.paste.pasteboard.string() == "X" }
        #expect(rig.paste.pasteboard.string() == "X", "the raw version stayed on the clipboard")

        await controller.pasteFromHistory("from the history", into: 501)
        await waitUntil { rig.paste.pasteboard.string() == "X" }
        #expect(rig.paste.events.posts == 3)
        #expect(rig.paste.pasteboard.string() == "X", "the history paste stayed on the clipboard")
    }

    @Test func pastingFromTheHistoryDoesNotRecordAgain() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        await controller.pasteFromHistory("from the history", into: 501)
        #expect(rig.paste.pasteboard.string() == "from the history")
        #expect(rig.recorded.isEmpty)
    }
}

@Suite struct HUDStateTests {
    @Test func everyStateHasAPillAndTheRightButtons() {
        let states: [HUDState] = [
            .allowMicrophone, .recording(.init()), .recording(.init(loadingModel: true)), .finishing, .pasted,
            .copied(.noAccessibility), .copied(.secureEventInput), .problem(.modelMissing),
            .problem(.modelUnavailable), .problem(.modelFailedToLoad), .problem(.microphoneDenied),
            .problem(.noMicrophone), .problem(.nothingHeard), .problem(.nothingToPaste),
            .problem(.speechModelBusy),
            .pastedUnformatted(all: true), .pastedUnformatted(all: false),
            .pastedAsSpoken(.init(.tooSlow, name: "Claude")), .pastedAsSpoken(.init(.notSignedIn, name: "Claude")),
            .pastedAsSpoken(.init(.rateLimited, name: "Claude")), .pastedAsSpoken(.init(.network, name: "Claude")),
            .pastedAsSpoken(.init(.unavailable, name: "Claude")),
        ]
        for state in states {
            // A partial cleanup shows nothing (OD-4); every other state is a pill with its words.
            if state == .pastedUnformatted(all: false) {
                #expect(state.pill() == nil)
                continue
            }
            #expect(state.pill() != nil)
            #expect(!state.accessibilityLabel().isEmpty)
        }
        #expect(HUDState.recording(.init()).offersCancel)
        #expect(!HUDState.finishing.offersCancel)
        #expect(HUDState.pasted.hidesAfter == .milliseconds(600))
        #expect(HUDState.recording(.init()).hidesAfter == nil)
    }

    @Test func announcementsAreForStartStopResultsAndTheStartOfTheCountdownNotForLevels() {
        #expect(HUDState.recording(.init()).announcement != nil)
        #expect(HUDState.recording(.init(level: 0.9)).announcement == HUDState.recording(.init()).announcement)
        #expect(HUDState.recording(.init(loadingModel: true)).announcement == nil)
        // Not "Recording started" again: the countdown has its own words, said once (`AnnouncementGate`).
        #expect(HUDState.recording(.init(secondsLeft: 30)).announcement == nil)
        #expect(HUDState.recording(.init(secondsLeft: 30)).countdownAnnouncement == "Stops in 30 s")
        #expect(HUDState.recording(.init()).countdownAnnouncement == nil)
        #expect(HUDState.finishing.announcement != nil)
        #expect(HUDState.pasted.announcement == HUDState.pasted.accessibilityLabel())
    }

    @Test func theCountdownIsInTheLabelAndTheCancelHintFollowsEscape() {
        #expect(HUDState.recording(.init(secondsLeft: 30)).accessibilityLabel().contains("30"))
        #expect(
            HUDState.recording(.init()).accessibilityLabel(elapsed: 12) == "Dictation, recording, 0:12. Esc cancels.")
    }

    @Test func aProviderNoticeIsOneLineNamesTheCompanyAndOffersNothing() {
        let notices: [HUDState.ProviderNotice.Kind] = [.tooSlow, .notSignedIn, .rateLimited, .network, .unavailable]
        var lines = Set<String>()
        for kind in notices {
            let state = HUDState.pastedAsSpoken(.init(kind, name: "Claude"))
            let line = state.pill()?.text ?? ""
            #expect(line.contains("Claude"))
            #expect(!line.contains("\n"))
            #expect(state.announcement == line)
            #expect(state.accessibilityLabel() == line)
            #expect(!state.offersCancel)
            #expect(state.hidesAfter != nil)
            lines.insert(line)
        }
        #expect(lines.count == notices.count)
    }

    @Test func onlyTheProvidersReasonsMakeANotice() {
        let name = "Claude"
        #expect(HUDState.ProviderNotice(reason: .tooSlow, name: name)?.kind == .tooSlow)
        #expect(HUDState.ProviderNotice(reason: .provider(.notSignedIn), name: name)?.kind == .notSignedIn)
        #expect(HUDState.ProviderNotice(reason: .provider(.rateLimited), name: name)?.kind == .rateLimited)
        #expect(HUDState.ProviderNotice(reason: .provider(.network), name: name)?.kind == .network)
        #expect(HUDState.ProviderNotice(reason: .provider(.unavailable), name: name)?.kind == .unavailable)
        #expect(HUDState.ProviderNotice(reason: .rejected(.tooShort), name: name) == nil)
        #expect(HUDState.ProviderNotice(reason: .unreachable, name: name) == nil)
    }

    @Test func theSameAnnouncementIsNotSpokenAgainWhileTheLevelMoves() {
        var gate = AnnouncementGate()
        #expect(gate.announce(.recording(.init(level: 0.1))) != nil)
        #expect(gate.announce(.recording(.init(level: 0.7))) == nil)
        #expect(gate.announce(.recording(.init(loadingModel: true))) == nil)
        #expect(gate.announce(.recording(.init(level: 0.3))) == nil)
        #expect(gate.announce(.finishing) != nil)
        #expect(gate.announce(.pasted) != nil)
        gate.reset()
        #expect(gate.announce(.recording(.init())) != nil)
    }

    @Test func theTimerFormatsMinutesAndSeconds() {
        #expect(HUDState.clock(0) == "0:00")
        #expect(HUDState.clock(Int(65.9)) == "1:05")
        #expect(HUDState.clock(-3) == "0:00")
    }
}
