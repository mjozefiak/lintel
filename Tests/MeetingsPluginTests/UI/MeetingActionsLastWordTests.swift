import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// A "no" given while "Use Claude" of Settings looks at Claude's program is the last word: the check stores nothing and
/// nothing goes. The look ends only when the test says so, and the fake writer counts what it was sent.
@MainActor
@Suite("Meetings: a no while Use Claude is checking", .timeLimit(.minutes(10)))
struct MeetingActionsLastWordTests {
    nonisolated private static let writerKey = "plugins.meetings.actionsWriter"

    /// One "Actions" card of Settings whose look at Claude's program is held.
    private struct Card {
        let model: MeetingActionsSettingsModel
        let looking = CountLatch()
        let told = Shared(0)
        private let answer: LintelTestSupport.Latch

        @MainActor
        init(
            _ settings: MeetingsSettings, finds: ActionAssistantProblem? = nil,
            writerChanged: @escaping @MainActor () async -> Void = {}
        ) {
            let looking = looking
            let told = told
            let answer = LintelTestSupport.Latch()
            self.answer = answer
            model = MeetingActionsSettingsModel(
                settings: settings, notesProvider: { nil }, modelFile: { _ in nil },
                writerChanged: {
                    told.update { $0 += 1 }
                    await writerChanged()
                },
                assistantProblem: {
                    looking.increment()
                    await answer.wait()
                    return finds
                }, takeStep: { _ in })
        }

        /// "Use Claude" under the consent, up to the look at the program.
        @MainActor
        func useClaude() async -> Task<Void, Never>? {
            model.perform(.showClaudeConsent)
            let click = model.perform(.useClaude)
            await looking.wait(atLeast: 1)
            return click
        }

        func endLook() { answer.open() }
    }

    /// A meeting that waits for a writer, and the card whose choice would send it.
    private func waitingMeeting(
        declinedBefore: Bool = false
    ) async throws -> (rig: ActionsRig, card: Card, meeting: Int64) {
        var initial: [String: SettingValue] = ["plugins.meetings.notesEnabled": .bool(true)]
        if declinedBefore { initial["plugins.meetings.actionsWriterAsked"] = .bool(true) }
        let rig = try ActionsRig(settings: initial)
        await rig.service.start()
        let service = rig.service
        let card = Card(rig.settings) { await service.writerChanged() }
        let meeting = try await rig.meeting(provider: nil)
        service.notesStored(meeting, origin: .builtIn)
        await rig.settle()
        #expect(try rig.status(meeting) == .needsWriter)
        return (rig, card, meeting)
    }

    private func expectNothingChosen(_ rig: ActionsRig, _ card: Card) async {
        await rig.settle()
        #expect(rig.harness.settings.value(forKey: Self.writerKey) == nil)
        #expect(rig.detector.meetings.isEmpty, "nothing goes to Claude")
        #expect(card.told.get() == 0)
        #expect(!card.model.state.isChecking && card.model.state.choiceStep == .options)
        #expect(card.model.state.problem == nil)
    }

    @Test(
        "Not now on a meeting's tab voids the check, also after an earlier Not now", arguments: [false, true])
    func notNowOnTheTab(declinedBefore: Bool) async throws {
        let (rig, card, _) = try await waitingMeeting(declinedBefore: declinedBefore)
        let click = await card.useClaude()
        await rig.service.declineChoice()
        card.endLook()
        await click?.value
        await expectNothingChosen(rig, card)
    }

    @Test(
        "Not now on another card of Settings voids the check, also after an earlier Not now",
        arguments: [false, true])
    func notNowOnAnotherCard(declinedBefore: Bool) async throws {
        let (rig, card, _) = try await waitingMeeting(declinedBefore: declinedBefore)
        let click = await card.useClaude()
        await Card(rig.settings).model.perform(.notNow)?.value
        card.endLook()
        await click?.value
        await expectNothingChosen(rig, card)
    }

    @Test("after a no the card does not say what the check found")
    func theFindingIsDropped() async throws {
        let rig = try ActionsRig()
        let card = Card(rig.settings, finds: .notSignedIn)
        let click = await card.useClaude()
        rig.settings.declineActions()
        card.endLook()
        await click?.value
        await expectNothingChosen(rig, card)
    }

    @Test("switching the actions off voids the check, and switching them on again sends nothing")
    func theSwitch() async throws {
        let (rig, card, _) = try await waitingMeeting()
        let click = await card.useClaude()
        await card.model.perform(.setFindsActions(false))?.value
        card.endLook()
        await click?.value
        await card.model.perform(.setFindsActions(true))?.value
        await rig.settle()
        #expect(rig.harness.settings.value(forKey: Self.writerKey) == nil)
        #expect(rig.detector.meetings.isEmpty)
    }

    @Test("Erase Data during the check: the choice is not stored after it")
    func eraseData() async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        let card = Card(plugin.settings)
        let click = await card.useClaude()
        try await plugin.eraseData()
        card.endLook()
        await click?.value
        #expect(harness.settings.value(forKey: Self.writerKey) == nil)
        #expect(card.told.get() == 0)
        #expect(!card.model.state.isChecking && card.model.state.choiceStep == .options)
    }

    @Test("Use Claude after an earlier Not now sends the meeting that waits, once")
    func anEarlierNoIsNotThisOne() async throws {
        let (rig, card, meeting) = try await waitingMeeting()
        rig.settings.declineActions()
        let click = await card.useClaude()
        card.endLook()
        await click?.value
        await rig.settle()
        #expect(rig.settings.actionsWriterChoice == .claude)
        #expect(rig.detector.meetings == [meeting])
    }

    @Test("a check voided by a no leaves a later Use Claude alone")
    func aLaterClickStands() async throws {
        let rig = try ActionsRig()
        let first = LintelTestSupport.Latch()
        let second = LintelTestSupport.Latch()
        let looks = CountLatch()
        let card = MeetingActionsSettingsModel(
            settings: rig.settings, notesProvider: { nil }, modelFile: { _ in nil }, writerChanged: {},
            assistantProblem: {
                let latch = looks.increment() == 1 ? first : second
                await latch.wait()
                return nil
            }, takeStep: { _ in })
        card.perform(.showClaudeConsent)
        let voided = card.perform(.useClaude)
        await looks.wait(atLeast: 1)
        rig.settings.declineActions()
        card.perform(.back)
        card.perform(.showClaudeConsent)
        let later = card.perform(.useClaude)
        await looks.wait(atLeast: 2)
        first.open()
        await voided?.value
        #expect(card.state.isChecking && card.state.choiceStep == .claudeConsent)
        second.open()
        await later?.value
        #expect(rig.settings.actionsWriterChoice == .claude)
    }
}
