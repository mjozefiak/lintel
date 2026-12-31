import Foundation
import LintelKit
import os

/// The counting of the dictation numbers while the Start screen is released (spec `2026-12-23-start-screen`,
/// "Numbers"): which dictations are counted, one write after another, and the end of the file. Without the release flag
/// the plugin has none, so nothing is read, counted or written.
@MainActor
final class DictationNumbers {
    /// The name of Start in `PluginContext.releasedFeatures`.
    static let releaseFeature = "start"

    private let directory: URL
    private let settings: DictationSettings
    private let history: DictationHistory
    private let logger: Logger
    private let hub = NoteChangeHub()
    /// There from `open()` to `close()`. The file itself is made only while counting is on.
    private var store: DictationActivityStore?
    /// The newest write; each one waits for the one before it.
    private var writes: Task<Void, Never>?

    init(directory: URL, settings: DictationSettings, history: DictationHistory, logger: Logger) {
        self.directory = directory
        self.settings = settings
        self.history = history
        self.logger = logger
    }

    /// Called by `activate()` right after the history is opened, with no `await` between them: the limit of the fill is
    /// taken before any dictation can end.
    func open() {
        let cutoff = Date()
        let fill =
            DictationSettings.fillsNumbersFromHistory
            ? ActivityFill(cutoff: cutoff, history: history, countsWords: settings.countsNow)
            : ActivityFill(cutoff: cutoff, history: nil)
        let hub = hub
        let store = DictationActivityStore(directory: directory, fill: fill, changed: { hub.notify() })
        self.store = store
        if settings.countsNow { write { try await store.prepare() } }
    }

    /// One finished dictation, counted when counting is on at this moment.
    func count(_ entry: DictationEntry) {
        guard settings.countsNow, let store else { return }
        write { try await store.count(entry) }
    }

    /// `nil` while counting is off: Start then has no row, and the stored days stay.
    var source: (any ActivitySource)? {
        guard settings.countsNow, let store else { return nil }
        return DictationActivitySource(store: store, hub: hub)
    }

    /// The switch changed: a Start that listens reads again.
    func switched() {
        hub.notify()
    }

    /// "Clear Numbers…", after the writes already on their way, also while counting is off. Throws without an open
    /// store: the file may hold days, and saying nothing would read as "deleted".
    func clear() async throws {
        guard let store else { throw DictationActivityError.closed }
        await writes?.value
        try await store.clear()
    }

    /// Waits for the writes, then closes the file for good and ends the streams. A later `open()` starts over.
    func close() async {
        let closing = store
        store = nil
        await writes?.value
        await closing?.close()
        hub.finishAll()
    }

    /// Returns when every write asked for so far is over.
    func written() async {
        await writes?.value
    }

    /// A write that fails is logged without content and stops neither the dictation nor the history.
    private func write(_ work: @escaping @Sendable () async throws -> Void) {
        let previous = writes
        let logger = logger
        writes = Task {
            await previous?.value
            do {
                try await work()
            } catch {
                logger.error(
                    "The dictation numbers could not be written: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }
}
