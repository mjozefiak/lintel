import Foundation
import LintelKit
import Testing
import os

@testable import DictationPlugin

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 3_600
private let day: TimeInterval = 86_400
private let holdKey = "plugins.dictation.expiryHold"

// The seven days as `plugins.dictation.expiryHold` stores them.
private let waiting = #"{"state":"waiting"}"#
private let over = #"{"state":"over"}"#
/// The same with the mark that the line was shown, or that none is owed.
private let settledOver = #"{"settled":true,"state":"over"}"#
private func counting(served: TimeInterval, seen: Date, dismissed: Bool, settled: Bool = false) -> String {
    let mark = settled ? #""settled":true,"# : ""
    return
        #"{"dismissed":\#(dismissed),"seen":\#(seen.timeIntervalSince1970),"served":\#(served),\#(mark)"state":"counting"}"#
}

private func entry(_ text: String, age: TimeInterval) -> DictationEntry {
    DictationEntry(
        createdAt: start.addingTimeInterval(-age), durationMs: 1_000, rawText: text, formattedText: nil,
        formatMode: .raw, formatStatus: .none, detectedLanguages: "", speechModelID: "parakeet-ultra",
        formatterModel: nil, targetBundleID: nil, pasteResult: .pasted)
}

enum LineAnswer: CaseIterable, Sendable { case none, keep, delete }

/// A history folder as an earlier version leaves it: entries, the switch and the stored state of the seven days.
@MainActor
private final class Earlier {
    let directory: TemporaryDirectory
    let keychain = MemoryKeychain()
    let store = MemorySettingsStore()
    let settings: DictationSettings
    var now = start

    init() throws {
        directory = try TemporaryDirectory()
        settings = DictationSettings(PluginSettings(pluginID: "dictation", store: store))
    }

    func left(_ entries: [DictationEntry], on: Bool, hold: String?) throws {
        settings.setHistoryEnabled(true)
        let seeding = history()
        seeding.open()
        let database = try #require(seeding.store)
        for entry in entries { try database.insert(entry) }
        seeding.close()
        settings.setHistoryEnabled(on)
        store.setValue(hold.map(SettingValue.string), forKey: holdKey)
    }

    func history() -> DictationHistory {
        DictationHistory(
            directory: directory.url, keychain: keychain, settings: settings, clock: ContinuousClock(),
            now: { [self] in now }, runsRetentionJob: false,
            logger: Logger(subsystem: "com.lintelapp.tests", category: "dictation"))
    }

    /// A start of this build with the passes a running app makes, the one that purges Recently deleted included.
    func started() -> DictationHistory {
        let history = history()
        history.open()
        history.applyRetention()
        history.applyRetention(purgesTrash: true)
        return history
    }

    /// The clock goes on until `date` in steps a running Lintel would see, each followed by a full pass.
    func run(_ history: DictationHistory, until date: Date) {
        while now < date {
            now = min(now.addingTimeInterval(6 * hour), date)
            history.applyRetention(purgesTrash: true)
        }
    }
}

@MainActor
@Suite struct DictationHistoryUpdateTests {
    /// Neither the question nor the line: nothing goes, and the line comes first.
    @Test func aHistoryNobodyWasToldAboutLosesNothingAndGetsTheLine() throws {
        let earlier = try Earlier()
        try earlier.left([entry("old", age: 40 * day), entry("ancient", age: 400 * day)], on: false, hold: nil)
        let history = earlier.started()
        defer { history.close() }
        earlier.run(history, until: start.addingTimeInterval(30 * day))
        #expect(history.entryCount == 2)
        #expect(history.showExpiryNotice()?.count == 2)
    }

    @Test func aHistorySwitchedOffWhileItCouldNotBeReadGetsTheLine() throws {
        let earlier = try Earlier()
        try earlier.left([entry("old", age: 40 * day)], on: true, hold: over)
        earlier.keychain.state.withLock { $0.readError = .interactionNotAllowed }
        let unread = earlier.history()
        unread.open()
        let model = HistorySettingsModel(settings: earlier.settings, history: unread)
        model.isEnabled = false
        #expect(!model.asksAboutOldEntries, "nothing could be read, so nothing was asked")
        unread.close()
        earlier.keychain.state.withLock { $0.readError = nil }

        let history = earlier.started()
        defer { history.close() }
        #expect(history.entryCount == 1)
        #expect(history.showExpiryNotice()?.count == 1)
    }

    @Test(arguments: [false, true])
    func theCountedDaysAreReadWithoutAResetOrAStepAhead(dismissed: Bool) throws {
        let earlier = try Earlier()
        let seen = start.addingTimeInterval(-hour)
        try earlier.left(
            [entry("old", age: 40 * day), entry("fresh", age: day)], on: false,
            hold: counting(served: 3 * day, seen: seen, dismissed: dismissed, settled: dismissed))
        let history = earlier.started()
        defer { history.close() }
        let end = seen.addingTimeInterval(4 * day)
        #expect(history.showExpiryNotice()?.date == (dismissed ? nil : end), "the announced date stays")
        earlier.run(history, until: end.addingTimeInterval(-1))
        #expect(history.entryCount == 2)
        earlier.run(history, until: end)
        #expect(history.entryCount == 1)
    }

    @Test func whoAnsweredKeepLosesNothingByTheLimit() async throws {
        let earlier = try Earlier()
        try earlier.left(
            [entry("one", age: day), entry("two", age: 2 * day), entry("three", age: 3 * day)], on: true, hold: over)
        let history = earlier.started()
        let model = HistorySettingsModel(settings: earlier.settings, history: history)
        model.isEnabled = false
        await model.question?.value
        model.keepOldEntries()
        #expect(!model.limitApplies)
        model.maximumEntries = 1
        earlier.run(history, until: start.addingTimeInterval(day))
        history.close()

        let again = earlier.started()
        defer { again.close() }
        #expect(again.entryCount == 3)
    }

    /// The line an earlier version gave ("on … Lintel will delete N old entries") is read with the same date and
    /// number, and that is what goes, not before the date. Switched on and off again with "Keep Old Entries", the date
    /// stays, the line counts anew by the age alone, and again that is what goes. "Delete Old Entries" takes all at
    /// once and ends the line.
    @Test(arguments: LineAnswer.allCases)
    func whatTheLineSaysIsWhatGoes(answer: LineAnswer) async throws {
        let earlier = try Earlier()
        earlier.settings.setRetentionDays(30)
        earlier.settings.setMaximumEntries(2)
        let seen = start.addingTimeInterval(-hour)
        // By the date one entry is past the term and one more is over the number of two.
        try earlier.left(
            [
                entry("past", age: 27 * day), entry("surplus", age: 3 * day), entry("two", age: 2 * day),
                entry("one", age: day),
            ],
            on: false, hold: counting(served: 3 * day, seen: seen, dismissed: false))
        let history = earlier.started()
        defer { history.close() }
        let end = seen.addingTimeInterval(4 * day)
        #expect(history.showExpiryNotice() == DictationHistoryNotice(count: 2, date: end))

        var left = 2
        if answer != .none {
            let model = HistorySettingsModel(settings: earlier.settings, history: history)
            model.isEnabled = true
            model.isEnabled = false
            await model.question?.value
            try #require(model.asksAboutOldEntries)
            #expect(history.entryCount == 4)
            if answer == .keep {
                model.keepOldEntries()
                left = 3
                #expect(history.showExpiryNotice() == DictationHistoryNotice(count: 1, date: end))
            } else {
                model.deleteOldEntries()
                left = 0
                #expect(history.entryCount == 0)
                #expect(history.showExpiryNotice() == nil)
            }
        }
        earlier.run(history, until: end.addingTimeInterval(-1))
        #expect(history.entryCount == (answer == .delete ? 0 : 4))
        earlier.run(history, until: end)
        #expect(history.entryCount == left)
        #expect(history.showExpiryNotice() == nil)
    }

    /// The line was never shown and the history is switched on: the seven days start then, with no line. Switched off
    /// through the question with "Keep Old Entries" they go on, and then what is past the term goes, by the age alone.
    @Test func keptBeforeTheLineGoesByTheAgeAlone() async throws {
        let earlier = try Earlier()
        earlier.settings.setRetentionDays(30)
        earlier.settings.setMaximumEntries(1)
        try earlier.left(
            [entry("past", age: 40 * day), entry("two", age: 2 * day), entry("one", age: day)], on: false,
            hold: waiting)
        let history = earlier.started()
        defer { history.close() }
        #expect(history.entryCount == 3)
        let model = HistorySettingsModel(settings: earlier.settings, history: history)
        model.isEnabled = true
        #expect(history.entryCount == 3)
        model.isEnabled = false
        await model.question?.value
        model.keepOldEntries()
        #expect(history.showExpiryNotice() == nil)
        let end = start.addingTimeInterval(7 * day)
        earlier.run(history, until: end.addingTimeInterval(-1))
        #expect(history.entryCount == 3)
        earlier.run(history, until: end)
        #expect(history.entryCount == 2)
    }

    /// Every state the earlier version can leave, with the history on and off: the first start deletes nothing
    /// whose date has not come.
    @Test(arguments: [false, true], [0, 1, 2, 3])
    func theFirstStartDeletesNothingBeforeItsDate(on: Bool, state: Int) throws {
        let earlier = try Earlier()
        let counted = counting(served: 6 * day, seen: start.addingTimeInterval(-hour), dismissed: false)
        let hold = [nil, waiting, counted, over][state]
        // Under `over` the term is the date; under every other state nothing goes yet, past the term or not.
        var entries = [entry("within", age: 29 * day), entry("fresh", age: day)]
        if hold != over, !(on && hold == nil) { entries.append(entry("past", age: 40 * day)) }
        try earlier.left(entries, on: on, hold: hold)
        let history = earlier.started()
        defer { history.close() }
        // Switched on, `waiting` becomes the count of seven days; off, it stays.
        #expect(history.entryCount == entries.count)
    }

    /// Stored as `over`, marked, with the history off and no answer: the dates are the ones it had before.
    @Test func aStoredOverWithTheHistoryOffKeepsTheSameDates() throws {
        let earlier = try Earlier()
        try earlier.left([entry("tomorrow", age: 29 * day), entry("fresh", age: day)], on: false, hold: settledOver)
        let history = earlier.started()
        defer { history.close() }
        #expect(history.showExpiryNotice() == nil)
        let date = start.addingTimeInterval(day)
        earlier.run(history, until: date)
        #expect(history.entryCount == 2)
        earlier.run(history, until: date.addingTimeInterval(1))
        #expect(history.entryCount == 1)
    }

    /// A stored value that does not say the line was shown, with the history off and no answer: the line comes
    /// first, with seven days of its own, so nothing goes on the date the value would have given.
    @Test(arguments: [false, true])
    func withoutTheMarkOfAShowingTheLineComesFirst(wasCounting: Bool) throws {
        let earlier = try Earlier()
        let hold =
            wasCounting
            ? counting(served: 3 * day, seen: start.addingTimeInterval(-hour), dismissed: true) : over
        try earlier.left([entry("old", age: 40 * day), entry("fresh", age: day)], on: false, hold: hold)
        let history = earlier.started()
        defer { history.close() }
        let end = start.addingTimeInterval(7 * day)
        #expect(history.showExpiryNotice() == DictationHistoryNotice(count: 1, date: end))
        earlier.run(history, until: end.addingTimeInterval(-1))
        #expect(history.entryCount == 2)
        earlier.run(history, until: end)
        #expect(history.entryCount == 1)
    }

    /// Switched on again in the earlier version after 35 days, which began the seven days; this build starts the
    /// next day. Switching it off once more, with "Keep Old Entries", moves no date.
    @Test(arguments: [false, true])
    func switchedOnAgainBeforeTheUpdateTheSevenDaysGoOn(keptOffAgain: Bool) throws {
        let earlier = try Earlier()
        let switched = start.addingTimeInterval(-day)
        try earlier.left(
            (0..<25).map { entry("entry \($0)", age: day + 35 * day + Double($0)) }, on: true,
            hold: counting(served: 0, seen: switched, dismissed: true))
        let history = earlier.started()
        defer { history.close() }
        #expect(history.entryCount == 25)
        if keptOffAgain {
            HistorySettingsModel(settings: earlier.settings, history: history).keepOldEntries()
        }
        let end = switched.addingTimeInterval(7 * day)
        earlier.run(history, until: end.addingTimeInterval(-1))
        #expect(history.entryCount == 25)
        earlier.run(history, until: end)
        #expect(history.entryCount == 0)
    }
}
