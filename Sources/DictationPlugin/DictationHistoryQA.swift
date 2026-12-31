#if DEBUG
import Foundation
import GRDB
import LintelKit
import LintelPersistence

/// DEBUG builds only: a history that was switched off before the seven days existed, over invented entries, so QA sees
/// the line above the panel's results. `--qa-setting plugins.dictation.qaExpiry=<how many old entries>`, with
/// Dictation switched on and `--qa-panel search`. Not a contract; documented in `docs/qa.md`.
///
/// `qaExpiryKinds=true` adds one entry of every kind around the term (`Kind`), and each start then writes what the
/// history holds to `qa-expiry-entries.txt` beside it. `qaExpiryDaysBack=<days>` moves the stored dates back once, so
/// the seven days pass without touching the Mac's clock.
enum DictationHistoryQA {
    static let key = "qaExpiry"
    static let kindsKey = "qaExpiryKinds"
    static let daysBackKey = "qaExpiryDaysBack"
    static let listName = "qa-expiry-entries.txt"

    /// Ages in days for a term of `term` days. The text says what has to become of the entry on the announced day.
    struct Kind {
        let text: String
        let age: Double
        var trashedAge: Double?

        static func all(term: Int) -> [Kind] {
            let term = Double(term)
            return [
                Kind(text: "Invented, goes: past the term on the day.", age: term - 3),
                Kind(text: "Invented, goes: deleted 31 days ago.", age: 5, trashedAge: 31),
                Kind(text: "Invented, stays: half a day within the term on the day.", age: term - 7.5),
                Kind(text: "Invented, stays: fresh 1.", age: 1),
                Kind(text: "Invented, stays: fresh 2.", age: 2),
                Kind(text: "Invented, stays: deleted 10 days ago.", age: 12, trashedAge: 10),
            ]
        }
    }

    @MainActor static func seed(context: PluginContext, settings: DictationSettings) {
        let count = context.settings.integer(key, default: 0)
        // Only where there is no history yet: a real one is never touched.
        let file = context.storageDirectory.appending(path: DictationStore.fileName)
        guard count > 0, !FileManager.default.fileExists(atPath: file.path) else { return }
        settings.setHistoryEnabled(true)
        let history = DictationHistory(
            directory: context.storageDirectory, keychain: context.keychain, settings: settings,
            clock: context.clock, runsRetentionJob: false, logger: context.logger)
        history.open()
        for index in 0..<count {
            let age = Double(settings.retentionDays + 10) * 86_400 + Double(index)
            _ = try? history.store?.insert(
                DictationEntry(
                    createdAt: Date().addingTimeInterval(-age), durationMs: 4_000,
                    rawText: "Invented dictation \(index + 1).", formattedText: nil, formatMode: .raw,
                    formatStatus: .none, detectedLanguages: "en", speechModelID: "qa", formatterModel: nil,
                    targetBundleID: nil, pasteResult: .pasted))
        }
        if context.settings.bool(kindsKey, default: false) {
            for kind in Kind.all(term: settings.retentionDays) {
                let id = try? history.store?.insert(
                    DictationEntry(
                        createdAt: Date().addingTimeInterval(-kind.age * 86_400), durationMs: 4_000,
                        rawText: kind.text, formattedText: nil, formatMode: .raw, formatStatus: .none,
                        detectedLanguages: "en", speechModelID: "qa", formatterModel: nil, targetBundleID: nil,
                        pasteResult: .pasted))
                if let id, let age = kind.trashedAge {
                    _ = try? history.store?.trash(id: id, at: Date().addingTimeInterval(-age * 86_400))
                }
            }
        }
        history.close()
        settings.setHistoryEnabled(false)
        settings.forgetExpiryHold()
    }

    /// Before the history opens: `days` pass for what is stored. Every entry's dates and the last reading of the clock
    /// move back; all but the last day are counted here with the rule itself, a reading a day, and the last one is
    /// left for the app's own start. Only in a `--qa` run, only while the seven days run, and once per launch flag.
    @MainActor static func moveBack(context: PluginContext, settings: DictationSettings) {
        let days = context.settings.integer(daysBackKey, default: 0)
        guard days > 0 else { return }
        context.settings.removeValue(for: daysBackKey)
        guard context.settings.bool(DictationQAPlayback.settingName, default: false),
            case .counting(let served, let seen, let dismissed) = settings.expiryHold,
            let store = openStore(context: context)
        else { return }
        defer { try? store.close() }
        let back = Double(days) * 86_400
        do {
            try store.write { db in
                try db.execute(
                    sql: "UPDATE dictation_entry SET created_at = created_at - ?, deleted_at = deleted_at - ?",
                    arguments: [back, back])
            }
        } catch {
            return
        }
        var hold = DictationHistoryHold.counting(
            served: served, seen: seen.addingTimeInterval(-back), dismissed: dismissed)
        for day in 1..<max(days, 1) { hold = hold.counted(at: seen.addingTimeInterval(Double(day) * 86_400 - back)) }
        settings.setExpiryHold(hold)
    }

    /// Before the history opens: what the last run left, one line per entry (`live` or `deleted`, then the text), so
    /// the lists before and after can be compared. The invented texts only; anything else is a count.
    @MainActor static func writeList(context: PluginContext) {
        guard context.settings.bool(DictationQAPlayback.settingName, default: false),
            context.settings.bool(kindsKey, default: false), let store = openStore(context: context)
        else { return }
        defer { try? store.close() }
        guard let live = try? store.recent(limit: 100_000), let deleted = try? store.trashedEntries(limit: 100_000)
        else { return }
        func isOurs(_ entry: DictationEntry) -> Bool { entry.rawText.hasPrefix("Invented") }
        let lines =
            live.filter(isOurs).map { "live\t" + $0.rawText } + deleted.filter(isOurs).map { "deleted\t" + $0.rawText }
        let others = (live + deleted).count { !isOurs($0) }
        let text = (lines.sorted() + ["others\t\(others)"]).joined(separator: "\n") + "\n"
        try? Data(text.utf8).write(to: context.storageDirectory.appending(path: listName))
    }

    @MainActor private static func openStore(context: PluginContext) -> DictationStore? {
        let file = context.storageDirectory.appending(path: DictationStore.fileName)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let keys = MasterKeyStore(
            service: DictationHistory.service, legacyService: DictationHistory.legacyService,
            keychain: context.keychain)
        guard case .found(let found) = keys.lookup() else { return nil }
        return try? DictationStore.open(in: context.storageDirectory, keys: found)
    }
}
#endif
