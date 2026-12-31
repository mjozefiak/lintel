import Foundation
import LintelKit
import LintelTestSupport
import Observation
import Testing

@testable import DictationPlugin

/// The counting of dictated words in the running plugin (spec `2026-12-23-start-screen`, "Numbers").
@MainActor
@Suite(.timeLimit(.minutes(5))) struct ActivityCountingTests {
    typealias Rig = DictationControllerTests.Rig

    /// Rings at every state the rig's HUD shows.
    private func watch(_ rig: Rig) -> ChangeBell {
        let bell = ChangeBell()
        rig.hud.onShow = { _ in bell.ring() }
        return bell
    }

    private func startRecording(_ rig: Rig, _ controller: DictationController, _ bell: ChangeBell) async {
        let before = rig.hud.states.count
        controller.menu()
        await bell.wait("the recording to start") {
            rig.hud.states.count > before && rig.hud.milestones.last == "recording"
        }
    }

    /// One whole dictation through a real controller with a scripted microphone and engine.
    private func record(_ rig: Rig, _ controller: DictationController, _ bell: ChangeBell) async {
        await startRecording(rig, controller, bell)
        controller.menu()
        await bell.wait("the dictation to end") { rig.hud.last?.hidesAfter != nil }
    }

    // MARK: The release flag

    @Test func withoutTheFlagADictationLeavesNoFileAndNoRows() async throws {
        let numbers = try NumbersRig(released: false)
        try await numbers.plugin.activate()
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        await record(rig, controller, watch(rig))
        let entry = try #require(rig.recorded.first)
        await numbers.dictate(entry)

        // The dictation was a real one: the history has it.
        #expect(await waitForObserved("the history saves the entry") { numbers.plugin.history.entryCount == 1 })
        #expect(numbers.plugin.numbers == nil)
        #expect(numbers.plugin.numbersModel == nil)
        #expect(numbers.plugin.activitySource == nil)
        _ = numbers.plugin.settingsPane()
        let sections = numbers.plugin.settingsSections()
        _ = sections.map { $0.makeView() }
        #expect(!sections.contains { $0.id == "dictation.numbers" })
        #expect(!numbers.hasFile)
        await numbers.tearDown()
    }

    @Test func withTheFlagSettingsHaveTheTwoRowsBesideTheHistory() async throws {
        let numbers = try NumbersRig()
        let section = try #require(numbers.plugin.settingsSections().first { $0.id == "dictation.numbers" })
        #expect(section.page == .dictation)
        #expect(section.group == .history)
        #expect(section.rows.map(\.id) == ["dictation.countsWords", "dictation.clearNumbers"])
        await numbers.tearDown()
    }

    /// Settings are drawn also while Dictation is off: that must not make the file.
    @Test func theRowsOfAPluginThatNeverRanOpenNoFile() async throws {
        let numbers = try NumbersRig()
        _ = numbers.plugin.settingsPane()
        _ = numbers.plugin.settingsSections().map { $0.makeView() }
        let model = try #require(numbers.plugin.numbersModel)
        #expect(model.countsWords)
        // Nothing is open, so the deletion cannot say it was done.
        await model.clear().value
        #expect(model.errorMessage != nil)
        #expect(numbers.plugin.activitySource == nil)
        #expect(!numbers.hasFile)
        await numbers.tearDown()
    }

    // MARK: What counts

    @Test func aDictationThatWasPastedCounts() async throws {
        let numbers = try NumbersRig()
        try await numbers.plugin.activate()
        await numbers.dictate(finishedNow("one two", durationMs: 1_000))
        await numbers.dictate(finishedNow("um", formatted: "Three four five."))
        #expect(try numbers.total() == 5)
        await numbers.tearDown()
    }

    @Test func silenceCancelAndPastingAgainCountNothing() async throws {
        let numbers = try NumbersRig()
        try await numbers.plugin.activate()
        let rig = try Rig()
        defer { rig.tearDown() }
        let controller = rig.controller()
        let bell = watch(rig)
        await record(rig, controller, bell)
        #expect(rig.recorded.count == 1)

        // Silence.
        rig.ranges = []
        await record(rig, controller, bell)
        #expect(rig.hud.milestones.last == "problem:nothingHeard")
        // Cancelled.
        await startRecording(rig, controller, bell)
        controller.cancel()
        #expect(!controller.isBusy)
        // Pasted again, from the history and as the raw text.
        await controller.pasteFromHistory("one two three", into: nil)
        let shown = rig.hud.states.count
        controller.pasteLastRaw()
        await bell.wait("the raw text to be pasted") { rig.hud.states.count > shown }
        #expect(rig.recorded.count == 1)

        for entry in rig.recorded { await numbers.dictate(entry) }
        // The one real dictation, "segment 1".
        #expect(try numbers.total() == 2)
        await numbers.tearDown()
    }

    @Test func aDictationThatEndsRightAfterTheStartIsCountedOnce() async throws {
        let authorizer = DictatesWhenAsked()
        let numbers = try NumbersRig(authorizer: authorizer)
        let plugin = numbers.plugin
        // Runs in the first wait of `activate()`: by then the numbers have to be open.
        authorizer.action.withLock { $0 = { plugin.controller?.historyRecorder(finishedNow()) } }
        try await plugin.activate()
        await plugin.numbers?.written()
        #expect(authorizer.action.withLock { $0 == nil }, "the dictation never ran")
        #expect(try numbers.total() == 3)
        await numbers.tearDown()
    }

    /// The history has entries, and no fill is asked for (`fillsNumbersFromHistory`): the numbers start at zero.
    @Test func withoutTheFillTheNumbersStartAtZeroThoughTheHistoryHasEntries() async throws {
        #expect(!DictationSettings.fillsNumbersFromHistory)
        let numbers = try NumbersRig()
        let earlier = DictationHistory(
            directory: numbers.folder, keychain: numbers.keychain, settings: numbers.settings,
            clock: ContinuousClock(), runsRetentionJob: false, logger: numbers.plugin.context.logger)
        earlier.open()
        try #require(earlier.store).insert(finishedNow(secondsAgo: 60))
        earlier.close()

        try await numbers.plugin.activate()
        await numbers.plugin.numbers?.written()
        #expect(numbers.plugin.history.entryCount == 1)
        #expect(try numbers.total() == 0)
        #expect(try activityFillMarker(inFolder: numbers.folder) == "skipped")
        await numbers.tearDown()
    }

    // MARK: The history switched off

    /// Owner decision 130 A: the numbers are counted with the history off too, and no text is kept.
    @Test func historyOffStillCountsAndKeepsNoText() async throws {
        let numbers = try NumbersRig(settings: ["plugins.dictation.historyEnabled": .bool(false)])
        try await numbers.plugin.activate()
        await numbers.dictate()
        #expect(numbers.plugin.numbersModel?.countsWords == true)
        #expect(numbers.plugin.activitySource != nil)
        #expect(try numbers.total() == 3)
        #expect(numbers.plugin.history.entryCount == 0)
        await numbers.tearDown()
    }

    @Test func switchingTheHistoryOffChangesNothingInTheCounting() async throws {
        let numbers = try NumbersRig()
        try await numbers.plugin.activate()
        await numbers.dictate()
        let history = HistorySettingsModel(settings: numbers.settings, history: numbers.plugin.history)

        history.isEnabled = false
        #expect(numbers.plugin.numbersModel?.countsWords == true)
        await numbers.dictate()
        #expect(try numbers.total() == 6)
        #expect(numbers.plugin.activitySource != nil)
        await numbers.tearDown()
    }

    /// One choice for both: counting the user switched off does not come back with the history's switch.
    @Test(arguments: [true, false])
    func countingSwitchedOffStaysOffWhateverTheHistoryDoes(historyOn: Bool) async throws {
        let numbers = try NumbersRig(settings: ["plugins.dictation.historyEnabled": .bool(historyOn)])
        try await numbers.plugin.activate()
        let model = try #require(numbers.plugin.numbersModel)
        let history = HistorySettingsModel(settings: numbers.settings, history: numbers.plugin.history)
        model.countsWords = false

        for isEnabled in [!historyOn, historyOn] {
            history.isEnabled = isEnabled
            #expect(!model.countsWords)
            await numbers.dictate()
            #expect(numbers.plugin.activitySource == nil)
        }
        #expect(try numbers.total() == 0)
        await numbers.tearDown()
    }

    /// The help under the switch says so: the numbers stay when the history goes, by age or by "Clear History".
    @Test func expiringAndClearingTheHistoryLeaveTheNumbers() async throws {
        let numbers = try NumbersRig()
        try await numbers.plugin.activate()
        await numbers.dictate(finishedNow(secondsAgo: 3 * 86_400))
        await numbers.dictate()
        #expect(await waitForObserved("the history saves both") { numbers.plugin.history.entryCount == 2 })
        let history = HistorySettingsModel(settings: numbers.settings, history: numbers.plugin.history)

        // Choosing a shorter time expires the older entry at once.
        history.retentionDays = 1
        #expect(numbers.plugin.history.entryCount == 1)
        #expect(try numbers.total() == 6)

        history.clear()
        #expect(history.errorMessage == nil)
        #expect(numbers.plugin.history.entryCount == 0)
        await numbers.plugin.numbers?.written()
        #expect(try storedWords(in: numbers.folder) == [3, 3])
        await numbers.tearDown()
    }

    // MARK: The switch

    @Test func theSwitchOffCountsNothingAndKeepsTheDays() async throws {
        let numbers = try NumbersRig()
        try await numbers.plugin.activate()
        await numbers.dictate()
        let model = try #require(numbers.plugin.numbersModel)

        model.countsWords = false
        #expect(numbers.plugin.activitySource == nil)
        await numbers.dictate()
        #expect(try numbers.total() == 3)
        #expect(
            numbers.harness.settings.value(forKey: "plugins.dictation.countsWords") == .bool(false))

        model.countsWords = true
        let source = try #require(numbers.plugin.activitySource)
        let today = CalendarDay(Date(), in: .current)
        let days = try await source.days(from: today.adding(days: -400), to: today.adding(days: 400))
        #expect(days.map(\.words) == [3])
        await numbers.tearDown()
    }

    @Test func clearRemovesTheDaysAlsoWhileCountingIsOff() async throws {
        let numbers = try NumbersRig()
        try await numbers.plugin.activate()
        await numbers.dictate()
        let model = try #require(numbers.plugin.numbersModel)
        model.countsWords = false
        await model.clear().value
        #expect(model.errorMessage == nil)
        #expect(try numbers.total() == 0)
        await numbers.tearDown()
    }

    /// Without an open store the days stay, and the pane says the numbers were not cleared.
    @Test func clearWithoutAnOpenStoreFailsAndKeepsTheDays() async throws {
        let numbers = try NumbersRig()
        try await numbers.plugin.activate()
        await numbers.dictate()
        let model = try #require(numbers.plugin.numbersModel)
        await numbers.plugin.deactivate()
        await model.clear().value
        #expect(model.errorMessage != nil)
        #expect(try numbers.total() == 3)
        await numbers.tearDown()
    }

    @Test func clearMakesNoFileWhereNothingWasCounted() async throws {
        let numbers = try NumbersRig(settings: ["plugins.dictation.countsWords": .bool(false)])
        try await numbers.plugin.activate()
        let model = try #require(numbers.plugin.numbersModel)
        await model.clear().value
        #expect(model.errorMessage == nil)
        #expect(!numbers.hasFile)
        await numbers.tearDown()
    }

    // MARK: The file's end

    @Test func closingWaitsForTheWritesOnTheirWay() async throws {
        let numbers = try NumbersRig()
        try await numbers.plugin.activate()
        let controller = try #require(numbers.plugin.controller)
        controller.historyRecorder(finishedNow())
        controller.historyRecorder(finishedNow())
        await numbers.plugin.numbers?.close()
        #expect(try numbers.total() == 6)
        await numbers.tearDown()
    }

    @Test func aStoreThatFailsDoesNotStopTheDictationOrTheHistory() async throws {
        let numbers = try NumbersRig()
        // A folder where the file belongs: it cannot be opened.
        try FileManager.default.createDirectory(
            at: numbers.folder.appending(path: DictationActivityStore.fileName), withIntermediateDirectories: true)
        try await numbers.plugin.activate()
        await numbers.dictate()
        #expect(await waitForObserved("the history saves the entry") { numbers.plugin.history.entryCount == 1 })
        let source = try #require(numbers.plugin.activitySource)
        let today = CalendarDay(Date(), in: .current)
        await #expect(throws: (any Error).self) { try await source.days(from: today, to: today) }
        await numbers.tearDown()
    }

    /// The host deletes the folder after `eraseData()`: the numbers' file is closed before anything there can fail.
    @Test func eraseClosesTheNumbersFirst() async throws {
        let numbers = try NumbersRig()
        try await numbers.plugin.activate()
        await numbers.dictate()
        let source = try #require(numbers.plugin.activitySource)
        numbers.keychain.state.withLock { $0.deleteError = .interactionNotAllowed }
        await #expect(throws: (any Error).self) { try await numbers.plugin.eraseData() }
        let today = CalendarDay(Date(), in: .current)
        await #expect(throws: DictationActivityError.closed) { try await source.days(from: today, to: today) }
        #expect(numbers.plugin.activitySource == nil)
        await numbers.tearDown()
    }
}
