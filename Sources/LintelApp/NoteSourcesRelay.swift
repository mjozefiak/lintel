import Foundation
import LintelKit
import Synchronization

/// What `PluginContext.noteSources`, `actionSources`, `activitySources`, `noteSourcesChanged`, `openNote`, `openRoute`
/// and `liveRecorder` reach before the coordinator exists (plugin contexts are built while the host is). The coordinator
/// sets the handlers once the host is built and calls `signalChanged()` whenever a plugin's state changes (switched on or off, started, failed
/// or started again), so what `noteSources`, `noteSourcesState` and `liveRecorder` answer may have changed.
///
/// `sources` hands out only the active plugins' sources and drops (and logs once) a source whose `pluginID`
/// differs from its plugin's id, and any later source of the same id (`NoteSourceSet` in `NotesPlugin` also
/// guards this; the shell does it first, as the contract says).
final class NoteSourcesRelay: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

    /// The active plugins' sources. Set by the coordinator.
    @MainActor var sources: () -> [any NoteSource] = { [] }
    /// `PluginContext.noteSourcesState`. Set by the coordinator; `starting` until then, because a plugin's `init` may
    /// ask before any plugin runs.
    @MainActor var sourcesState: () -> NoteSourcesState = { .starting }
    /// The active plugins' action sources, picked by the same rule. Set by the coordinator.
    @MainActor var actionSources: () -> [any ActionSource] = { [] }
    /// The active plugins' activity sources (the dictation numbers), picked by the same rule. Set by the coordinator.
    @MainActor var activitySources: () -> [any ActivitySource] = { [] }
    /// The active plugins whose history is off. Set by the coordinator.
    @MainActor var historyOffOwners: () -> Set<PluginID> = { [] }
    /// An `openNote` or `openRoute` request: `true` when a section handled it. Set by the coordinator.
    @MainActor var openNote: (WorkspaceRoute) -> Bool = { _ in false }
    /// The commands for the Notes palette (`PluginContext.availableCommands`). Set by the coordinator.
    @MainActor var commands: () -> [CommandInfo] = { [] }
    /// What Notes keeps of a plugin's recordings (edited or commented copies) and its removal. Set by the coordinator.
    @MainActor var keptCopies: (PluginID) async -> Int = { _ in 0 }
    /// The first active plugin's live recorder (the Notes section's Record button). Set by the coordinator.
    @MainActor var liveRecorder: () -> (any LiveRecorder)? = { nil }
    /// The first active plugin's voice recording (the Notes section's Record button). Set by the coordinator.
    @MainActor var voiceRecorder: () -> (any VoiceRecording)? = { nil }
    @MainActor var deleteKeptCopies: (PluginID, Bool) async -> Bool = { _, _ in true }
    /// Whether Notes cannot look into its library now. Set by the coordinator.
    @MainActor var keptCopiesAreUnreadable: (PluginID) async -> Bool = { _ in false }

    /// `PluginContext.showLiveRecording`. Set by the coordinator.
    @MainActor var showLiveRecording: () -> Bool = { false }

    /// `PluginContext.setMenuBarAttention`. Set by the coordinator.
    @MainActor var menuBarAttention: (MenuBarAttention) -> Void = { _ in }

    /// One stream per call, finished when its consumer stops.
    nonisolated func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuations.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.continuations.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    nonisolated func signalChanged() {
        let all = continuations.withLock { Array($0.values) }
        for continuation in all { continuation.yield() }
    }
}
