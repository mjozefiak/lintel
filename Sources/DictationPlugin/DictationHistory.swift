import CryptoKit
import Foundation
import LintelCore
import LintelKit
import LintelPersistence
import Observation
import Synchronization
import os

final class StoreBox: Sendable {
    private let inner = Mutex<DictationStore?>(nil)
    var value: DictationStore? {
        get { inner.withLock { $0 } }
        set { inner.withLock { $0 = newValue } }
    }
}

/// Owns the dictation history for the plugin: opens `dictation.sqlite` with the key from the Keychain, records
/// finished dictations, applies retention and clears or erases everything.
///
/// Switched off, it records and shows nothing, but the entries already there still expire and can be cleared
/// (`keptStore`). Before anything goes, the user was told: by the question asked at the switch
/// (`historyOffExplained`), or by the seven days of `DictationHistoryHold`, which the panel says (`expiryNotice`).
/// A date the panel's line already gave stays, whatever is answered at the switch afterwards. Switched on before
/// the line was shown, a history switched off without the question waits again the next time it is off.
///
/// Only a definitely missing key (`errSecItemNotFound`) may reset the history (the old file is archived as
/// `dictation.sqlite.unreadable-<date>`); any other Keychain error turns the history off with a message and
/// deletes nothing. Dictation itself keeps working either way.
@MainActor @Observable
final class DictationHistory {
    enum Status: Equatable {
        case closed
        case ready
        /// The Keychain key could not be read; nothing was deleted.
        case unavailable(KeyStoreError)
        /// The database could not be opened.
        case failed
    }

    static let service = "com.lintelapp.dictation"
    /// The service name before the app was renamed; the key is copied from it once.
    static let legacyService = "app.pounce.dictation"  // LEGACY-POUNCE
    static let retentionInterval: Duration = .seconds(60 * 60)
    static let vacuumInterval: TimeInterval = 24 * 60 * 60
    /// How long after the job starts the first purge of Recently deleted runs. Not on the immediate pass: Notes'
    /// trash sweep runs at activation and has to mark the overlays of trashed entries first, so a Mac that was off
    /// for 40 days purges soon after the next launch but not before that sweep.
    static let firstTrashPurgeDelay: Duration = .seconds(10 * 60)
    /// Whether the background passes delete from a history that is off, has no `historyOffExplained` and has not
    /// waited the seven days. While `false`, nothing goes for good on its own in that state: not by age, not from
    /// Recently deleted, and no set-aside unreadable database. "Clear History" and Erase Data delete as usual.
    static let expiresUntoldEntriesWhileOff = false

    private(set) var status = Status.closed
    private(set) var entryCount = 0
    /// Set when this open reset an unreadable history; the archive is kept for 30 days.
    private(set) var resetArchive: URL?
    /// The line above the panel's results, `nil` when there is none. Kept, because the panel asks on every keystroke.
    private(set) var expiryNotice: DictationHistoryNotice?

    /// Readable from any thread: the list mode's source searches off the main actor.
    @ObservationIgnored let storeBox = StoreBox()
    var store: DictationStore? {
        get { storeBox.value }
        set { storeBox.value = newValue }
    }
    /// The open database while the history is off, only for what still happens to the kept entries: they age out, can
    /// be cleared, and the search index is rebuilt. Readers never see it (`storeBox` is empty).
    @ObservationIgnored private(set) var keptStore: DictationStore?
    private var anyStore: DictationStore? { store ?? keptStore }
    /// The identity of the open store for note keys (`dictation:<store id>/<row id>`): lowercase hex of the first 8
    /// bytes of the `note-identity` sub-key. Kept in memory only, never written to `dictation.sqlite`; it changes
    /// whenever the Keychain item is recreated (Erase Data, a missing key), so a recreated store never reuses a
    /// key. `nil` while the store is not open.
    @ObservationIgnored let identityBox = Mutex<String?>(nil)
    nonisolated var storeID: String? { identityBox.withLock { $0 } }
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let keychain: any KeychainClient
    @ObservationIgnored private let settings: DictationSettings
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let logger: Logger
    @ObservationIgnored private let changed: @Sendable () -> Void
    @ObservationIgnored private let runsRetentionJob: Bool
    @ObservationIgnored private let expiresUntoldEntries: Bool
    @ObservationIgnored private var retentionTask: Task<Void, Never>?
    @ObservationIgnored private var lastVacuum: Date?

    init(
        directory: URL, keychain: any KeychainClient, settings: DictationSettings, clock: any Clock<Duration>,
        now: @escaping () -> Date = { Date() }, runsRetentionJob: Bool = true,
        expiresUntoldEntriesWhileOff: Bool = DictationHistory.expiresUntoldEntriesWhileOff, logger: Logger,
        changed: @escaping @Sendable () -> Void = {}
    ) {
        self.runsRetentionJob = runsRetentionJob
        expiresUntoldEntries = expiresUntoldEntriesWhileOff
        self.directory = directory
        self.keychain = keychain
        self.settings = settings
        self.clock = clock
        self.now = now
        self.logger = logger
        self.changed = changed
    }

    private var keyStore: MasterKeyStore {
        MasterKeyStore(service: Self.service, legacyService: Self.legacyService, keychain: keychain)
    }

    private var opener: EncryptedDatabaseOpener {
        EncryptedDatabaseOpener(
            directory: directory, databaseFileName: DictationStore.fileName,
            keyStore: keyStore)
    }

    var isRecording: Bool { status == .ready && settings.historyEnabled }

    /// Opens the history and starts the retention job. With the history off, only for the kept entries (`openKept`).
    func open() {
        guard store == nil else { return }
        guard settings.historyEnabled else {
            status = .closed
            openKept()
            return
        }
        // A history that is on deletes as usual, and switching it off later brings no seven days.
        if settings.expiryHold == nil { settings.setExpiryHold(.over, settled: true) }
        try? keptStore?.close()
        keptStore = nil
        let opener = opener
        do {
            var identity: String?
            let outcome = try opener.open(now: now()) { keys in
                identity = Self.storeID(of: keys)
                return try openStore(keys)
            }
            switch outcome {
            case .opened(let opened, let archive):
                store = opened
                identityBox.withLock { $0 = identity }
                resetArchive = archive
                status = .ready
                decideHold()
                countHold()
                refreshCount()
                startRetention()
            case .unavailable(let error):
                status = .unavailable(error)
            }
        } catch {
            logger.error(
                "The dictation history could not be opened: \(String(describing: type(of: error)), privacy: .public)")
            status = .failed
        }
        opener.purgeOldArchives(now: now())
    }

    private func openStore(_ keys: MasterKeys) throws -> DictationStore {
        let logger = logger
        return try DictationStore.open(
            in: directory, keys: keys,
            searchCleanup: DeferredRebuild(report: { code in
                logger.error("The dictation search index could not be cleaned: \(code, privacy: .public)")
            }))
    }

    /// The history is off: opens a database that exists with a key that can be read, and nothing else. No database
    /// and no Keychain item is created, nothing is reset or archived, and the key from before the rename is not read
    /// (it would have to be copied), so such a history is left as it is.
    private func openKept() {
        guard keptStore == nil else { return }
        let database = directory.appending(path: DictationStore.fileName)
        guard FileManager.default.fileExists(atPath: database.path) else {
            if settings.expiryHold == nil { settings.setExpiryHold(.over, settled: true) }
            return
        }
        guard case .found(let keys) = MasterKeyStore(service: Self.service, keychain: keychain).lookup() else {
            logger.error("The key of the switched-off dictation history could not be read")
            return
        }
        do {
            keptStore = try openStore(keys)
        } catch {
            logger.error(
                "The dictation history could not be opened: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        decideHold()
        countHold()
        refreshNotice()
        refreshCount()
        startRetention()
    }

    func close() {
        retentionTask?.cancel()
        retentionTask = nil
        try? store?.close()
        store = nil
        try? keptStore?.close()
        keptStore = nil
        entryCount = 0
        identityBox.withLock { $0 = nil }
        status = .closed
        expiryNotice = nil
    }

    /// Lowercase hex of the first 8 bytes of the `note-identity` sub-key.
    static func storeID(of keys: MasterKeys) -> String {
        keys.derived(info: "note-identity").withUnsafeBytes { bytes in
            bytes.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Switching history off or on in Settings. Switched off, readers lose the store at once and it stays open for
    /// the kept entries only; a search index that waits for a rebuild gets it now (the returned task).
    @discardableResult
    func historyEnabledChanged() -> Task<Void, Never>? {
        if settings.historyEnabled {
            // Nothing was decided while it was off (the database could not be opened): switching on deletes nothing at once.
            if settings.expiryHold == nil { settings.setExpiryHold(.waiting) }
            expiryNotice = nil
            open()
            return nil
        }
        guard let open = store else {
            // It could not be read, so nothing could be asked: the line and the seven days come first.
            if !settings.historyOffExplained { settings.setExpiryHold(.waiting) }
            status = .closed
            openKept()
            return nil
        }
        keptStore = open
        store = nil
        identityBox.withLock { $0 = nil }
        status = .closed
        decideHold()
        countHold()
        refreshNotice()
        return Task.detached(priority: .utility) { _ = open.finishSearchCleanup() }
    }

    /// Stores a finished dictation. Never throws: a failure is logged without the text. The result says whether the
    /// entry was stored (`false` while the history is off or not open), for a dictation whose text has nowhere else
    /// to go.
    @discardableResult
    func record(_ entry: DictationEntry) -> Task<Bool, Never> {
        guard isRecording, let store else { return Task { false } }
        let logger = logger
        let changed = changed
        return Task.detached(priority: .utility) { [weak self] in
            do {
                try store.insert(entry)
                await self?.refreshCount()
                changed()
                return true
            } catch {
                logger.error("A dictation could not be saved: \(String(describing: type(of: error)), privacy: .public)")
                return false
            }
        }
    }

    func refreshCount() {
        guard let anyStore else { return }
        entryCount = (try? anyStore.count()) ?? 0
    }

    /// Whether "Clear History" has something to delete, with the history on or off.
    var hasClearableEntries: Bool { entryCount > 0 && anyStore != nil }

    /// "Clear History": every entry goes; the key and the database stay. A history that is not open cannot be
    /// cleared, and says so: the caller must not report success (or go on to remove the kept copies in Notes).
    func clear() throws {
        guard let store = anyStore else { throw DictationStoreError.closed }
        try store.deleteAll()
        try? store.vacuum()
        settings.setExpiryHold(.over, settled: true)
        refreshNotice()
        refreshCount()
        changed()
    }

    /// Tells the panel's list and the Notes source that the history changed. The note source calls it after a trash,
    /// a restore and the like, which change what the history shows without going through this class.
    nonisolated func announceChange() { changed() }

    func delete(_ ids: [Int64]) throws {
        try store?.delete(ids)
        refreshCount()
        changed()
    }

    /// "Erase Data": closes the history and removes the Keychain item. The host deletes the folder.
    func erase() throws {
        close()
        try keyStore.delete()
        settings.setExpiryHold(.over, settled: true)
    }

    // MARK: The seven days

    /// Decides what an open database means for `DictationHistoryHold`. A count that fails decides nothing, and nothing
    /// is deleted while nothing is decided. Any entry waits, not only one past the term today: one that expires
    /// tomorrow gets the line too. A history that is on was decided before it was opened.
    private func decideHold() {
        switch settings.expiryHold {
        case nil:
            guard let entries = try? anyStore?.count() else { return }
            settings.setExpiryHold(entries > 0 ? .waiting : .over, settled: entries == 0)
        case .waiting where settings.historyEnabled:
            // Switched on before the line was ever shown: the seven days run from here when anything would go in them.
            guard let due = dueCount(at: now().addingTimeInterval(DictationHistoryHold.length)) else { return }
            settings.setExpiryHold(due > 0 ? .counting(served: 0, seen: now(), dismissed: true) : .over)
        case .counting, .over:
            // Off without the question, and the line was never shown: it waits for the line again, whatever ran while
            // it was on. A history switched off through the question was told there, so its days are not restarted.
            if !settings.historyEnabled, !settings.historyOffExplained, !settings.isExpiryHoldSettled {
                settings.setExpiryHold(.waiting)
            }
        case .waiting:
            break
        }
    }

    private func countHold() {
        guard let hold = settings.expiryHold else { return }
        let counted = hold.counted(at: now())
        if counted != hold { settings.setExpiryHold(counted) }
    }

    /// The line, for the panel to draw now: the first time it is asked for starts the seven days.
    func showExpiryNotice() -> DictationHistoryNotice? {
        guard expiryNotice != nil else { return nil }
        guard settings.expiryHold == .waiting else { return expiryNotice }
        let shownAt = now()
        expiryNotice = notice(at: shownAt)
        if expiryNotice != nil {
            settings.setExpiryHold(.counting(served: 0, seen: shownAt, dismissed: false))
        }
        return expiryNotice
    }

    /// A button of the line was pressed: it is not shown again. The seven days go on.
    func dismissExpiryNotice() {
        if case .counting(let served, let seen, false) = settings.expiryHold {
            settings.setExpiryHold(.counting(served: served, seen: seen, dismissed: true))
        }
        refreshNotice()
    }

    /// The number and the date of what would really be deleted, from the settings in force.
    private func notice(at current: Date) -> DictationHistoryNotice? {
        guard !settings.historyEnabled, keptStore != nil, let hold = settings.expiryHold else { return nil }
        let date: Date
        switch hold {
        case .waiting:
            // The question said what happens: no line is owed.
            guard !settings.historyOffExplained else { return nil }
            date = current.addingTimeInterval(DictationHistoryHold.length)
        case .counting(_, _, dismissed: false):
            guard let end = hold.end else { return nil }
            date = end
        case .counting, .over:
            return nil
        }
        guard let count = noticeCount(at: date), count > 0 else { return nil }
        return DictationHistoryNotice(count: count, date: date)
    }

    private func refreshNotice() {
        let next = notice(at: now())
        guard next != expiryNotice else { return }
        expiryNotice = next
        changed()
    }

    /// The number the line says for a first deletion at `date`: what that pass takes from the history. Recently
    /// deleted is counted only when nothing else waits, and then first what that pass takes of it (past the term);
    /// what only a later purge takes is counted when there is nothing else at all. `nil` when that cannot be read.
    private func noticeCount(at date: Date) -> Int? {
        let policy = policy(at: date)
        guard let live = try? keptStore?.liveDueCount(cutoff: policy.cutoff, maximumCount: policy.maximum) else {
            return nil
        }
        if live > 0 { return live }
        guard let first = dueCount(at: date, purging: false) else { return nil }
        return first > 0 ? first : dueCount(at: date)
    }

    /// How many entries a pass at `date` deletes, with `purging` the purge of Recently deleted included; `nil` when
    /// that cannot be read.
    private func dueCount(at date: Date, purging: Bool = true) -> Int? {
        let policy = policy(at: date)
        return try? anyStore?.dueCount(
            cutoff: policy.cutoff, maximumCount: policy.maximum,
            purgeCutoff: purging ? date.addingTimeInterval(-TrashStamp.retention) : .distantPast)
    }

    // MARK: Retention

    /// Whether a background pass must delete nothing now: on or off, until the seven days of
    /// `DictationHistoryHold` are over. The question asked at the switch lifts that only while no date was given
    /// (`waiting`): a date the line gave stays. Read at every pass.
    private var holdsBackDeletion: Bool {
        if !settings.historyEnabled && expiresUntoldEntries { return false }
        return switch settings.expiryHold {
        case .over: false
        case .counting: true
        case .waiting, nil: settings.historyEnabled || !settings.historyOffExplained
        }
    }

    /// A history switched off through the question keeps to the age only, which is all the question announces: no
    /// limit on the number.
    func policy(at date: Date) -> (cutoff: Date, maximum: Int) {
        let cutoff = date.addingTimeInterval(-Double(settings.retentionDays) * 86_400)
        let limited = settings.historyEnabled || !settings.historyOffExplained
        return (cutoff, limited ? settings.maximumEntries : .max)
    }

    /// One pass now: expired and surplus entries go (an entry in Recently deleted does not count toward the
    /// maximum, and one older than the retention goes at once), and a `VACUUM` runs at most once a day. With
    /// `purgesTrash` the entries deleted more than 30 days ago go for good too; only the periodic job asks for it,
    /// after its first delay (a change of the setting never purges Recently deleted). While the pass is held back
    /// (`holdsBackDeletion`), nothing is deleted.
    @discardableResult
    func applyRetention(purgesTrash: Bool = false) -> Int {
        guard let store = anyStore else { return 0 }
        countHold()
        refreshNotice()
        guard !holdsBackDeletion else { return 0 }
        let (cutoff, maximum) = policy(at: now())
        var deleted = (try? store.applyRetention(cutoff: cutoff, maximumCount: maximum)) ?? 0
        let current = now()
        if purgesTrash {
            deleted += (try? store.purgeTrashed(olderThan: current.addingTimeInterval(-TrashStamp.retention))) ?? 0
        }
        if deleted > 0, lastVacuum.map({ current.timeIntervalSince($0) >= Self.vacuumInterval }) ?? true {
            lastVacuum = current
            try? store.vacuum()
        }
        if deleted > 0 {
            logger.info("Retention deleted \(deleted, privacy: .public) dictation entries")
            refreshCount()
            changed()
        }
        return deleted
    }

    private func startRetention() {
        guard runsRetentionJob else { return }
        retentionTask?.cancel()
        let clock = clock
        retentionTask = Task { [weak self] in
            var purgesTrash = false
            var delay = Self.firstTrashPurgeDelay
            while !Task.isCancelled {
                guard let self else { return }
                applyRetention(purgesTrash: purgesTrash)
                if settings.historyEnabled || !holdsBackDeletion { opener.purgeOldArchives(now: now()) }
                do {
                    try await clock.sleep(for: delay)
                } catch {
                    return
                }
                // The pass after the first sleep is the first that purges Recently deleted; later ones are hourly.
                purgesTrash = true
                delay = Self.retentionInterval
            }
        }
    }
}
