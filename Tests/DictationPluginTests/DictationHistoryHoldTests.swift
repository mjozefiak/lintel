import Foundation
import LintelKit
import LintelPersistence
import LintelTestSupport
import Synchronization
import Testing
import os

@testable import DictationPlugin

// The seven days before a history that was already switched off deletes for the first time. Made-up words and a test
// keychain only.

private let day: TimeInterval = 86_400
private let hour: TimeInterval = 3_600
private let base = Date(timeIntervalSince1970: 1_800_000_000)
private let holdKey = "plugins.dictation.expiryHold"

private func entry(_ text: String, age: TimeInterval) -> DictationEntry {
    DictationEntry(
        createdAt: base.addingTimeInterval(-age), durationMs: 4_000, rawText: text, formattedText: nil,
        formatMode: .raw, formatStatus: .none, detectedLanguages: "pl", speechModelID: "m", formatterModel: nil,
        targetBundleID: nil, pasteResult: .pasted)
}

@MainActor
private final class Rig {
    let directory: TemporaryDirectory
    let folder: URL
    let keychain = MemoryKeychain()
    let store = MemorySettingsStore()
    let settings: DictationSettings
    var now = base

    init() throws {
        directory = try TemporaryDirectory()
        folder = directory.url.appending(path: "dictation", directoryHint: .isDirectory)
        settings = DictationSettings(PluginSettings(pluginID: "dictation", store: store))
    }

    func history(clock: any Clock<Duration> = ContinuousClock(), job: Bool = false) -> DictationHistory {
        DictationHistory(
            directory: folder, keychain: keychain, settings: settings, clock: clock, now: { [self] in now },
            runsRetentionJob: job, logger: Logger(subsystem: "com.lintelapp.tests", category: "dictation"))
    }

    /// What an earlier version left: entries, the history switched off, nothing known about the seven days.
    func older(_ entries: [DictationEntry], trashed: [Int: TimeInterval] = [:]) throws {
        settings.setHistoryEnabled(true)
        let on = history()
        on.open()
        let database = try #require(on.store)
        let ids = try entries.map { try database.insert($0) }
        for (index, age) in trashed { _ = try database.trash(id: ids[index], at: base.addingTimeInterval(-age)) }
        on.close()
        settings.setHistoryEnabled(false)
        store.setValue(nil, forKey: holdKey)
    }

    /// Two entries within the default term and three it would delete: by age, in Recently deleted too.
    func usual() throws {
        try older(
            [
                entry("today", age: 0), entry("last week", age: 7 * day), entry("old", age: 40 * day),
                entry("ancient", age: 400 * day), entry("deleted long ago", age: 5 * day),
            ],
            trashed: [4: 31 * day])
    }

    func opened(clock: any Clock<Duration> = ContinuousClock(), job: Bool = false) -> DictationHistory {
        let history = history(clock: clock, job: job)
        history.open()
        return history
    }

    var hold: DictationHistoryHold? { settings.expiryHold }

    /// The database of the history, opened beside it.
    func database() throws -> DictationStore {
        let master = try #require(keychain.state.withLock { $0.items["com.lintelapp.dictation/master-key"] })
        let keys = try #require(MasterKeys(master: master))
        let queue = try DatabaseFactory.openQueue(
            at: folder.appending(path: DictationStore.fileName), key: keys.database,
            migrator: DictationStore.migrator)
        return DictationStore(database: queue)
    }

    /// Every row, the ones in Recently deleted included.
    func texts() throws -> Set<String> {
        let master = try #require(keychain.state.withLock { $0.items["com.lintelapp.dictation/master-key"] })
        let keys = try #require(MasterKeys(master: master))
        let queue = try DatabaseFactory.openQueue(
            at: folder.appending(path: DictationStore.fileName), key: keys.database,
            migrator: DictationStore.migrator)
        let database = DictationStore(database: queue)
        defer { try? database.close() }
        return Set(try (database.recent(limit: 100_000) + database.trashedEntries(limit: 100_000)).map(\.rawText))
    }

    /// The clock goes on in steps a running Lintel would see, each followed by a full pass.
    func run(_ history: DictationHistory, for duration: TimeInterval, step: TimeInterval = 6 * hour) {
        var left = duration
        while left > 0 {
            let next = min(step, left)
            now = now.addingTimeInterval(next)
            left -= next
            history.applyRetention(purgesTrash: true)
        }
    }
}

private let all: Set<String> = ["today", "last week", "old", "ancient", "deleted long ago"]
private let kept: Set<String> = ["today", "last week"]

@MainActor
@Suite struct DictationHistoryHoldTests {
    // MARK: Before the line is shown

    @Test func nothingGoesUntilTheLineWasShown() throws {
        let rig = try Rig()
        try rig.usual()
        var history = rig.opened()
        #expect(rig.hold == .waiting)
        rig.run(history, for: 40 * day, step: day)
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        model.retentionDays = 1
        model.maximumEntries = 1
        #expect(history.applyRetention(purgesTrash: true) == 0)
        history.close()
        history = rig.opened()
        #expect(history.applyRetention(purgesTrash: true) == 0)
        #expect(rig.hold == .waiting)
        history.close()
        #expect(try rig.texts() == all)
    }

    @Test(.timeLimit(.minutes(5))) func theJobDeletesNothingWhileTheDaysAreNotOver() async throws {
        let rig = try Rig()
        try rig.usual()
        let clock = LintelTestSupport.TestClock()
        let history = rig.opened(clock: clock, job: true)
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: DictationHistory.firstTrashPurgeDelay)
        #expect(await clock.waitForSleepers(1))
        #expect(history.entryCount == all.count)
        history.close()
        #expect(try rig.texts() == all)
    }

    @Test func theEntryLimitWaitsToo() throws {
        let rig = try Rig()
        rig.settings.setMaximumEntries(1)
        try rig.older([entry("newest", age: 0), entry("second", age: day), entry("third", age: 2 * day)])
        let history = rig.opened()
        #expect(history.applyRetention() == 0)
        let notice = try #require(history.showExpiryNotice())
        #expect(notice.count == 2)
        rig.run(history, for: 7 * day)
        history.close()
        #expect(try rig.texts() == ["newest"])
    }

    // MARK: The seven days

    @Test func theyRunFromTheFirstShowingToTheSecond() throws {
        let rig = try Rig()
        try rig.usual()
        let history = rig.opened()
        // Lintel runs for three days before anyone opens the panel.
        rig.run(history, for: 3 * day)
        let shownAt = rig.now
        let notice = try #require(history.showExpiryNotice())
        #expect(notice == DictationHistoryNotice(count: 2, date: shownAt.addingTimeInterval(7 * day)))
        rig.run(history, for: 7 * day - 1)
        #expect(history.entryCount == all.count)
        #expect(history.showExpiryNotice() == notice, "the date stands while the days run")
        rig.now = shownAt.addingTimeInterval(7 * day)
        #expect(history.applyRetention() == notice.count, "what the line said goes at once")
        #expect(history.applyRetention(purgesTrash: true) == 1, "Recently deleted follows")
        #expect(rig.hold == .over)
        #expect(history.showExpiryNotice() == nil)
        history.close()
        #expect(try rig.texts() == kept, "and only what the term says")
    }

    /// Ten dictations a day, and the Mac asleep over a weekend when the days run out: the first deletion comes late
    /// and finds more. No number the line said is ever larger than what went.
    @Test(arguments: [false, true])
    func theNumberInTheLineIsNeverLargerThanWhatGoes(dismissed: Bool) throws {
        let rig = try Rig()
        try rig.older((0..<450).map { entry("made up \($0)", age: Double($0) / 10 * day + hour) })
        let history = rig.opened()
        var said = [try #require(history.showExpiryNotice()).count]
        if dismissed { history.dismissExpiryNotice() }
        for _ in 0..<24 {
            rig.run(history, for: 6 * hour)
            if let notice = history.showExpiryNotice() { said.append(notice.count) }
        }
        #expect(try rig.texts().count == 450, "six days: nothing goes yet")
        rig.now = rig.now.addingTimeInterval(3 * day)
        history.applyRetention(purgesTrash: true)
        history.close()
        let gone = try 450 - rig.texts().count
        let most = try #require(said.max())
        #expect(most > 0 && most <= gone, "said \(most), \(gone) went")
        #expect(gone > most, "the sleep makes more expire than the line could know")
    }

    @Test func theNumberCountsWhatExpiresByTheDate() throws {
        let rig = try Rig()
        // Within the term today, past it in seven days.
        try rig.older([
            entry("stays", age: day), entry("expires on the way", age: 25 * day), entry("old", age: 31 * day),
        ])
        let history = rig.opened()
        #expect(history.showExpiryNotice()?.count == 2)
        rig.run(history, for: 7 * day - 1)
        #expect(history.entryCount == 3, "not even the one that was already old")
        rig.run(history, for: 1)
        history.close()
        #expect(try rig.texts() == ["stays"])
    }

    @Test func aNewTermIsCountedAgainAndTheDateStays() throws {
        let rig = try Rig()
        try rig.older([
            entry("today", age: 0), entry("ten days", age: 10 * day), entry("old", age: 40 * day),
            entry("ancient", age: 400 * day),
        ])
        let history = rig.opened()
        let first = try #require(history.showExpiryNotice())
        #expect(first.count == 2)
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        rig.run(history, for: day)
        model.retentionDays = 7
        #expect(history.showExpiryNotice() == DictationHistoryNotice(count: 3, date: first.date))
        model.retentionDays = 90
        #expect(history.showExpiryNotice() == DictationHistoryNotice(count: 1, date: first.date))
        // Nothing left to delete: no line. A shorter term brings it back, with the same date.
        model.retentionDays = 100_000
        #expect(history.showExpiryNotice() == nil)
        model.retentionDays = 30
        #expect(history.showExpiryNotice() == first)
        #expect(history.entryCount == 4)
        history.close()
    }

    @Test func anEntryThatExpiresTomorrowGetsTheLineAndTheSevenDays() throws {
        let rig = try Rig()
        try rig.older([entry("one", age: day), entry("tomorrow", age: 29 * day)])
        let history = rig.opened()
        #expect(rig.hold == .waiting)
        let shownAt = rig.now
        #expect(
            history.showExpiryNotice()
                == DictationHistoryNotice(count: 1, date: shownAt.addingTimeInterval(7 * day)))
        rig.run(history, for: 7 * day - 1)
        #expect(history.entryCount == 2)
        rig.run(history, for: 1)
        history.close()
        #expect(try rig.texts() == ["one"])
    }

    @Test func theLineWaitsUntilSomethingWouldGoWithinSevenDays() throws {
        let rig = try Rig()
        rig.settings.setRetentionDays(90)
        // Past the term in 40 days.
        try rig.older([entry("later", age: 50 * day)])
        let history = rig.opened()
        #expect(rig.hold == .waiting)
        rig.run(history, for: 33 * day, step: day)
        #expect(history.showExpiryNotice() == nil)
        #expect(rig.hold == .waiting, "no time runs before the line")
        rig.run(history, for: 1)
        let shownAt = rig.now
        #expect(
            history.showExpiryNotice()
                == DictationHistoryNotice(count: 1, date: shownAt.addingTimeInterval(7 * day)))
        rig.run(history, for: 7 * day - 1)
        #expect(history.entryCount == 1)
        rig.run(history, for: 1)
        history.close()
        #expect(try rig.texts() == [])
    }

    @Test func anEntryOnlyInRecentlyDeletedWaitsToo() throws {
        let rig = try Rig()
        try rig.older([entry("deleted", age: day)], trashed: [0: day])
        let history = rig.opened()
        #expect(rig.hold == .waiting)
        history.close()
    }

    @Test func anEmptyHistoryBringsNoLineAndNoDelay() throws {
        let rig = try Rig()
        try rig.older([])
        let history = rig.opened()
        #expect(rig.hold == .over)
        #expect(history.showExpiryNotice() == nil)
        history.close()
    }

    @Test func switchingOnWithNothingToDeleteBringsNoDelay() throws {
        let rig = try Rig()
        try rig.older([entry("one", age: day), entry("two", age: 10 * day)])
        let history = rig.opened()
        #expect(rig.hold == .waiting)
        HistorySettingsModel(settings: rig.settings, history: history).isEnabled = true
        #expect(rig.hold == .over)
        rig.run(history, for: 21 * day, step: day)
        history.close()
        #expect(try rig.texts() == ["one"], "the usual term from here")
    }

    @Test func switchingOnBeforeSomethingExpiresTomorrowKeepsItSevenDays() throws {
        let rig = try Rig()
        try rig.older([entry("one", age: day), entry("tomorrow", age: 29 * day)])
        let history = rig.opened()
        HistorySettingsModel(settings: rig.settings, history: history).isEnabled = true
        rig.run(history, for: 7 * day - 1)
        #expect(history.entryCount == 2)
        rig.run(history, for: 1)
        history.close()
        #expect(try rig.texts() == ["one"])
    }

    @Test func switchingOffInThisVersionBringsNoDelay() throws {
        let rig = try Rig()
        let on = rig.opened()
        let database = try #require(on.store)
        _ = try database.insert(entry("fresh", age: day))
        _ = try database.insert(entry("old", age: 40 * day))
        #expect(rig.hold == .over, "the history was on at the first start")
        rig.settings.setHistoryEnabled(false)
        on.historyEnabledChanged()
        #expect(on.showExpiryNotice() == nil)
        #expect(on.applyRetention() == 1)
        on.close()
        #expect(try rig.texts() == ["fresh"])
    }

    @Test func withoutADatabaseNothingWaits() throws {
        let rig = try Rig()
        rig.settings.setHistoryEnabled(false)
        let history = rig.opened()
        #expect(rig.hold == .over)
        #expect(history.showExpiryNotice() == nil)
        #expect(rig.keychain.itemNames.isEmpty)
    }

    // MARK: Clear and Erase

    @Test func clearHistoryActsAtOnce() throws {
        let rig = try Rig()
        try rig.usual()
        let history = rig.opened()
        #expect(history.showExpiryNotice() != nil)
        try history.clear()
        #expect(history.showExpiryNotice() == nil)
        #expect(history.entryCount == 0)
        #expect(rig.hold == .over)
        history.close()
        #expect(try rig.texts() == [])
    }

    @Test func eraseDataActsAtOnce() throws {
        let rig = try Rig()
        try rig.usual()
        let history = rig.opened()
        try history.erase()
        #expect(history.showExpiryNotice() == nil)
        #expect(rig.keychain.itemNames.isEmpty)
        #expect(rig.hold == .over)
    }

    // MARK: Switched on again

    @Test func switchingOnAfterTheLineKeepsItsDate() throws {
        let rig = try Rig()
        try rig.usual()
        let history = rig.opened()
        let notice = try #require(history.showExpiryNotice())
        let model = HistorySettingsModel(settings: rig.settings, history: history)
        model.isEnabled = true
        #expect(history.status == .ready)
        #expect(history.showExpiryNotice() == nil, "the history is on")
        rig.run(history, for: 3 * day)
        #expect(history.entryCount == all.count)
        // Off again before the date, through the question: the line is back, with the date it gave.
        model.keepOldEntries()
        #expect(history.showExpiryNotice() == notice)
        model.isEnabled = true
        rig.run(history, for: 4 * day - 1)
        #expect(history.entryCount == all.count)
        rig.run(history, for: 1)
        history.close()
        #expect(try rig.texts() == kept)
    }

    @Test func switchingOnBeforeTheLineStartsTheDaysThen() throws {
        let rig = try Rig()
        try rig.usual()
        let history = rig.opened()
        rig.run(history, for: 2 * day)
        HistorySettingsModel(settings: rig.settings, history: history).isEnabled = true
        #expect(history.entryCount == all.count, "nothing goes at the switch")
        rig.run(history, for: 7 * day - 1)
        #expect(history.entryCount == all.count)
        rig.run(history, for: 1)
        history.close()
        #expect(try rig.texts() == kept)
    }

    @Test func switchingOnWhileTheKeyCouldNotBeReadDeletesNothing() throws {
        let rig = try Rig()
        try rig.usual()
        rig.keychain.state.withLock { $0.readError = .interactionNotAllowed }
        let history = rig.opened()
        #expect(rig.hold == nil, "nothing is decided without the database")
        rig.keychain.state.withLock { $0.readError = nil }
        rig.settings.setHistoryEnabled(true)
        history.historyEnabledChanged()
        #expect(history.status == .ready)
        #expect(history.applyRetention() == 0)
        history.close()
        #expect(try rig.texts() == all)
    }

    // MARK: Switched off again, the line never shown

    /// On through the pane's switch. Off without the question, as a history comes from a version that did not ask it:
    /// with entries the switch asks first.
    private func toggle(_ history: DictationHistory, _ rig: Rig, to isEnabled: Bool) {
        if isEnabled {
            HistorySettingsModel(settings: rig.settings, history: history).isEnabled = true
        } else {
            rig.settings.setHistoryEnabled(false)
            history.historyEnabledChanged()
        }
    }

    /// 29 days old: something goes within seven days at the switch. 10 days old: nothing does.
    @Test(arguments: [29, 10] as [Double])
    func switchedOnAndOffBeforeTheLineItWaitsAgain(age: Double) throws {
        let rig = try Rig()
        try rig.older([entry("one", age: day), entry("other", age: age * day)])
        let history = rig.opened()
        for round in 1...2 {
            toggle(history, rig, to: true)
            toggle(history, rig, to: false)
            #expect(rig.hold == .waiting, "round \(round)")
        }
        rig.run(history, for: 21 * day, step: day)
        #expect(history.entryCount == 2, "nothing goes before the line")
        let shownAt = rig.now
        #expect(
            history.showExpiryNotice()
                == DictationHistoryNotice(count: 1, date: shownAt.addingTimeInterval(7 * day)))
        rig.run(history, for: 7 * day - 1)
        #expect(history.entryCount == 2)
        rig.run(history, for: 1)
        history.close()
        #expect(try rig.texts() == ["one"])
    }

    @Test(arguments: [29, 10] as [Double])
    func aRestartBetweenTheSwitchesChangesNothing(age: Double) throws {
        let rig = try Rig()
        try rig.older([entry("one", age: day), entry("other", age: age * day)])
        var history = rig.opened()
        for _ in 1...2 {
            toggle(history, rig, to: true)
            history.close()
            history = rig.opened()
            toggle(history, rig, to: false)
            history.close()
            history = rig.opened()
        }
        #expect(rig.hold == .waiting)
        rig.run(history, for: 21 * day, step: day)
        history.close()
        #expect(try rig.texts() == ["one", "other"])
    }

    @Test func daysThatRanOutWhileItWasOnDoNotCountForTheLine() throws {
        let rig = try Rig()
        try rig.older([entry("one", age: day), entry("ten days", age: 10 * day), entry("tomorrow", age: 29 * day)])
        let history = rig.opened()
        toggle(history, rig, to: true)
        rig.run(history, for: 8 * day, step: day)
        #expect(history.entryCount == 2, "on, the usual term after seven days")
        toggle(history, rig, to: false)
        #expect(rig.hold == .waiting)
        rig.run(history, for: 21 * day, step: day)
        history.close()
        #expect(try rig.texts() == ["one", "ten days"])
    }

    @Test func aRestartWithTheHistoryOnKeepsCounting() throws {
        let rig = try Rig()
        try rig.usual()
        var history = rig.opened()
        toggle(history, rig, to: true)
        rig.run(history, for: 3 * day)
        history.close()
        history = rig.opened()
        rig.run(history, for: 4 * day)
        history.close()
        #expect(try rig.texts() == kept)
    }

    /// Values without the trace of a showing, also one that cannot be read and claims it.
    @Test(arguments: [
        #"{"state":"over"}"#, #"{"dismissed":true,"seen":1800000000,"served":0,"state":"counting"}"#,
        #"{"settled":true,"state":"later"}"#,
    ])
    func aStoredValueWithoutTheTraceWaitsAgain(stored: String) throws {
        let rig = try Rig()
        try rig.usual()
        rig.store.setValue(.string(stored), forKey: holdKey)
        let history = rig.opened()
        #expect(rig.hold == .waiting)
        toggle(history, rig, to: true)
        toggle(history, rig, to: false)
        #expect(rig.hold == .waiting)
        rig.run(history, for: 21 * day, step: day)
        history.close()
        #expect(try rig.texts() == all)
    }

    @Test func aStoredShowingWithoutTheTraceIsStillAShowing() throws {
        let rig = try Rig()
        try rig.usual()
        rig.store.setValue(
            .string(#"{"dismissed":false,"seen":1800000000,"served":0,"state":"counting"}"#), forKey: holdKey)
        let history = rig.opened()
        #expect(history.showExpiryNotice()?.date == base.addingTimeInterval(7 * day))
        history.close()
    }

    @Test(arguments: [false, true])
    func afterTheLineSwitchingBringsNoNewWait(pressed: Bool) throws {
        let rig = try Rig()
        try rig.usual()
        let history = rig.opened()
        #expect(history.showExpiryNotice() != nil)
        if pressed { history.dismissExpiryNotice() }
        toggle(history, rig, to: true)
        toggle(history, rig, to: false)
        #expect(rig.hold == .counting(served: 0, seen: base, dismissed: pressed))
        rig.run(history, for: 7 * day)
        #expect(rig.hold == .over)
        #expect(history.entryCount == kept.count)
        toggle(history, rig, to: true)
        toggle(history, rig, to: false)
        #expect(rig.hold == .over)
        history.close()
    }

    enum NothingOld: CaseIterable {
        case noDatabase, emptyHistory, cleared, erased
    }

    @Test(arguments: NothingOld.allCases)
    func withNothingFromBeforeSwitchingOffBringsNoWait(start: NothingOld) throws {
        let rig = try Rig()
        switch start {
        case .noDatabase: rig.settings.setHistoryEnabled(false)
        case .emptyHistory: try rig.older([])
        case .cleared, .erased: try rig.usual()
        }
        let history = rig.opened()
        if start == .cleared { try history.clear() }
        if start == .erased {
            try history.erase()
            // The host removes the folder.
            try FileManager.default.removeItem(at: rig.folder)
        }
        #expect(rig.hold == .over)
        #expect(rig.settings.isExpiryHoldSettled, "stored with the trace")
        toggle(history, rig, to: true)
        _ = try #require(history.store).insert(entry("old", age: 40 * day))
        toggle(history, rig, to: false)
        #expect(rig.hold == .over)
        #expect(history.applyRetention() == 1)
        history.close()
    }

    // MARK: The clock

    @Test func aClockSetBackNeitherCutsNorStretchesTheDaysForEver() throws {
        let rig = try Rig()
        try rig.usual()
        let history = rig.opened()
        _ = history.showExpiryNotice()
        rig.run(history, for: 2 * day)
        rig.now = rig.now.addingTimeInterval(-400 * day)
        #expect(history.applyRetention(purgesTrash: true) == 0)
        // Five more days of running finish it, wherever the clock stands.
        rig.run(history, for: 5 * day - 1)
        #expect(rig.hold != .over)
        #expect(history.entryCount == all.count)
        rig.run(history, for: 1)
        #expect(rig.hold == .over)
        history.close()
    }

    @Test func aClockSetForwardDoesNotEndTheDays() throws {
        let rig = try Rig()
        try rig.usual()
        let history = rig.opened()
        _ = history.showExpiryNotice()
        rig.run(history, for: day)
        let real = rig.now
        rig.now = real.addingTimeInterval(365 * day)
        #expect(history.applyRetention(purgesTrash: true) == 0, "a year forward counts as one day")
        #expect(history.entryCount == all.count)
        rig.now = real
        #expect(history.applyRetention(purgesTrash: true) == 0)
        rig.run(history, for: 5 * day - 1)
        #expect(history.entryCount == all.count)
        rig.run(history, for: 1)
        history.close()
        #expect(try rig.texts() == kept)
    }

    @Test func aClockJumpBeforeTheLineDeletesNothing() throws {
        let rig = try Rig()
        try rig.usual()
        let history = rig.opened()
        rig.now = base.addingTimeInterval(365 * day)
        #expect(history.applyRetention(purgesTrash: true) == 0)
        #expect(rig.hold == .waiting)
        history.close()
        #expect(try rig.texts() == all)
    }

    // MARK: The stored state

    @Test(arguments: [
        "", "garbage", #"{"state":"later"}"#, #"{"state":"counting","served":10}"#,
        #"{"state":"counting","served":-1,"seen":0}"#,
    ])
    func aStateThatCannotBeReadDeletesNothing(stored: String) throws {
        let rig = try Rig()
        try rig.usual()
        rig.store.setValue(.string(stored), forKey: holdKey)
        let history = rig.opened()
        #expect(history.applyRetention(purgesTrash: true) == 0)
        #expect(history.showExpiryNotice()?.count == 2, "the line comes again")
        #expect(history.applyRetention(purgesTrash: true) == 0)
        history.close()
        #expect(try rig.texts() == all)
    }

    @Test func theStateSurvivesBeingStored() {
        for hold in [
            DictationHistoryHold.waiting, .over, .counting(served: 1.5 * day, seen: base, dismissed: false),
            .counting(served: 0, seen: base, dismissed: true),
        ] {
            #expect(DictationHistoryHold(stored: hold.stored) == hold)
        }
    }

    // MARK: Shown once

    @Test func theLineStaysUntilAButtonAndComesBackAfterARestart() throws {
        let rig = try Rig()
        try rig.usual()
        var history = rig.opened()
        let notice = try #require(history.showExpiryNotice())
        #expect(history.showExpiryNotice() == notice)
        history.close()
        rig.now = rig.now.addingTimeInterval(hour)
        history = rig.opened()
        #expect(history.showExpiryNotice() == notice, "no button was pressed")
        history.dismissExpiryNotice()
        #expect(history.showExpiryNotice() == nil)
        history.applyRetention()
        #expect(history.showExpiryNotice() == nil)
        history.close()
        history = rig.opened()
        #expect(history.showExpiryNotice() == nil, "never again")
        #expect(history.entryCount == all.count, "the days go on")
        history.close()
    }

    // MARK: The number

    /// A first start after the days are over takes the history's own entries only; Recently deleted follows an hour
    /// later. The line says no more than the first of the two.
    @Test func theNumberLeavesOutRecentlyDeletedAlsoAfterARestart() throws {
        let rig = try Rig()
        rig.settings.setRetentionDays(90)
        try rig.older(
            [entry("kept", age: day), entry("old", age: 85 * day), entry("in the trash", age: 40 * day)],
            trashed: [2: 25 * day])
        var history = rig.opened()
        let notice = try #require(history.showExpiryNotice())
        #expect(notice.count == 1)
        rig.run(history, for: 7 * day - 1)
        history.close()
        rig.now = rig.now.addingTimeInterval(1)
        history = rig.opened()
        #expect(history.applyRetention() == notice.count, "what the line said goes at the first pass")
        history.close()
        #expect(try rig.texts() == ["kept", "in the trash"])
    }

    @Test func theCountOfTheHistoryItselfLeavesRecentlyDeletedOutOfTheTermAndTheLimit() throws {
        let rig = try Rig()
        try rig.older(
            [
                entry("kept", age: day), entry("old", age: 100 * day), entry("old, in the trash", age: 95 * day),
                entry("new, in the trash", age: hour),
            ], trashed: [2: day, 3: hour / 2])
        let store = try rig.database()
        defer { try? store.close() }
        let term = rig.now.addingTimeInterval(-90 * day)
        #expect(try store.liveDueCount(cutoff: term, maximumCount: 100) == 1)
        #expect(try store.liveDueCount(cutoff: .distantPast, maximumCount: 2) == 0)
        #expect(try store.liveDueCount(cutoff: .distantPast, maximumCount: 1) == 1)
    }

    /// Only Recently deleted waits: the line still comes, and counts those entries, also after a restart. Past the
    /// term they go at the first pass; deleted more than 30 days ago they go with the first purge.
    @Test(arguments: [(40.0, 1.0, 1), (5.0, 31.0, 0)])
    func theNumberCountsRecentlyDeletedWhenNothingElseWaits(age: Double, trashed: Double, atOnce: Int) throws {
        let rig = try Rig()
        try rig.older([entry("kept", age: day), entry("in the trash", age: age * day)], trashed: [1: trashed * day])
        var history = rig.opened()
        let shownAt = rig.now
        let notice = try #require(history.showExpiryNotice())
        #expect(notice == DictationHistoryNotice(count: 1, date: shownAt.addingTimeInterval(7 * day)))
        history.close()
        history = rig.opened()
        #expect(history.showExpiryNotice() == notice, "the same line after a restart")
        rig.run(history, for: 7 * day - 1)
        #expect(history.entryCount == 2)
        history.close()
        #expect(try rig.texts() == ["kept", "in the trash"], "the seven days hold for Recently deleted too")
        rig.now = rig.now.addingTimeInterval(1)
        history = rig.opened()
        #expect(history.applyRetention() == atOnce)
        #expect(history.applyRetention(purgesTrash: true) == 1 - atOnce)
        history.close()
        #expect(try rig.texts() == ["kept"])
    }

    @Test func withOnlyRecentlyDeletedTheNumberIsWhatTheFirstPassTakes() throws {
        let rig = try Rig()
        try rig.older(
            [
                entry("kept", age: day), entry("past the term, in the trash", age: 100 * day),
                entry("long in the trash", age: 5 * day),
            ], trashed: [1: day, 2: 31 * day])
        var history = rig.opened()
        let notice = try #require(history.showExpiryNotice())
        #expect(notice.count == 1)
        rig.run(history, for: 7 * day - 1)
        history.close()
        rig.now = rig.now.addingTimeInterval(1)
        history = rig.opened()
        #expect(history.applyRetention() == notice.count, "what the line said goes at the first pass")
        history.close()
        #expect(try rig.texts() == ["kept", "long in the trash"])
    }

    @Test(arguments: [1, 2, 3, 5, 8] as [UInt64])
    func theCountIsWhatAPassDeletes(seed: UInt64) throws {
        var random = SystemLikeRandom(seed: seed)
        let rig = try Rig()
        let on = rig.opened()
        let database = try #require(on.store)
        for index in 0..<60 {
            let id = try database.insert(entry("\(index)", age: Double(random.next(100)) * day + Double(index)))
            if random.next(4) == 0 {
                _ = try database.trash(id: id, at: base.addingTimeInterval(-Double(random.next(60)) * day))
            }
        }
        let cutoff = base.addingTimeInterval(-Double(1 + random.next(90)) * day)
        let purge = base.addingTimeInterval(-30 * day)
        let maximum = 1 + random.next(40)
        let due = try database.dueCount(cutoff: cutoff, maximumCount: maximum, purgeCutoff: purge)
        var deleted = try database.applyRetention(cutoff: cutoff, maximumCount: maximum)
        deleted += try database.purgeTrashed(olderThan: purge)
        #expect(due == deleted, "seed \(seed)")
        on.close()
    }
}

private struct SystemLikeRandom {
    var seed: UInt64
    mutating func next(_ limit: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(limit))
    }
}

@MainActor
@Suite struct DictationHistoryNoticeTests {
    private final class Opened: Sendable {
        let count = Mutex(0)
    }

    private func start(
        _ opened: Opened, old: Int = 3
    ) async throws -> (DictationHarness, DictationPlugin, MemoryKeychain) {
        let keychain = MemoryKeychain()
        let harness = try DictationHarness(
            keychain: keychain, openSettings: { opened.count.withLock { $0 += 1 } })
        let settings = DictationSettings(harness.context.settings)
        let history = DictationHistory(
            directory: harness.context.storageDirectory, keychain: keychain, settings: settings,
            clock: ContinuousClock(), runsRetentionJob: false, logger: harness.context.logger)
        history.open()
        for index in 0..<old {
            var made = entry("made up \(index)", age: 0)
            made.createdAt = Date().addingTimeInterval(-40 * day - Double(index))
            _ = try #require(history.store).insert(made)
        }
        history.close()
        settings.setHistoryEnabled(false)
        harness.settings.setValue(nil, forKey: holdKey)
        let plugin = DictationPlugin(context: harness.context)
        try await plugin.activate()
        return (harness, plugin, keychain)
    }

    @Test func thePanelGetsOneLineWithTwoButtons() async throws {
        let (harness, plugin, _) = try await start(Opened())
        defer { harness.tearDown() }
        #expect(plugin.history.entryCount == 3)
        #expect(DictationSettings(harness.context.settings).expiryHold == .waiting, "not shown yet")
        let status = try #require(plugin.searchStatus.first)
        #expect(plugin.searchStatus.count == 1)
        #expect(status.id == DictationHistoryNotice.id)
        #expect(status.symbolName == "clock")
        #expect(status.style == .notice)
        let message = String(localized: status.message)
        let day = Date().addingTimeInterval(7 * 86_400).formatted(.dateTime.day().month(.wide))
        #expect(message == "Dictation history is off. On \(day) Lintel will delete 3 old entries.")
        #expect(status.actions.map { String(localized: $0.title) } == ["History Settings", "Got it"])
        #expect(!message.contains("made up"), "a number and a date only")
        await plugin.deactivate()
    }

    @Test(arguments: [DictationHistoryNotice.settingsActionID, DictationHistoryNotice.dismissActionID])
    func eitherButtonEndsTheLine(id: String) async throws {
        let opened = Opened()
        let (harness, plugin, _) = try await start(opened)
        defer { harness.tearDown() }
        let action = try #require(plugin.searchStatus.first?.actions.first { $0.id == id })
        guard case .run(let run) = action.kind else {
            Issue.record("the press has to reach the plugin")
            return
        }
        let changes = harness.changes.value
        run()
        #expect(plugin.searchStatus.isEmpty)
        #expect(harness.changes.value > changes, "an open panel reads its lines again")
        #expect(opened.count.withLock { $0 } == (id == DictationHistoryNotice.settingsActionID ? 1 : 0))
        #expect(plugin.history.entryCount == 3)
        await plugin.deactivate()
        try await plugin.activate()
        #expect(plugin.searchStatus.isEmpty)
        await plugin.deactivate()
    }

    @Test func aDictationThatIsOffStartsNothing() async throws {
        let (harness, plugin, _) = try await start(Opened())
        defer { harness.tearDown() }
        await plugin.deactivate()
        #expect(plugin.searchStatus.isEmpty)
        #expect(DictationSettings(harness.context.settings).expiryHold == .waiting)
    }

    @Test func theCatalogHoldsTheAgreedSentences() throws {
        var root = URL(filePath: #filePath)
        for _ in 0..<3 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let key = DictationHistoryNotice(count: 1, date: base).message.key
        let entry = try #require(strings[key] as? [String: Any], "\(key)")
        let localizations = try #require(entry["localizations"] as? [String: Any])

        func sentence(_ language: String, _ form: String) throws -> String {
            let localization = try #require(localizations[language] as? [String: Any])
            let unit = try #require(localization["stringUnit"] as? [String: Any])
            let substitutions = try #require(localization["substitutions"] as? [String: Any])
            let entries = try #require(substitutions["entries"] as? [String: Any])
            let variations = try #require(entries["variations"] as? [String: Any])
            let plural = try #require(variations["plural"] as? [String: Any])
            let variant = try #require(plural[form] as? [String: Any], "\(language) \(form)")
            let words = try #require((variant["stringUnit"] as? [String: Any])?["value"] as? String)
            return try #require(unit["value"] as? String).replacingOccurrences(of: "%#@entries@", with: words)
        }

        #expect(try sentence("en", "one") == "Dictation history is off. On %1$@ Lintel will delete %arg old entry.")
        #expect(try sentence("en", "other") == "Dictation history is off. On %1$@ Lintel will delete %arg old entries.")
        let polish = "Historia dyktowania jest wyłączona. %1$@ Lintel usunie %arg "
        #expect(try sentence("pl", "one") == polish + "stary wpis.")
        #expect(try sentence("pl", "few") == polish + "stare wpisy.")
        #expect(try sentence("pl", "many") == polish + "starych wpisów.")
        #expect(try sentence("pl", "other") == polish + "starego wpisu.")
    }
}

// The QA route that lets the seven days pass on a trial profile: the app's own rules decide, only stored dates move.
#if DEBUG
@MainActor
@Suite struct DictationHistoryQATests {
    private let goes: Set<String> = [
        "Invented dictation 1.", "Invented dictation 2.", "Invented, goes: past the term on the day.",
        "Invented, goes: deleted 31 days ago.",
    ]
    private let stays: Set<String> = [
        "Invented, stays: half a day within the term on the day.", "Invented, stays: fresh 1.",
        "Invented, stays: fresh 2.", "Invented, stays: deleted 10 days ago.",
    ]

    private func start(_ harness: DictationHarness, daysBack: Int = 0) -> DictationHistory {
        let settings = DictationSettings(harness.context.settings)
        if daysBack > 0 {
            harness.settings.setValue(.integer(daysBack), forKey: "plugins.dictation.qaExpiryDaysBack")
        }
        DictationHistoryQA.seed(context: harness.context, settings: settings)
        DictationHistoryQA.moveBack(context: harness.context, settings: settings)
        DictationHistoryQA.writeList(context: harness.context)
        let history = DictationHistory(
            directory: harness.context.storageDirectory, keychain: harness.context.keychain, settings: settings,
            clock: ContinuousClock(), runsRetentionJob: false, logger: harness.context.logger)
        history.open()
        return history
    }

    private func made(audio: Bool = true) throws -> DictationHarness {
        try DictationHarness(
            settings: [
                "plugins.dictation.qaExpiry": .integer(2), "plugins.dictation.qaExpiryKinds": .bool(true),
                "plugins.dictation.qaAudio": .bool(audio),
            ], keychain: MemoryKeychain())
    }

    /// The texts the last start found.
    private func listed(_ harness: DictationHarness) throws -> Set<String> {
        let file = harness.context.storageDirectory.appending(path: DictationHistoryQA.listName)
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        return Set(lines.filter { !$0.hasPrefix("others") }.map { String($0.split(separator: "\t")[1]) })
    }

    @Test(arguments: [[7], [6, 1], [3, 3, 1]])
    func whatWasAnnouncedGoesOnTheDayAndNothingElse(steps: [Int]) throws {
        let harness = try made()
        defer { harness.tearDown() }
        var history = start(harness)
        let notice = try #require(history.showExpiryNotice())
        #expect(notice.count == goes.count - 1)
        /// What the first pass takes, without the purge of Recently deleted.
        let goesAtOnce = goes.subtracting(["Invented, goes: deleted 31 days ago."])
        #expect(goesAtOnce.count == notice.count)
        for (index, days) in steps.enumerated() {
            history.close()
            history = start(harness, daysBack: days)
            var deleted = 0
            if index == steps.count - 1 {
                let before = try listed(harness)
                deleted = history.applyRetention()
                DictationHistoryQA.writeList(context: harness.context)
                #expect(try before.subtracting(listed(harness)) == goesAtOnce)
                #expect(deleted == notice.count, "what the line said goes at once")
            }
            deleted += history.applyRetention(purgesTrash: true)
            #expect(deleted == (index == steps.count - 1 ? goes.count : 0), "step \(index)")
        }
        #expect(history.showExpiryNotice() == nil)
        history.close()
        history = start(harness)
        #expect(history.applyRetention(purgesTrash: true) == 0, "a later start deletes nothing more")
        history.close()
        #expect(try listed(harness) == stays)
    }

    @Test func sixDaysDeleteNothingAndTheFlagCountsOnce() throws {
        let harness = try made()
        defer { harness.tearDown() }
        var history = start(harness)
        _ = history.showExpiryNotice()
        history.close()
        history = start(harness, daysBack: 6)
        #expect(history.applyRetention(purgesTrash: true) == 0)
        history.close()
        for _ in 0..<3 {
            history = start(harness)
            #expect(history.applyRetention(purgesTrash: true) == 0)
            history.close()
        }
        #expect(try listed(harness) == goes.union(stays))
    }

    @Test func beforeTheLineWasShownNothingMoves() throws {
        let harness = try made()
        defer { harness.tearDown() }
        start(harness).close()
        let history = start(harness, daysBack: 7)
        #expect(DictationSettings(harness.context.settings).expiryHold == .waiting)
        #expect(history.applyRetention(purgesTrash: true) == 0)
        history.close()
    }

    @Test func outsideAQARunNothingMoves() throws {
        let harness = try made(audio: false)
        defer { harness.tearDown() }
        var history = start(harness)
        _ = history.showExpiryNotice()
        history.close()
        history = start(harness, daysBack: 7)
        #expect(history.applyRetention(purgesTrash: true) == 0)
        history.close()
    }
}
#endif
