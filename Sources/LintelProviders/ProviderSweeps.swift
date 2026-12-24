import Foundation
import Synchronization

/// The sweeps running in this process, by the folder they read. A run makes its directory only after the sweep of
/// its folder ended, so a sweep never removes it.
final class ProviderSweeps: Sendable {
    static let shared = ProviderSweeps()

    /// The folders being swept, each with who waits for it.
    private let running = Mutex<[String: [UUID: CheckedContinuation<Void, Never>]]>([:])

    /// Runs `sweep` in the background, unless one of this folder is already running.
    func start(_ folder: String, _ sweep: @escaping @Sendable () async -> Void) {
        let isNew = running.withLock { running in
            guard running[folder] == nil else { return false }
            running[folder] = [:]
            return true
        }
        guard isNew else { return }
        Task.detached(priority: .userInitiated) {
            await sweep()
            let waiting = self.running.withLock { $0.removeValue(forKey: folder) ?? [:] }
            for continuation in waiting.values { continuation.resume() }
        }
    }

    /// Returns when no sweep of `folder` runs. A cancelled caller stops waiting at once, so nothing that ends a run,
    /// quitting included, waits for a sweep.
    func wait(_ folder: String) async throws {
        guard running.withLock({ $0[folder] != nil }) else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isDone = running.withLock { running in
                    guard running[folder] != nil, !Task.isCancelled else { return true }
                    running[folder]?[id] = continuation
                    return false
                }
                if isDone { continuation.resume() }
            }
        } onCancel: {
            running.withLock { $0[folder]?.removeValue(forKey: id) }?.resume()
        }
        try Task.checkCancellation()
    }
}
