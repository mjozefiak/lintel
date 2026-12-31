import Foundation
import GRDB
import LintelKit
import LintelPersistence
import LintelTestSupport
import Synchronization
import Testing
import os

@testable import DictationPlugin

// What a switched-off history still does with the entries it has. Made-up words and a test keychain only.

private let day: TimeInterval = 86_400
private let base = Date(timeIntervalSince1970: 1_800_000_000)
private let secret = "Zqkwarantannax"
private let keyItem = "com.lintelapp.dictation/master-key"

/// `MemoryKeychain` that also counts what was asked of it.
private final class CountingKeychain: KeychainClient {
    let memory = MemoryKeychain()
    private let calls = Mutex((reads: 0, writes: 0))

    var reads: Int { calls.withLock { $0.reads } }
    var writes: Int { calls.withLock { $0.writes } }

    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
        calls.withLock { $0.reads += 1 }
        return try memory.readGenericPassword(service: service, account: account)
    }

    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
        calls.withLock { $0.writes += 1 }
        try memory.addGenericPassword(data, service: service, account: account)
    }

    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {
        calls.withLock { $0.writes += 1 }
        try memory.deleteGenericPassword(service: service, account: account)
    }
}

private func entry(_ text: String, age: TimeInterval) -> DictationEntry {
    DictationEntry(
        createdAt: base.addingTimeInterval(-age), durationMs: 4_000, rawText: text, formattedText: nil,
        formatMode: .raw, formatStatus: .none, detectedLanguages: "pl", speechModelID: "m", formatterModel: nil,
        targetBundleID: nil, pasteResult: .pasted)
}

/// A rebuild that never starts by itself, so a test runs it with `finishSearchCleanup`.
private func still() -> DeferredRebuild {
    DeferredRebuild(isBusy: { true }, sleep: { try await NeverClock().sleep(for: $0) })
}

@MainActor
private final class Rig {
    let directory: TemporaryDirectory
    /// The plugin's folder, not made until something writes into it.
    let folder: URL
    let keychain = CountingKeychain()
    let settings: DictationSettings
    var now = base

    init() throws {
        directory = try TemporaryDirectory()
        folder = directory.url.appending(path: "dictation", directoryHint: .isDirectory)
        settings = DictationSettings(PluginSettings(pluginID: "dictation", store: MemorySettingsStore()))
    }

    var file: URL { folder.appending(path: DictationStore.fileName) }

    func history(
        clock: any Clock<Duration> = ContinuousClock(), job: Bool = false
    ) -> DictationHistory {
        DictationHistory(
            directory: folder, keychain: keychain, settings: settings, clock: clock, now: { [self] in now },
            runsRetentionJob: job, logger: Logger(subsystem: "com.lintelapp.tests", category: "dictation"))
    }

    /// A history that was on: `entries` go in, then the switch goes off.
    @discardableResult
    func seed(_ entries: [DictationEntry], trashed: [Int: TimeInterval] = [:]) throws -> [Int64] {
        settings.setHistoryEnabled(true)
        let on = history()
        on.open()
        let store = try #require(on.store)
        let ids = try entries.map { try store.insert($0) }
        for (index, age) in trashed { _ = try store.trash(id: ids[index], at: base.addingTimeInterval(-age)) }
        on.close()
        settings.setHistoryEnabled(false)
        return ids
    }

    func switchedOff(clock: any Clock<Duration> = ContinuousClock(), job: Bool = false) -> DictationHistory {
        settings.setHistoryEnabled(false)
        let history = history(clock: clock, job: job)
        history.open()
        return history
    }

    var keys: MasterKeys {
        get throws {
            let master = try #require(keychain.memory.state.withLock { $0.items[keyItem] })
            return try #require(MasterKeys(master: master))
        }
    }

    /// The database on a handle of the test's own, which schedules nothing.
    func handle() throws -> DictationStore {
        let queue = try DatabaseFactory.openQueue(at: file, key: keys.database, migrator: DictationStore.migrator)
        try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA secure_delete = ON") }
        return DictationStore(database: queue)
    }

    /// Every row, the ones in Recently deleted included.
    func rows() throws -> [DictationEntry] {
        let store = try handle()
        defer { try? store.close() }
        return try store.recent(limit: 100_000) + store.trashedEntries(limit: 100_000)
    }

    func texts() throws -> Set<String> { Set(try rows().map(\.rawText)) }

    func isClean() throws -> Bool {
        let store = try handle()
        defer { try? store.close() }
        return try store.read { try DictationStore.search.isClean($0) }
    }

    /// What the next start does with a rebuild that waits.
    func finishSearchCleanup() throws {
        let store = try DictationStore.open(in: folder, keys: keys, searchCleanup: still())
        #expect(store.finishSearchCleanup() == nil)
        try store.close()
    }

    /// Which of the words are anywhere in the decrypted file, free pages aside (a compacted copy).
    func found(_ words: Set<String>) throws -> Set<String> {
        let copy = directory.url.appending(path: "compacted.sqlite")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: file, to: copy)
        let queue = try DatabaseFactory.openQueue(at: copy, key: keys.database, migrator: DictationStore.migrator)
        try queue.writeWithoutTransaction { try $0.execute(sql: "VACUUM") }
        try queue.close()
        let key = try keys.derived(info: "sqlcipher").withUnsafeBytes { Data($0) }
        return wordsFound(words, in: try decryptedPages(of: copy, key: key))
    }

    func listing() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }
}

@MainActor
@Suite struct DictationSwitchedOffHistoryTests {
    @Test(arguments: [1, 7, 30, 90])
    func onlyEntriesOlderThanTheTermGo(days: Int) throws {
        let rig = try Rig()
        let term = Double(days) * day
        try rig.seed([
            entry("fresh", age: 0), entry("younger", age: term - 1), entry("exact", age: term),
            entry("older", age: term + 1), entry("ancient", age: term * 10),
        ])
        rig.settings.setRetentionDays(days)
        let history = rig.switchedOff()
        #expect(history.applyRetention() == 2)
        #expect(history.entryCount == 3)
        #expect(history.status == .closed)
        #expect(history.store == nil && history.storeBox.value == nil && history.storeID == nil, "nothing is shown")
        history.close()
        #expect(try rig.texts() == ["fresh", "younger", "exact"])
    }

    @Test func theTermCanBeChangedBothWays() throws {
        let rig = try Rig()
        rig.settings.setRetentionDays(90)
        try rig.seed([entry("two", age: 2 * day), entry("ten", age: 10 * day), entry("forty", age: 40 * day)])
        let history = rig.switchedOff()
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        #expect(history.entryCount == 3)
        model.retentionDays = 30
        #expect(history.entryCount == 2)
        model.retentionDays = 7
        #expect(history.entryCount == 1)
        model.retentionDays = 90
        #expect(history.entryCount == 1, "a longer term brings nothing back and takes nothing")
        history.close()
        #expect(try rig.texts() == ["two"])
    }

    @Test func aClockSetBackDeletesNothing() throws {
        let rig = try Rig()
        try rig.seed([entry("one", age: 0), entry("two", age: 29 * day)])
        rig.now = base.addingTimeInterval(-400 * day)
        let history = rig.switchedOff()
        #expect(history.applyRetention() == 0)
        #expect(history.entryCount == 2)
        rig.now = base.addingTimeInterval(2 * day)
        #expect(history.applyRetention() == 1)
        history.close()
        #expect(try rig.texts() == ["one"])
    }

    @Test func theEntryLimitAppliesAsItDoesWhenOn() throws {
        let rig = try Rig()
        try rig.seed(
            [
                entry("newest", age: 1), entry("second", age: 2), entry("trashed", age: 3), entry("third", age: 4),
                entry("trashed and old", age: 31 * day),
            ],
            trashed: [2: 1, 4: 1])
        let history = rig.switchedOff()
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        model.maximumEntries = 2
        history.close()
        // Recently deleted does not count toward the maximum, and goes at once when older than the term.
        #expect(try rig.texts() == ["newest", "second", "trashed"])
    }

    @Test(.timeLimit(.minutes(5))) func anOldEntryGoesAfterARestartWithNothingToDo() async throws {
        let rig = try Rig()
        try rig.seed([entry("fresh", age: day), entry("\(secret) old", age: 31 * day)])
        #expect(try rig.found([secret.lowercased()]) != [], "precondition")
        let clock = LintelTestSupport.TestClock()
        let history = rig.switchedOff(clock: clock, job: true)
        #expect(await waitForObserved("the old entry went") { history.entryCount == 1 })
        history.close()
        #expect(try rig.texts() == ["fresh"])

        // Time passes and the app starts again, the history still off.
        rig.now = base.addingTimeInterval(30 * day)
        let again = rig.switchedOff(clock: LintelTestSupport.TestClock(), job: true)
        #expect(await waitForObserved("the last entry went") { again.entryCount == 0 })
        again.close()
        #expect(try rig.texts() == [])
        try rig.finishSearchCleanup()
        #expect(try rig.found([secret.lowercased()]) == [])
    }

    @Test(.timeLimit(.minutes(5))) func recentlyDeletedIsStillPurgedByTheJob() async throws {
        let rig = try Rig()
        rig.settings.setRetentionDays(90)
        try rig.seed([entry("live", age: day), entry("deleted", age: 40 * day)], trashed: [1: 31 * day])
        let clock = LintelTestSupport.TestClock()
        let history = rig.switchedOff(clock: clock, job: true)
        #expect(await clock.waitForSleepers(1))
        #expect(history.entryCount == 2, "not on the first pass, as when the history is on")
        clock.advance(by: DictationHistory.firstTrashPurgeDelay)
        #expect(await waitForObserved("purged") { history.entryCount == 1 })
        history.close()
        #expect(try rig.texts() == ["live"])
    }

    @Test func aNewDictationIsNotSaved() throws {
        let rig = try Rig()
        try rig.seed([entry("kept", age: day)])
        let history = rig.switchedOff()
        #expect(history.entryCount == 1)
        #expect(!history.isRecording)
        history.record(entry("new", age: 0))
        history.close()
        #expect(try rig.texts() == ["kept"])
    }

    @Test func switchingBackOnShowsWhatIsLeft() throws {
        let rig = try Rig()
        let ids = try rig.seed([entry("stays", age: day), entry("goes", age: 40 * day)])
        rig.settings.setHistoryEnabled(true)
        let history = rig.history()
        history.open()
        let identity = try #require(history.storeID)
        let model = HistorySettingsModel(settings: rig.settings, history: history)

        // The switch asks first; "Keep Old Entries" is the way off.
        model.keepOldEntries()
        #expect(history.storeBox.value == nil && history.storeID == nil)
        #expect(history.applyRetention() == 1)
        #expect(history.entryCount == 1)

        model.isEnabled = true
        #expect(history.status == .ready)
        #expect(history.storeID == identity, "note keys stay")
        #expect(try #require(history.store).recent(limit: 10).map(\.id) == [ids[0]])
        #expect(history.entryCount == 1)
        history.close()
    }

    @Test func clearHistoryWorksWhileOff() throws {
        let rig = try Rig()
        try rig.seed([entry("\(secret) one", age: day), entry("two", age: 2 * day)], trashed: [1: 1])
        let history = rig.switchedOff()
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        #expect(history.entryCount == 2, "what the Clear button is enabled by")
        model.clear()
        #expect(model.errorMessage == nil)
        #expect(history.entryCount == 0)
        history.close()
        #expect(try rig.texts() == [])
        #expect(try rig.found([secret.lowercased()]) == [])
        #expect(rig.keychain.memory.itemNames == [keyItem], "the key and the database stay")
    }

    @Test func theClearButtonAndTheTwoListsStayOnWhileOff() throws {
        let rig = try Rig()
        try rig.seed([entry("one", age: day)])
        let history = rig.switchedOff()
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        #expect(model.canClear, "entries are there, the history is off")
        model.clear()
        #expect(!model.canClear, "nothing left to clear")
        history.close()

        // SwiftUI reports no enabled state to a unit test, so the rows are read from their source: the Clear button
        // follows `canClear`, "At most" only the history it does nothing for, and "Keep for" stays on.
        var root = URL(filePath: #filePath)
        for _ in 0..<3 { root.deleteLastPathComponent() }
        let pane = try String(
            contentsOf: root.appending(path: "Sources/DictationPlugin/DictationSettingsPane.swift"), encoding: .utf8)
        let start = try #require(pane.range(of: "struct DictationHistoryRows"))
        let end = try #require(pane.range(of: "history.errorMessage", range: start.upperBound..<pane.endIndex))
        let rows = pane[start.upperBound..<end.lowerBound]
        #expect(rows.components(separatedBy: ".disabled(").count == 3, "two conditions in the History rows")
        #expect(rows.contains(".disabled(!history.limitApplies)"))
        #expect(rows.contains(".disabled(!history.canClear)"))
    }

    @Test func aDeletedEntryLeavesNoWordBehind() throws {
        let rig = try Rig()
        try rig.seed([entry("plan budget", age: day), entry("password \(secret)", age: 40 * day)])
        #expect(try rig.found([secret.lowercased()]) != [], "precondition")
        // The first rebuild is done here. Left to the open below, it starts a second after the first read and on a
        // slow machine it is through before the close.
        try rig.finishSearchCleanup()
        #expect(try rig.isClean(), "precondition")
        let history = rig.switchedOff()
        #expect(history.applyRetention() == 1)
        history.close()
        #expect(try !rig.isClean(), "the delete left its mark")
        try rig.finishSearchCleanup()
        #expect(try rig.found([secret.lowercased()]) == [])
    }

    @Test(.timeLimit(.minutes(5))) func switchingOffDuringACleanupLosesNothingOfIt() async throws {
        let rig = try Rig()
        try rig.seed([entry("plan", age: day), entry("password \(secret)", age: 40 * day)])
        rig.settings.setHistoryEnabled(true)
        let history = rig.history()
        history.open()
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        // Removed now, the rebuild of the index still waiting when the switch goes off.
        #expect(history.applyRetention() == 1)
        model.isEnabled = false
        // Entries are left, so the switch asks first.
        await model.question?.value
        model.keepOldEntries()
        #expect(history.entryCount == 1)
        // The switched-off history rebuilds the index by itself after its first read.
        #expect(await pollUntil("rebuilt") { (try? rig.isClean()) == true })
        history.close()
        #expect(try rig.found([secret.lowercased()]) == [])
    }

    enum Refusal: CaseIterable { case locked, denied, missing, malformed }

    @Test(arguments: Refusal.allCases) func aKeychainThatCannotAnswerChangesNothing(refusal: Refusal) throws {
        let rig = try Rig()
        try rig.seed([entry("old", age: 400 * day), entry("new", age: day)])
        let bytes = try Data(contentsOf: rig.file)
        let files = try rig.listing()
        let writes = rig.keychain.writes
        rig.keychain.memory.state.withLock { state in
            switch refusal {
            case .locked: state.readError = .interactionNotAllowed
            case .denied: state.readError = .accessDenied
            case .missing: state.items = [:]
            case .malformed: state.items[keyItem] = Data([1, 2, 3])
            }
        }
        let history = rig.switchedOff(job: true)
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        #expect(history.status == .closed)
        #expect(history.entryCount == 0)
        #expect(history.applyRetention(purgesTrash: true) == 0)
        model.clear()
        #expect(model.errorMessage != nil)
        history.close()
        #expect(try Data(contentsOf: rig.file) == bytes)
        #expect(try rig.listing() == files, "nothing deleted, nothing archived")
        #expect(rig.keychain.writes == writes, "no key made, none removed")
    }

    @Test func withoutADatabaseNothingIsOpenedOrMade() throws {
        let rig = try Rig()
        let history = rig.switchedOff(job: true)
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        model.isEnabled = false
        model.retentionDays = 1
        model.maximumEntries = 100
        #expect(history.applyRetention() == 0)
        #expect(history.entryCount == 0)
        #expect(rig.keychain.reads == 0 && rig.keychain.writes == 0)
        #expect(!FileManager.default.fileExists(atPath: rig.folder.path))
    }

    @Test func closingEndsTheWorkOnASwitchedOffHistory() throws {
        let rig = try Rig()
        try rig.seed([entry("old", age: 40 * day)])
        let history = rig.switchedOff()
        history.close()
        #expect(history.entryCount == 0)
        #expect(history.applyRetention() == 0)
        #expect(throws: DictationStoreError.self) { try history.clear() }
        #expect(try rig.texts() == ["old"])
    }

    @Test func eraseDataStillRemovesTheKey() throws {
        let rig = try Rig()
        try rig.seed([entry("old", age: day)])
        let history = rig.switchedOff()
        try history.erase()
        #expect(rig.keychain.memory.itemNames.isEmpty)
        #expect(history.entryCount == 0)
    }
}

private struct Expected {
    var id: Int64
    var words: [String]
    var createdAt: Date
    var trashed: Bool
}

@MainActor
@Suite(.serialized) struct DictationSwitchedOffRandomHistoryTests {
    @Test(arguments: [1, 2, 3, 5, 8] as [UInt64])
    func whatExpiresGoesAndTheRestStays(seed: UInt64) throws {
        var random = SeededHistory(seed: seed)
        let rig = try Rig()
        rig.settings.setRetentionDays(90)
        var expected: [Expected] = []
        var gone: Set<String> = []
        var madeSoFar = 0

        func add(_ count: Int) throws {
            rig.settings.setHistoryEnabled(true)
            let on = rig.history()
            on.open()
            let store = try #require(on.store)
            for _ in 0..<count {
                let made = random.text(upTo: random.next(8) == 0 ? 600 : 40)
                // Whole seconds, each entry its own.
                madeSoFar += 1
                let age = Double(random.next(100)) * day + Double(madeSoFar)
                var new = entry(made.text, age: 0)
                new.createdAt = rig.now.addingTimeInterval(-age)
                let id = try store.insert(new)
                let trashed = random.next(6) == 0
                if trashed { _ = try store.trash(id: id, at: rig.now) }
                expected.append(Expected(id: id, words: made.markers, createdAt: new.createdAt, trashed: trashed))
            }
            // Nothing expires here: this history runs no job.
            on.close()
            rig.settings.setHistoryEnabled(false)
        }

        /// What one pass of retention is allowed to take, from the settings in force.
        func expire() {
            let cutoff = rig.now.addingTimeInterval(-Double(rig.settings.retentionDays) * day)
            let surplus = Set(
                expected.filter { !$0.trashed && $0.createdAt >= cutoff }
                    .sorted { $0.createdAt > $1.createdAt }
                    .dropFirst(rig.settings.maximumEntries).map(\.id))
            for item in expected where item.createdAt < cutoff || surplus.contains(item.id) {
                gone.formUnion(item.words)
            }
            expected.removeAll { $0.createdAt < cutoff || surplus.contains($0.id) }
        }

        try add(30)
        var history = rig.switchedOff()
        var model = HistorySettingsModel(settings: rig.settings, history: history)
        for step in 0..<50 {
            switch random.next(6) {
            case 0:
                model.retentionDays = [1, 7, 30, 90][random.next(4)]
                expire()
            case 1:
                model.maximumEntries = [3, 8, 15, 100][random.next(4)]
                expire()
            case 2:
                rig.now = rig.now.addingTimeInterval(Double(random.next(5)) * day)
                history.applyRetention()
                expire()
            case 3:
                history.close()
                history = rig.switchedOff()
                model = HistorySettingsModel(settings: rig.settings, history: history)
                history.applyRetention()
                expire()
            case 4:
                history.close()
                try add(1 + random.next(6))
                history = rig.switchedOff()
                model = HistorySettingsModel(settings: rig.settings, history: history)
            default:
                history.record(entry(random.marker(), age: 0))
            }
            #expect(history.entryCount == expected.count, "seed \(seed), step \(step)")
            history.close()
            #expect(Set(try rig.rows().map(\.id)) == Set(expected.map(\.id)), "seed \(seed), step \(step)")
            try rig.finishSearchCleanup()
            let alive = Set(expected.flatMap(\.words))
            #expect(try rig.found(alive) == alive, "the control of the search, seed \(seed), step \(step)")
            #expect(try rig.found(gone) == [], "seed \(seed), step \(step)")
            history = rig.switchedOff()
            model = HistorySettingsModel(settings: rig.settings, history: history)
        }
        #expect(!gone.isEmpty, "precondition")
        history.close()
    }
}

@MainActor
@Suite struct DictationSwitchedOffPluginTests {
    private final class Asked: Sendable {
        let ownerErased = Mutex<[Bool]>([])
    }

    /// `switchingOff`: the plugin's own settings, for a history that was on at the first start of this version and
    /// is then switched off, stored the way the app stores it.
    private func seed(
        _ harness: DictationHarness, _ keychain: MemoryKeychain, ages: [TimeInterval],
        switchingOff settings: DictationSettings? = nil
    ) throws {
        let history = DictationHistory(
            directory: harness.context.storageDirectory, keychain: keychain,
            settings: settings
                ?? DictationSettings(
                    PluginSettings(pluginID: "dictation", store: MemorySettingsStore())),
            clock: ContinuousClock(), runsRetentionJob: false, logger: harness.context.logger)
        history.open()
        for age in ages {
            var made = entry("made up", age: 0)
            made.createdAt = Date().addingTimeInterval(-age)
            _ = try #require(history.store).insert(made)
        }
        if let settings {
            settings.setHistoryEnabled(false)
            history.historyEnabledChanged()
        }
        history.close()
    }

    @Test(.timeLimit(.minutes(5))) func aStartWithTheHistoryOffRemovesWhatExpired() async throws {
        let keychain = MemoryKeychain()
        let harness = try DictationHarness(keychain: keychain)
        defer { harness.tearDown() }
        // The history was switched off in this version, so no seven days (`DictationHistoryHoldTests` covers those).
        try seed(
            harness, keychain, ages: [day, 40 * day], switchingOff: DictationSettings(harness.context.settings))
        let plugin = DictationPlugin(context: harness.context)
        try await plugin.activate()
        #expect(await waitForObserved("the old entry went") { plugin.history.entryCount == 1 })
        #expect(plugin.history.status == .closed)
        await plugin.deactivate()
    }

    @Test func aBareOverWithTheHistoryOffWaitsAndRemovesNothing() async throws {
        let keychain = MemoryKeychain()
        let harness = try DictationHarness(
            settings: ["plugins.dictation.historyEnabled": .bool(false)], keychain: keychain)
        defer { harness.tearDown() }
        try seed(harness, keychain, ages: [day, 40 * day])
        harness.settings.setValue(.string(#"{"state":"over"}"#), forKey: "plugins.dictation.expiryHold")
        let plugin = DictationPlugin(context: harness.context)
        try await plugin.activate()
        #expect(DictationSettings(harness.context.settings).expiryHold == .waiting)
        #expect(plugin.history.applyRetention(purgesTrash: true) == 0)
        #expect(plugin.history.entryCount == 2)
        await plugin.deactivate()
    }

    /// "Clear History" with "Also delete kept copies": a switched-off history cannot tell Notes which dictations are
    /// gone, and after a Clear they all are.
    @Test(arguments: [true, false]) func clearRemovesTheKeptCopiesEitherWay(historyIsOn: Bool) async throws {
        let keychain = MemoryKeychain()
        let asked = Asked()
        let harness = try DictationHarness(
            settings: ["plugins.dictation.historyEnabled": .bool(historyIsOn)], keychain: keychain,
            deleteKeptNoteCopies: { _, ownerErased in
                asked.ownerErased.withLock { $0.append(ownerErased) }
                return true
            })
        defer { harness.tearDown() }
        try seed(harness, keychain, ages: [day])
        let plugin = DictationPlugin(context: harness.context)
        try await plugin.activate()
        plugin.historyModel.clear()
        #expect(asked.ownerErased.withLock { $0 } == [], "no copy goes without the box")
        try seed(harness, keychain, ages: [day])
        await plugin.historyModel.clear(alsoDeleteKeptCopies: true)?.value
        #expect(asked.ownerErased.withLock { $0 } == [!historyIsOn])
        #expect(plugin.historyModel.errorMessage == nil)
        await plugin.deactivate()
    }
}
