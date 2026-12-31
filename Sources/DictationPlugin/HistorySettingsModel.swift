import Foundation
import Observation

/// What the History section of the Dictation pane shows and does: the switch, the retention choices and
/// "Clear History".
@MainActor @Observable
final class HistorySettingsModel {
    /// The switch "Keep a history". Switching off a history that has entries asks first
    /// (`asksAboutOldEntries`), and the switch stays on until the question is answered.
    var isEnabled: Bool {
        get { enabled }
        set {
            guard newValue != enabled else { return }
            if newValue || !history.hasClearableEntries {
                apply(newValue)
            } else {
                question = Task {
                    await refreshKeptCopies()
                    if enabled { asksAboutOldEntries = true }
                }
            }
        }
    }
    private var enabled: Bool
    /// The turn-off question is on screen.
    var asksAboutOldEntries = false
    /// "Delete Old Entries" failed: the history is off and the old entries are still there.
    private(set) var deletionFailed = false
    /// The read before the question opens, for tests to wait on.
    @ObservationIgnored private(set) var question: Task<Void, Never>?
    var retentionDays: Int {
        didSet {
            settings.setRetentionDays(retentionDays)
            history.applyRetention()
        }
    }
    var maximumEntries: Int {
        didSet {
            settings.setMaximumEntries(maximumEntries)
            history.applyRetention()
        }
    }
    private(set) var errorMessage: String?

    let history: DictationHistory
    @ObservationIgnored private let settings: DictationSettings

    init(settings: DictationSettings, history: DictationHistory) {
        self.settings = settings
        self.history = history
        enabled = settings.historyEnabled
        retentionDays = settings.retentionDays
        maximumEntries = settings.maximumEntries
    }

    private func apply(_ value: Bool) {
        enabled = value
        if value {
            deletionFailed = false
            settings.setHistoryOffExplained(false)
        }
        settings.setHistoryEnabled(value)
        history.historyEnabledChanged()
    }

    /// "Keep Old Entries": off, and the entries age out as the question said.
    func keepOldEntries() {
        asksAboutOldEntries = false
        settings.setHistoryOffExplained(true)
        apply(false)
    }

    /// "Delete Old Entries": off, then every entry goes for good, as with "Clear History".
    func deleteOldEntries() {
        keepOldEntries()
        retryDeletingOldEntries()
    }

    func retryDeletingOldEntries() {
        // Opens the kept entries again when they could not be opened before.
        history.open()
        do {
            try history.clear()
            deletionFailed = false
        } catch {
            deletionFailed = true
        }
    }

    /// "Cancel": the history stays on.
    func keepHistoryOn() {
        asksAboutOldEntries = false
    }

    /// Whether "Clear History…" is on: also with the history off, while entries from before are still there.
    var canClear: Bool { history.hasClearableEntries }

    /// Whether "At most" does anything: not for a history switched off through the question, which keeps to the age.
    var limitApplies: Bool { isEnabled || !settings.historyOffExplained }

    /// How many copies of dictations Notes keeps because the user edited or commented on them ("N copies in Notes
    /// are kept"). Read before the Clear sheet opens (`refreshKeptCopies()`); 0 without Notes.
    private(set) var keptCopyCount = 0
    /// Notes cannot be opened, so its copies cannot be counted. Read with the count.
    private(set) var keptCopiesUnreadable = false
    /// `PluginContext.keptNoteCopies` / `deleteKeptNoteCopies` / `keptNoteCopiesAreUnreadable` for this plugin; the
    /// defaults mean "no Notes".
    @ObservationIgnored var keptCopies: @MainActor () async -> Int = { 0 }
    @ObservationIgnored var deleteKeptCopies: @MainActor () async -> Bool = { true }
    @ObservationIgnored var copiesUnreadable: @MainActor () async -> Bool = { false }

    func refreshKeptCopies() async {
        keptCopiesUnreadable = await copiesUnreadable()
        keptCopyCount = keptCopiesUnreadable ? 0 : await keptCopies()
    }

    /// "Clear History": every entry is deleted. `alsoDeleteKeptCopies` is the sheet's "Also delete kept copies"
    /// checkbox (off by default): the copies are removed through Notes ONLY when the box is ticked AND the history
    /// was cleared; the history is cleared first. The returned task is the copies' removal.
    @discardableResult
    func clear(alsoDeleteKeptCopies: Bool = false) -> Task<Void, Never>? {
        do {
            try history.clear()
            errorMessage = nil
            // Every entry is gone, the old ones too.
            deletionFailed = false
        } catch {
            errorMessage = String(
                localized: "The history could not be cleared.", comment: "Dictation settings error when clearing fails")
            return nil
        }
        guard alsoDeleteKeptCopies else { return nil }
        return Task {
            if await !deleteKeptCopies() {
                errorMessage = String(
                    localized: "The history was cleared, but some copies in Notes could not be removed.",
                    comment: "Dictation settings error when Also delete kept copies fails after Clear History")
            }
            await refreshKeptCopies()
        }
    }

    /// The choices, with the current value added when it came from an older or hand-edited setting.
    func dayChoices() -> [Int] { Self.choices(DictationSettings.retentionDayChoices, including: retentionDays) }
    func entryChoices() -> [Int] { Self.choices(DictationSettings.maximumEntryChoices, including: maximumEntries) }

    static func choices(_ base: [Int], including value: Int) -> [Int] {
        base.contains(value) ? base : (base + [value]).sorted()
    }
}
