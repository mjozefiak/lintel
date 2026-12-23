import Foundation
import LintelKit

/// Deletes what Notes holds of notes their source removed for good (`NoteSourceRemovals`, voice notes spec "Removing
/// a note"): every overlay of the key, detached ones included, with its revisions and comments, and the folder entry.
/// The open writers of such a note are stopped without writing.
///
/// It runs at the start of every sweep, before anything can turn an edit of a missing recording into a kept copy.
/// Only a source's positive answer deletes: a source that is off, throws or does not answer in time decides
/// nothing, and it can only name keys it was asked about, all of them its own. Logs carry codes and counts only.
struct NoteRemovalSweep: Sendable {
    /// Keys per call, the contract's batch size.
    static let batch = 500

    let store: NotesStore
    let library: NoteLibrary
    let registry: NoteDocumentRegistry
    var clock: any Clock<Duration> = ContinuousClock()
    var budget: Duration = SourceFanOut.defaultBudget
    var now: @Sendable () -> Date = { Date() }
    var log: any NotesLogging = OSNotesLog()

    /// Asks every source that records removals about the keys Notes holds of it. Returns the keys it deleted.
    @discardableResult
    func run() async -> [NoteKey] {
        let held: [NoteKey]
        do {
            // Without such a source the store is not read at all.
            guard await library.hasRemovalSources() else { return [] }
            // An open writer with no row yet counts too: its first write would bring the removed note back.
            held = Array(try Set(store.heldSourceKeys()).union(await registry.openKeys))
                .filter { $0.pluginID != NotesStore.manualPluginID }
                .sorted { $0.rawValue < $1.rawValue }
        } catch {
            log.error(NotesLogEvent("removalSweep", code: (error as? NotesError)?.code ?? "removalSweepUnreadable"))
            return []
        }
        var deleted: [NoteKey] = []
        for (_, keys) in Dictionary(grouping: held, by: \.pluginID).sorted(by: { $0.key < $1.key }) {
            guard let first = keys.first, let source = await library.source(for: first),
                let removals = source as? any NoteSourceRemovals,
                let removed = await removed(keys, of: removals), !removed.isEmpty
            else { continue }
            if await delete(removed) { deleted += removed }
        }
        return deleted
    }

    /// Which of `keys` the source removed; `nil` when it did not answer (unknown).
    func removed(_ keys: [NoteKey], of source: any NoteSourceRemovals) async -> [NoteKey]? {
        await Self.removed(keys, of: source, clock: clock, budget: budget)
    }

    static func removed(
        _ keys: [NoteKey], of source: any NoteSourceRemovals, clock: any Clock<Duration>, budget: Duration
    ) async -> [NoteKey]? {
        var found: [NoteKey] = []
        for start in stride(from: 0, to: keys.count, by: batch) {
            // Only its own keys, whatever it answers.
            let part = keys[start..<min(start + batch, keys.count)].filter { $0.pluginID == source.pluginID }
            guard !part.isEmpty else { continue }
            let outcome = await SourceFanOut.call(budget: budget, clock: clock) {
                try await source.removedKeys(part)
            }
            guard case .value(let answer) = outcome else { return nil }
            found += part.filter(answer.contains)
        }
        return found
    }

    /// Deletes everything Notes holds of these removed notes. `false` when the store refused; the next pass tries
    /// again, because the source keeps saying they were removed.
    @discardableResult
    func delete(_ keys: [NoteKey]) async -> Bool {
        guard !keys.isEmpty else { return true }
        // The writers first: a write that is running ends before the rows go, and none starts after.
        await registry.discard(removed: Set(keys))
        do {
            let count = try store.deleteRemovedNotes(keys)
            await library.forget(Set(keys))
            if count > 0 {
                log.notice(NotesLogEvent("removalSweep", count: count))
                store.vacuumIfDue(now: now())
            }
            return true
        } catch {
            log.error(NotesLogEvent("removalSweep", code: (error as? NotesError)?.code ?? "removalSweepFailed"))
            return false
        }
    }
}
