import Foundation
import LintelKit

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
    private var maintenance: Task<Void, Never>?
    /// Called after every maintenance pass (a test seam).
    var maintenancePassFinished: (@MainActor @Sendable () -> Void)?

    public init(context: PluginContext) {
        self.context = context
        library = VoiceNotesLibrary(
            directory: context.storageDirectory, keychain: context.keychain, logger: context.logger)
    }

    /// Activation touches no file and no Keychain: the maintenance task only looks whether there is a database,
    /// and does nothing without one.
    public func activate() async throws {
        await library.activate()
        startMaintenance()
    }

    public func deactivate() async {
        if let task = maintenance {
            maintenance = nil
            task.cancel()
            await task.value
        }
        await library.close()
        library.changes.finishAll()
    }

    public var noteSources: [any NoteSource] { [VoiceNoteSource(library: library)] }

    public func eraseData() async throws {
        try await library.eraseKey()
    }

    /// At activation and every hour: recordings a crash left open are closed (once), the audio of removed notes
    /// and orphaned folders is deleted. A library that cannot be opened now is tried again at the next pass.
    private func startMaintenance() {
        maintenance?.cancel()
        let library = library
        let clock = context.clock
        let logger = context.logger
        maintenance = Task { [weak self] in
            var recovered = false
            while !Task.isCancelled {
                if library.databaseExists {
                    do {
                        if !recovered {
                            try await library.recover()
                            recovered = true
                        }
                        try await library.sweepFiles()
                        await library.purgeOldArchives()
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
