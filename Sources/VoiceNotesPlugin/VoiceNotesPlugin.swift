import AppKit
import Foundation
import LintelCore
import LintelKit
import LintelSpeech

/// Voice notes (spec `2026-12-23-voice-notes`): the recording, its words and its audio, offered to Notes as one
/// `NoteSource`. Registered only while the release flag is on. Words, titles and device names never reach a log.
@MainActor
public final class VoiceNotesPlugin: LintelPlugin {
    public nonisolated static let manifest = PluginManifest(
        id: "voicenotes",
        displayName: LocalizedStringResource("Voice Notes", comment: "Plugin name of voice notes"),
        symbolName: "waveform",
        order: 45,
        defaultEnabled: true,
        settingsGroup: .voice,
        summary: LocalizedStringResource(
            "Record a thought and keep the exact words.", comment: "Settings → Features: what Voice Notes does")
    )

    /// How often the audio folders are swept after the pass at activation.
    static let maintenanceInterval: Duration = .seconds(3600)
    /// The longest a quit or a switch-off waits for the microphone and the disk.
    static let stopLimit: Duration = .seconds(10)

    let context: PluginContext
    /// Building it touches no file and no Keychain.
    let library: VoiceNotesLibrary
    /// Its `statuses` and `status` are what the pill and the Record button show (step 4).
    let recorder: VoiceRecorder
    let transcriber: VoiceTranscriber
    let pill: VoicePillController
    private let activity = VoiceActivity()
    private let gate = VoiceGate()
    /// One source for the plugin's life: a new one at every read would start every listing of Notes over.
    private let source: VoiceNoteSource
    private let port: VoiceRecordingPort
    private var maintenance: Task<Void, Never>?
    /// Counts activations: a slow `deactivate()` must not close what a later `activate()` opened.
    private var activations = 0
    /// Called after every maintenance pass (a test seam).
    var maintenancePassFinished: (@MainActor @Sendable () -> Void)?

    public convenience init(context: PluginContext) {
        var runtime = VoiceNotesRuntime.live(modelsDirectory: context.modelsDirectory)
        #if DEBUG
        runtime = runtime.forQAAudio(context.settings)
        #endif
        self.init(context: context, runtime: runtime)
    }

    init(
        context: PluginContext, runtime: VoiceNotesRuntime, limits: VoiceRecorder.Limits = VoiceRecorder.Limits(),
        transcriberLimits: VoiceTranscriber.Limits = VoiceTranscriber.Limits()
    ) {
        self.context = context
        let library = VoiceNotesLibrary(
            directory: context.storageDirectory, keychain: context.keychain, logger: context.logger)
        self.library = library
        let gate = self.gate
        let clock = context.clock
        let languages = context.speechLanguages
        let transcriber = VoiceTranscriber(
            library: library,
            parts: VoiceTranscriber.Parts(
                lease: runtime.lease, claim: runtime.claim, speech: runtime.speech,
                makeDetector: runtime.makeDetector, languages: languages, identifier: runtime.identifier,
                clock: clock, limits: transcriberLimits, gate: gate),
            activity: activity, logger: context.logger)
        self.transcriber = transcriber
        let settings = context.settings
        recorder = VoiceRecorder(
            library: library,
            parts: VoiceRecorder.Parts(
                claim: runtime.claim, authorizer: runtime.authorizer,
                hasSpeechModel: {
                    await runtime.speech(VoiceTranscriber.languagesInPlay(languages.current())) != nil
                },
                makeInput: {
                    runtime.makeInput(
                        settings.string("inputDevice").flatMap { $0.isEmpty ? nil : $0 },
                        settings.string("inputDeviceName").flatMap { $0.isEmpty ? nil : $0 })
                },
                freeSpace: runtime.freeSpace, makeWriter: runtime.makeWriter,
                beginRecording: runtime.beginRecording, stored: runtime.recordingStored, gate: gate),
            limits: limits, activity: activity, clock: clock, logger: context.logger,
            onSaved: { transcriber.handOver($0) })
        let openNote = context.openNote
        let openModels = context.openModels
        let workspace = context.workspace
        let claimEscape = context.claimEscapeKey
        pill = VoicePillController(
            VoicePillController.Parts(
                recorder: recorder, transcriber: transcriber, presenter: runtime.makePill(), claim: runtime.claim,
                claimEscape: { claimEscape($0) },
                microphoneUndecided: { runtime.authorizer.status() == .notDetermined },
                openNote: { note in
                    _ = openNote(NoteKey(pluginID: VoiceNoteSource.id, id: VoiceNotesStore.name(note)))
                },
                openModels: { openModels(Self.missingModel(for: languages.current())) },
                openMicrophoneSettings: {
                    guard let url = Self.microphoneSettings else { return }
                    Task { try? await workspace.open(url) }
                },
                assisted: {
                    NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
                },
                doubleClickInterval: runtime.doubleClickInterval,
                clock: runtime.pillClock ?? clock))
        source = VoiceNoteSource(library: library, recognize: { try await transcriber.recognizeAgain($0) })
        port = VoiceRecordingPort(recorder: recorder, claim: runtime.claim)
    }

    static let microphoneSettings = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")

    /// The speech model the pill's "Download" leads to: the one these languages need.
    static func missingModel(for selection: SpeechLanguageSelection) -> String {
        let decision = SpeechEngineRouter.decide(
            selected: .parakeet, languages: VoiceTranscriber.languagesInPlay(selection), whisperInstalled: false)
        return decision.missingWhisperLanguage == nil
            ? ModelCatalog.parakeetUltra.id : ModelCatalog.whisperLargeV3Turbo.id
    }

    /// Activation touches no file and no Keychain: the maintenance task only looks whether there is a database,
    /// and does nothing without one.
    public func activate() async throws {
        activations += 1
        await library.activate()
        await recorder.reopen()
        await transcriber.reopen()
        pill.activate()
        startMaintenance()
    }

    /// Also the way the app quits: a running recording is closed and saved, so nothing of it is lost. A disk or a
    /// microphone that does not answer holds this up for `stopLimit` at most; what was left goes on, and the next
    /// start recovers a recording it could not finish.
    public func deactivate() async {
        port.finish()
        let activation = activations
        let running = maintenance
        maintenance = nil
        running?.cancel()
        pill.deactivate()
        let closing = Task {
            await self.stopRecording()
            await running?.value
            guard activation == self.activations else { return }
            await self.library.close()
            self.library.changes.finishAll()
        }
        _ = await withDeadline(Self.stopLimit, clock: context.clock) { await closing.value }
    }

    /// The app is quitting: from here on no recording starts and no speech model gets anything.
    public func prepareForQuit() { gate.quit() }

    /// For a quit only, before anything that could keep it waiting: it closes the microphone and saves what was
    /// recorded, and from then on nothing is recorded or transcribed until the next `activate()`, which a quit never
    /// reaches. Bounded by the same limit.
    public func stopCapture() async {
        pill.deactivate()
        let stopping = Task { await self.stopRecording() }
        _ = await withDeadline(Self.stopLimit, clock: context.clock) { await stopping.value }
    }

    /// The recording first: the microphone is closed and the audio is on disk before anything else is waited for.
    /// The gate is shut before that, so what was just saved goes to no model; its words come after the next start.
    private func stopRecording() async {
        let activation = activations
        gate.hold()
        await recorder.shutDown()
        guard activation == activations else { return }
        await transcriber.stop()
    }

    public var busyReason: BusyReason? { activity.busyReason }

    /// The shortcut and the menu start a recording and end it. The menu is rebuilt each time it opens, so its
    /// entry says which of the two it does now.
    public var commands: [PluginCommand] {
        let pill = pill
        let title =
            activity.busyReason == .recording
            ? LocalizedStringResource(
                "End Voice Note", comment: "Command and pill button: end the voice note and save it")
            : LocalizedStringResource("Record Voice Note", comment: "Command: start or end a voice note")
        return [
            PluginCommand(
                id: "voicenotes.record", title: title, symbolName: "waveform",
                defaultShortcut: KeyShortcut(key: "n", modifiers: [.control, .option]),
                run: { await pill.toggle() })
        ]
    }

    public var noteSources: [any NoteSource] { [source] }
    public var voiceRecorder: (any VoiceRecording)? { port }

    public func eraseData() async throws {
        try await library.eraseKey()
    }

    /// At activation and every hour: the audio of removed notes is deleted, folders the database does not know are
    /// set aside (deleted at least thirty days later) and those it knows again come back; then recordings left open
    /// (a crash, or an end that could not be written) are closed, a running one never; and notes without words are
    /// queued. A step that fails does not hold up the next one, and is tried again at the next pass.
    private func startMaintenance() {
        maintenance?.cancel()
        let library = library
        let transcriber = transcriber
        let clock = context.clock
        let logger = context.logger
        maintenance = Task { [weak self] in
            while !Task.isCancelled {
                if library.databaseExists {
                    // The sweep first: a folder that was set aside is back before recovery reads its length.
                    do {
                        try await library.sweepFiles()
                    } catch {
                        logger.error(
                            "Voice note audio was not swept: \(String(describing: type(of: error)), privacy: .public)")
                    }
                    do {
                        try await library.recover()
                    } catch {
                        logger.error(
                            "Voice notes were not recovered: \(String(describing: type(of: error)), privacy: .public)")
                    }
                    await library.purgeOldArchives()
                    await transcriber.enqueueWaiting()
                }
                self?.maintenancePassFinished?()
                do { try await clock.sleep(for: Self.maintenanceInterval) } catch { return }
            }
        }
    }
}
