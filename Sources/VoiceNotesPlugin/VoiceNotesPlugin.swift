import Foundation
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

    let context: PluginContext
    /// Building it touches no file and no Keychain.
    let library: VoiceNotesLibrary
    /// Its `statuses` and `status` are what the pill and the Record button show (step 4).
    let recorder: VoiceRecorder
    let transcriber: VoiceTranscriber
    private let activity = VoiceActivity()
    private var maintenance: Task<Void, Never>?
    /// Called after every maintenance pass (a test seam).
    var maintenancePassFinished: (@MainActor @Sendable () -> Void)?

    public convenience init(context: PluginContext) {
        self.init(context: context, runtime: .live(modelsDirectory: context.modelsDirectory))
    }

    init(context: PluginContext, runtime: VoiceNotesRuntime, limits: VoiceRecorder.Limits = VoiceRecorder.Limits()) {
        self.context = context
        let library = VoiceNotesLibrary(
            directory: context.storageDirectory, keychain: context.keychain, logger: context.logger)
        self.library = library
        let clock = context.clock
        let languages = context.speechLanguages
        let transcriber = VoiceTranscriber(
            library: library,
            parts: VoiceTranscriber.Parts(
                lease: runtime.lease, claim: runtime.claim, speech: runtime.speech,
                makeDetector: runtime.makeDetector, languages: languages, identifier: runtime.identifier,
                sleep: { try await clock.sleep(for: $0) }),
            activity: activity, logger: context.logger)
        self.transcriber = transcriber
        recorder = VoiceRecorder(
            library: library,
            parts: VoiceRecorder.Parts(
                claim: runtime.claim, authorizer: runtime.authorizer,
                hasSpeechModel: {
                    await runtime.speech(VoiceTranscriber.languagesInPlay(languages.current())) != nil
                },
                makeInput: runtime.makeInput, freeSpace: runtime.freeSpace, makeWriter: runtime.makeWriter),
            limits: limits, activity: activity, uptime: Self.uptime(of: clock), logger: context.logger,
            onSaved: { saved in
                await transcriber.enqueue(saved.note, discardIfNothingHeard: saved.discardIfNothingHeard)
            })
    }

    /// Time since now on the host's clock.
    private nonisolated static func uptime(of clock: any Clock<Duration>) -> @Sendable () -> Duration {
        func since<C: Clock>(_ clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
            let start = clock.now
            return { start.duration(to: clock.now) }
        }
        return since(clock)
    }

    /// Activation touches no file and no Keychain: the maintenance task only looks whether there is a database,
    /// and does nothing without one.
    public func activate() async throws {
        await library.activate()
        await recorder.reopen()
        await transcriber.reopen()
        startMaintenance()
    }

    /// Also the way the app quits: a running recording is closed and saved, so nothing of it is lost. Its words are
    /// recognised after the next start: the transcriber is stopped first, so it takes nothing on the way out.
    public func deactivate() async {
        await transcriber.stop()
        await recorder.shutDown()
        if let task = maintenance {
            maintenance = nil
            task.cancel()
            await task.value
        }
        await library.close()
        library.changes.finishAll()
    }

    public var busyReason: BusyReason? { activity.busyReason }

    /// The shortcut starts a recording and ends it. The menu entry comes with the pill (step 4).
    public var commands: [PluginCommand] {
        let recorder = recorder
        return [
            PluginCommand(
                id: "voicenotes.record",
                title: LocalizedStringResource("Record Voice Note", comment: "Command: start or end a voice note"),
                symbolName: "waveform", defaultShortcut: KeyShortcut(key: "n", modifiers: [.control, .option]),
                showsInMenu: false, run: { await recorder.toggle() })
        ]
    }

    public var noteSources: [any NoteSource] { [VoiceNoteSource(library: library)] }

    public func eraseData() async throws {
        try await library.eraseKey()
    }

    /// At activation and every hour: recordings a crash (or a failed write) left open are closed, the audio of
    /// removed notes and orphaned folders is deleted and notes without words are queued. A library that cannot be
    /// opened now is tried again at the next pass.
    private func startMaintenance() {
        maintenance?.cancel()
        let library = library
        let transcriber = transcriber
        let clock = context.clock
        let logger = context.logger
        maintenance = Task { [weak self] in
            while !Task.isCancelled {
                if library.databaseExists {
                    do {
                        try await library.recover()
                        try await library.sweepFiles()
                        await library.purgeOldArchives()
                        await transcriber.enqueueWaiting()
                    } catch {
                        logger.error(
                            "Voice note maintenance failed: \(String(describing: type(of: error)), privacy: .public)")
                    }
                }
                self?.maintenancePassFinished?()
                do { try await clock.sleep(for: Self.maintenanceInterval) } catch { return }
            }
        }
    }
}
