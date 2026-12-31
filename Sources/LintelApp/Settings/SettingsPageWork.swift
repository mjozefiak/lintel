import LintelKit

/// The work of the shown page of Settings (`SettingsSection.onShow`): one run for each plugin on the page and each
/// time the page is opened, whatever the number of its sections there, and never two runs of one plugin at once.
/// Leaving the page cancels what it started. No page uses it until the pages replace the panes.
@MainActor
final class SettingsPageWork {
    /// What one plugin starts when a page with its sections is shown.
    struct PluginWork {
        let plugin: String
        let onShow: @MainActor @Sendable () async -> Void
    }

    /// A page to show (`SettingsPages.shownPage`): at most one work for each plugin.
    struct Page {
        let id: SettingsPageID
        let work: [PluginWork]
    }

    private var page: SettingsPageID?
    /// The plugins whose work was started for the open page.
    private var started: Set<String> = []
    /// The last run of a plugin, kept after it ended: the next one waits for a cancelled one to unwind.
    private var last: [String: Task<Void, Never>] = [:]
    /// The plugins whose last run is still going, by its number.
    private var running: [String: Int] = [:]
    private var runs = 0

    /// Call when a page is shown, and again when a plugin of it becomes active or inactive.
    ///
    /// A plugin whose work still runs from the page just left keeps that run: it is the same work.
    func show(_ page: Page, isActive: (String) -> Bool) {
        let isNewPage = page.id != self.page
        self.page = page.id
        let work = page.work.filter { isActive($0.plugin) }
        let wanted = Set(work.map(\.plugin))
        for plugin in started.subtracting(wanted) {
            cancel(plugin)
        }
        for item in work {
            if started.contains(item.plugin), !isNewPage || running[item.plugin] != nil { continue }
            start(item.plugin, item.onShow)
        }
    }

    /// The page is left or the window closed.
    func close() {
        for plugin in started {
            cancel(plugin)
        }
        page = nil
    }

    /// Returns when every run started so far has ended; a cancelled one ends when its work returns.
    func settled() async {
        for task in last.values {
            await task.value
        }
    }

    private func start(_ plugin: String, _ onShow: @escaping @MainActor @Sendable () async -> Void) {
        started.insert(plugin)
        runs += 1
        let run = runs
        running[plugin] = run
        let previous = last[plugin]
        last[plugin] = Task { [weak self] in
            await previous?.value
            if !Task.isCancelled {
                await onShow()
            }
            if self?.running[plugin] == run { self?.running[plugin] = nil }
        }
    }

    private func cancel(_ plugin: String) {
        started.remove(plugin)
        running[plugin] = nil
        last[plugin]?.cancel()
    }
}
