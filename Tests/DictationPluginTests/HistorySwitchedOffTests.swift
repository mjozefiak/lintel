import Foundation
import LintelKit
import LintelPersistence
import LintelTestSupport
import Testing
import os

@testable import DictationPlugin

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 86_400

private func entry(_ raw: String, daysAgo: Double) -> DictationEntry {
    DictationEntry(
        createdAt: now.addingTimeInterval(-daysAgo * day), durationMs: 1_000, rawText: raw, formattedText: nil,
        formatMode: .raw, formatStatus: .none, detectedLanguages: "", speechModelID: "parakeet-ultra",
        formatterModel: nil, targetBundleID: nil, pasteResult: .pasted)
}

/// One history folder with its settings and Keychain, opened as often as a test needs.
@MainActor private struct HistoryRig {
    let directory: TemporaryDirectory
    let keychain = MemoryKeychain()
    let settings: DictationSettings

    init(_ values: [String: SettingValue] = [:]) throws {
        directory = try TemporaryDirectory()
        settings = DictationSettings(PluginSettings(pluginID: "dictation", store: MemorySettingsStore(values)))
    }

    func history(
        expiresUntold: Bool = DictationHistory.expiresUntoldEntriesWhileOff,
        clock: any Clock<Duration> = ContinuousClock(), runsJob: Bool = false
    ) -> DictationHistory {
        DictationHistory(
            directory: directory.url, keychain: keychain, settings: settings, clock: clock,
            now: { now }, runsRetentionJob: runsJob, expiresUntoldEntriesWhileOff: expiresUntold,
            logger: Logger(subsystem: "com.lintelapp.tests", category: "dictation"))
    }

    /// Entries saved while the history was on, which is closed again.
    func seed(_ entries: [DictationEntry]) throws {
        let history = history()
        history.open()
        let store = try #require(history.store)
        for entry in entries { try store.insert(entry) }
        history.close()
    }

    func texts(_ history: DictationHistory) throws -> [String] {
        try #require(history.keptStore).recent(limit: 100).map(\.rawText).sorted()
    }

    var database: URL { directory.url.appending(path: DictationStore.fileName) }

    var files: Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.url.path)) ?? [])
    }
}

private let off: [String: SettingValue] = ["plugins.dictation.historyEnabled": .bool(false)]

/// The history switched off with entries: what ages out, what can be deleted, and nothing else happens.
@MainActor @Suite struct DictationHistorySwitchedOffTests {
    @Test func theKeptEntriesAgeOutByAgeOnlyAndNothingNewIsSaved() async throws {
        let rig = try HistoryRig(["plugins.dictation.maximumEntries": .integer(1)])
        try rig.seed([entry("forty days", daysAgo: 40), entry("two days", daysAgo: 2), entry("one day", daysAgo: 1)])
        rig.settings.setHistoryEnabled(false)
        rig.settings.setHistoryOffExplained(true)
        let history = rig.history()

        history.open()
        #expect(history.status == .closed)
        #expect(history.store == nil, "readers see nothing")
        #expect(history.storeID == nil)
        #expect(history.entryCount == 3)
        #expect(history.applyRetention() == 1)
        // The limit on the number does not apply: the question announces the age only.
        #expect(try rig.texts(history) == ["one day", "two days"])
        #expect(await history.record(entry("new", daysAgo: 0)).value == false)
        #expect(history.entryCount == 2)

        #expect(history.hasClearableEntries)
        try history.clear()
        #expect(!history.hasClearableEntries)
        history.close()
    }

    @Test(arguments: [true, false], [true, false])
    func theAgeOfEntriesSwitchedOffWithoutTheQuestionCountsOnlyWhenAllowed(
        expiresUntold: Bool, explained: Bool
    ) throws {
        let rig = try HistoryRig()
        try rig.seed([entry("old", daysAgo: 40), entry("recent", daysAgo: 1)])
        rig.settings.setHistoryEnabled(false)
        rig.settings.setHistoryOffExplained(explained)
        // Without the answer: a history the line of the seven days was not shown for yet.
        rig.settings.setExpiryHold(.waiting)
        let history = rig.history(expiresUntold: expiresUntold)

        history.open()
        history.applyRetention()

        #expect(try rig.texts(history) == (expiresUntold || explained ? ["recent"] : ["old", "recent"]))
        history.close()
    }

    @Test func withoutTheAnswerTheBackgroundPassesDeleteNothingByDefault() {
        #expect(!DictationHistory.expiresUntoldEntriesWhileOff)
    }

    /// The periodic job of a history that is off: an entry past its age, one long in Recently deleted and an old
    /// set-aside database go only when the switch or the answer to the question allows it. "Clear History" always
    /// works.
    @Test(arguments: [true, false], [true, false])
    func theBackgroundPassesDeleteNothingWhileTheSwitchHoldsThemBack(
        expiresUntold: Bool, explained: Bool
    ) async throws {
        let rig = try HistoryRig()
        let seeding = rig.history()
        seeding.open()
        let store = try #require(seeding.store)
        try store.insert(entry("old", daysAgo: 40))
        let binned = try store.insert(entry("binned", daysAgo: 40))
        try store.trash(id: binned, at: now.addingTimeInterval(-31 * day))
        seeding.close()
        let archive = DictationStore.fileName + EncryptedDatabaseOpener.archiveMarker + "20200101-000000"
        try Data("unreadable".utf8).write(to: rig.directory.url.appending(path: archive))
        rig.settings.setHistoryEnabled(false)
        rig.settings.setHistoryOffExplained(explained)
        rig.settings.setExpiryHold(.waiting)
        let clock = TestClock()
        let history = rig.history(expiresUntold: expiresUntold, clock: clock, runsJob: true)
        let deletes = expiresUntold || explained

        history.open()
        defer { history.close() }
        // The immediate pass, then the first one that also purges Recently deleted.
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: DictationHistory.firstTrashPurgeDelay)
        #expect(await clock.waitForSleepers(1))

        #expect(try #require(history.keptStore).count() == (deletes ? 0 : 2))
        #expect(rig.files.contains(archive) == !deletes)
        try history.clear()
        #expect(try #require(history.keptStore).count() == 0)
    }

    @Test func withNoDatabaseNothingIsCreated() throws {
        let rig = try HistoryRig(off)
        let history = rig.history()
        history.open()
        #expect(history.keptStore == nil)
        #expect(rig.keychain.itemNames.isEmpty)
        #expect(rig.files.isEmpty)
    }

    enum Unreadable: CaseIterable { case noKey, onlyTheKeyFromBeforeTheRename, lockedKeychain }

    @Test(arguments: Unreadable.allCases)
    func withoutAReadableKeyEverythingIsLeftAsItIs(_ how: Unreadable) throws {
        let rig = try HistoryRig()
        try rig.seed([entry("old", daysAgo: 40)])
        rig.settings.setHistoryEnabled(false)
        rig.keychain.state.withLock { state in
            switch how {
            case .noKey: state.items.removeAll()
            case .onlyTheKeyFromBeforeTheRename:
                let key = state.items.removeValue(forKey: "com.lintelapp.dictation/master-key")
                state.items["app.pounce.dictation/master-key"] = key  // LEGACY-POUNCE
            case .lockedKeychain: state.readError = .interactionNotAllowed
            }
        }
        let items = rig.keychain.itemNames
        let files = rig.files
        let bytes = try Data(contentsOf: rig.database)
        let history = rig.history()

        history.open()
        history.applyRetention(purgesTrash: true)

        #expect(history.status == .closed)
        #expect(history.keptStore == nil)
        #expect(!history.hasClearableEntries)
        #expect(rig.keychain.itemNames == items)
        #expect(rig.files == files)
        #expect(try Data(contentsOf: rig.database) == bytes)
    }

    @Test func switchingOffTakesTheStoreFromReadersAndFinishesTheSearchIndex() async throws {
        let rig = try HistoryRig()
        // The first open of a new database asks for a rebuild of its own, which runs on another task at any time
        // after the first read. The index is built here, so that the open below asks for none.
        let first = rig.history()
        first.open()
        #expect(try #require(first.store).finishSearchCleanup() == nil)
        first.close()
        let history = rig.history()
        history.open()
        let store = try #require(history.store)
        #expect(!store.searchCleanup.isWaiting)
        let id = try store.insert(entry("gone", daysAgo: 1))
        try store.insert(entry("kept", daysAgo: 1))
        try history.delete([id])
        // The rebuild the delete asked for is dropped: from here only switching off can clean the index.
        store.searchCleanup.cancel()
        #expect(try store.read { try !DictationStore.search.isClean($0) })

        rig.settings.setHistoryEnabled(false)
        await history.historyEnabledChanged()?.value

        #expect(history.store == nil)
        #expect(history.keptStore === store)
        #expect(try store.read { try DictationStore.search.isClean($0) })

        rig.settings.setHistoryEnabled(true)
        history.historyEnabledChanged()
        #expect(history.status == .ready)
        #expect(history.keptStore == nil)
        #expect(history.entryCount == 1)
        history.close()
    }

    @Test func aDatabaseAlreadyOffIsCleanedAfterTheNextLaunch() throws {
        let rig = try HistoryRig()
        let first = rig.history()
        first.open()
        let id = try #require(first.store).insert(entry("gone", daysAgo: 1))
        try first.delete([id])
        first.close()
        rig.settings.setHistoryEnabled(false)

        let history = rig.history()
        history.open()
        let store = try #require(history.keptStore)
        // Asked for by the open, and run right after its first read.
        let waiting = store.searchCleanup.isWaiting
        #expect(try store.read { try DictationStore.search.isClean($0) } || waiting)
        history.close()
    }

    // MARK: The question

    private func model(_ entries: [DictationEntry]) throws -> (HistorySettingsModel, HistoryRig) {
        let rig = try HistoryRig()
        try rig.seed(entries)
        let history = rig.history()
        history.open()
        return (HistorySettingsModel(settings: rig.settings, history: history), rig)
    }

    /// Flips the switch off and waits for the question.
    private func ask(_ model: HistorySettingsModel) async {
        model.isEnabled = false
        await model.question?.value
    }

    @Test func anEmptyHistoryIsSwitchedOffWithoutAQuestion() throws {
        let (model, rig) = try model([])
        model.isEnabled = false
        #expect(!model.asksAboutOldEntries)
        #expect(!model.isEnabled)
        #expect(!rig.settings.historyEnabled)
        model.history.close()
    }

    @Test func theSwitchStaysOnWhileAskedAndCancelLeavesItOn() async throws {
        let (model, rig) = try model([entry("one", daysAgo: 1)])
        await ask(model)
        #expect(model.asksAboutOldEntries)
        #expect(model.isEnabled)
        #expect(rig.settings.historyEnabled)
        model.keepHistoryOn()
        #expect(!model.asksAboutOldEntries)
        #expect(model.isEnabled)
        #expect(model.history.status == .ready)
        model.history.close()
    }

    @Test func keepingSwitchesOffAndTheEntriesStayToAgeOut() async throws {
        let (model, rig) = try model([entry("one", daysAgo: 1)])
        await ask(model)
        model.keepOldEntries()
        #expect(!model.isEnabled)
        #expect(!rig.settings.historyEnabled)
        #expect(rig.settings.historyOffExplained)
        #expect(try rig.texts(model.history) == ["one"])
        #expect(model.history.hasClearableEntries)

        model.isEnabled = true
        #expect(!rig.settings.historyOffExplained)
        model.history.close()
    }

    @Test func deletingRemovesEveryEntryAlsoRecentlyDeletedAndOneSavedDuringTheQuestion() async throws {
        let (model, rig) = try model([entry("one", daysAgo: 1), entry("two", daysAgo: 1)])
        let store = try #require(model.history.store)
        _ = try store.trash(id: try #require(store.recent(limit: 1).first?.id), at: now)
        await ask(model)
        #expect(await model.history.record(entry("during", daysAgo: 0)).value)

        model.deleteOldEntries()

        #expect(!rig.settings.historyEnabled)
        #expect(!model.deletionFailed)
        #expect(try #require(model.history.keptStore).count() == 0)
        #expect(!model.history.hasClearableEntries)
        #expect(try store.read { try DictationStore.search.isClean($0) })
        model.history.close()
    }

    /// Entries in Recently deleted are still entries: the question asks and counts them, and "Clear History…" is
    /// active and deletes them.
    @Test func aHistoryWithOnlyRecentlyDeletedEntriesIsAskedAboutAndCanBeCleared() async throws {
        let rig = try HistoryRig()
        let seeding = rig.history()
        seeding.open()
        let store = try #require(seeding.store)
        for text in ["one", "two"] {
            try store.trash(id: try store.insert(entry(text, daysAgo: 1)), at: now)
        }
        seeding.close()
        let history = rig.history()
        history.open()
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        #expect(history.hasClearableEntries)

        await ask(model)
        #expect(model.asksAboutOldEntries)
        #expect(history.entryCount == 2)
        model.keepOldEntries()
        #expect(history.hasClearableEntries)

        model.clear()
        #expect(model.errorMessage == nil)
        #expect(try #require(history.keptStore).count() == 0)
        #expect(!history.hasClearableEntries)
        history.close()
    }

    @Test func aDeletionThatFailsIsToldAndCanBeTriedAgain() async throws {
        let (model, rig) = try model([entry("one", daysAgo: 1)])
        await ask(model)
        model.history.close()
        rig.keychain.state.withLock { $0.readError = .interactionNotAllowed }

        model.deleteOldEntries()
        #expect(model.deletionFailed)
        #expect(!model.isEnabled)

        rig.keychain.state.withLock { $0.readError = nil }
        model.retryDeletingOldEntries()
        #expect(!model.deletionFailed)
        #expect(try #require(model.history.keptStore).count() == 0)
        model.history.close()
    }

    @Test func aClearThatWorksDropsTheLineAboutTheFailedDeletion() async throws {
        let (model, rig) = try model([entry("one", daysAgo: 1)])
        await ask(model)
        model.history.close()
        rig.keychain.state.withLock { $0.readError = .interactionNotAllowed }
        model.deleteOldEntries()
        #expect(model.deletionFailed)

        // A Clear that fails as well leaves it.
        model.clear()
        #expect(model.deletionFailed)

        rig.keychain.state.withLock { $0.readError = nil }
        model.history.open()
        model.clear()
        #expect(model.errorMessage == nil)
        #expect(!model.deletionFailed)
        model.history.close()
    }

    @Test func theQuestionCountsTheEntriesAndTheDays() {
        #expect(
            TurnOffHistorySheet.detail(entries: 12, days: 30)
                == "There are 12 entries. Entries you keep are removed 30 days after they were dictated. "
                + "Deleted entries can’t be restored.")
    }

    @Test func withNotesLockedTheQuestionSaysSoAndGivesNoNumber() async throws {
        let (model, _) = try model([entry("one", daysAgo: 1)])
        model.keptCopies = { 2 }
        model.copiesUnreadable = { true }
        await ask(model)
        #expect(model.asksAboutOldEntries)
        let locked = "Notes is locked. Copies in Notes will not be deleted."
        #expect(
            TurnOffHistorySheet.notesLine(
                keptCopies: model.keptCopyCount, copiesUnreadable: model.keptCopiesUnreadable) == locked)
        // Also with a number left from an earlier look.
        #expect(TurnOffHistorySheet.notesLine(keptCopies: 2, copiesUnreadable: true) == locked)
        model.history.close()
    }

    @Test func withNotesOpenTheQuestionGivesTheNumberOfCopies() {
        #expect(
            TurnOffHistorySheet.notesLine(keptCopies: 2, copiesUnreadable: false)
                == "2 copies in Notes are kept. They stay until you delete them there.")
        #expect(TurnOffHistorySheet.notesLine(keptCopies: 0, copiesUnreadable: false) == nil)
    }
}
