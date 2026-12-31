import AppKit
import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import MeetingsPlugin

private let startsWithTheNotice =
    "Claude writes your notes, so it will look for actions in new meetings too. It starts once the “New” message "
    + "appears on Start or above the notes list. The transcript of each new meeting then goes to Anthropic once more. "
    + "If you don’t want this, click “Not now”."
private let onlyAfterYouAgree = "Claude starts looking only after you agree. You see what is sent first."
private let notesStayHere = " Your notes are still written on this Mac."
private let onlyClaudeCanFindThem = "Only Claude can find them, once you choose it for actions."
private let chooseHow = "Choose how Lintel finds them."

/// The "Actions" card of Settings while Claude writes the notes and the information that it finds actions too was
/// never on screen: it says so, gives way to the information, and "Not now" stops it whatever the card still shows.
@MainActor @Suite("Actions: the card and the information about Claude", .timeLimit(.minutes(10)))
struct ActionsCardNoticeTests {
    /// The switch of the actions model on this Mac is on by the owner's decision of 2026-12-29 despite the failed bar
    /// of that day's measurement. Turning it off changes this test together with
    /// `ActionsWriterPolicy.isMacModelReleased`.
    @Test func theModelOnThisMacIsReleased() {
        #expect(ActionsWriterPolicy.isMacModelReleased == true)
    }

    // MARK: Which state says it

    @Test("the card says the search will start only for notes by Claude, a choice without the words and no strip yet")
    func thisStateAndNoOther() async throws {
        let rig = try ActionsCardRig(macModelReleased: false)
        await rig.model.refresh()
        let store = rig.harness.context.settings
        func put(_ key: String, _ value: SettingValue?) {
            switch value {
            case .bool(let value): store.set(value, for: key)
            case .string(let value): store.set(value, for: key)
            default: store.removeValue(for: key)
            }
        }
        let writers: [(String?, String?)] = [
            (nil, nil), ("claude", nil), ("thisMac", nil), ("server", "http://example.com:11434"),
        ]
        var said = 0
        var seen = 0
        for claudeForNotes in [false, true] {
            for covers in [false, true] {
                for notice in [String?.none, "shown", "dismissed"] {
                    for (writer, server) in writers {
                        for asked in [false, true] {
                            for notesEnabled in [false, true] {
                                put("notesProvider", claudeForNotes ? .string("claude-code") : nil)
                                put("notesProviderModel", claudeForNotes ? .string("sonnet") : nil)
                                put("notesProviderCoversActions", covers ? .bool(true) : nil)
                                put("actionsNotice", notice.map(SettingValue.string))
                                put("actionsWriter", writer.map(SettingValue.string))
                                put("actionsServerURL", server.map(SettingValue.string))
                                put("actionsWriterAsked", asked ? .bool(true) : nil)
                                put("notesEnabled", .bool(notesEnabled))
                                let state = rig.model.state
                                let expected =
                                    claudeForNotes && !covers && notice == nil && writer == nil && !asked
                                #expect((state.choiceBody == startsWithTheNotice) == expected, "\(state)")
                                if expected {
                                    #expect(state.writer == nil && !state.saidNotNow)
                                    #expect(state.choiceTitle == "Only Claude can find actions")
                                    said += 1
                                }
                                seen += 1
                            }
                        }
                    }
                }
            }
        }
        #expect(seen == 2 * 2 * 3 * 4 * 2 * 2)
        #expect(said == 2, "with the notes on and off")
    }

    /// The choice of Claude is from before the actions (`true`), or the actions were switched on after it.
    private func rig(
        earlier: Bool, holdsActions: LintelTestSupport.Latch? = nil, holdsChecks: LintelTestSupport.Latch? = nil
    )
        async throws -> FollowRig
    {
        // A Mac without the memory of the model, where Claude is the only one to choose.
        if earlier {
            return try await FollowRig(holdsActions: holdsActions, holdsChecks: holdsChecks, memory: 16 << 30)
        }
        let rig = try await FollowRig(
            ["plugins.meetings.notesEnabled": .bool(true), ActionsCardRig.enabledKey: .bool(false)],
            holdsActions: holdsActions, holdsChecks: holdsChecks, memory: 16 << 30)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        let card = try #require(rig.plugin.actionsSettings)
        await card.perform(.setFindsActions(true))?.value
        await rig.settle()
        return rig
    }

    private func pane(_ rig: FollowRig) async throws -> (card: MeetingActionsSettingsModel, pane: OpenPane) {
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()
        let pane = OpenPane(
            MeetingsPaneContent(model: rig.plugin.ui.model, recorder: nil, isActive: false, actions: card))
        return (card, pane)
    }

    @Test(arguments: [true, false])
    func theCardSaysWhenTheSearchStarts(earlier: Bool) async throws {
        let rig = try await rig(earlier: earlier)
        let (card, pane) = try await pane(rig)
        defer { pane.close() }
        #expect(card.state.choiceBody == startsWithTheNotice)
        let texts = pane.texts()
        #expect(texts.contains("Only Claude can find actions"), "\(texts)")
        #expect(texts.contains(startsWithTheNotice), "\(texts)")
        #expect(texts.contains("Not now") && texts.contains("Use Claude…"), "\(texts)")
        await rig.stop()
    }

    // MARK: The open card follows

    /// Settings stay open on the card while the strip is drawn in another window or on another page.
    @Test(arguments: [true, false])
    func anOpenCardGivesWayToTheWriterRowWhenTheStripIsShown(earlier: Bool) async throws {
        let rig = try await rig(earlier: earlier)
        let (card, pane) = try await pane(rig)
        defer { pane.close() }
        #expect(pane.texts().contains("Only Claude can find actions"))

        await rig.showNotice()
        pane.turn()

        let texts = pane.texts()
        #expect(card.state.writer == .claudeForNotes)
        #expect(!texts.contains("Only Claude can find actions"), "the open card still says it: \(texts)")
        #expect(!texts.contains(startsWithTheNotice), "\(texts)")
        #expect(!texts.contains("Not now"), "\(texts)")
        #expect(texts.contains("Actions are found by"), "\(texts)")
        await rig.stop()
    }

    @Test("an open card follows the switch of the notes: they are named only while this Mac writes them")
    func theNotesOfThisMacAreNamedOnlyWhileTheyAreWritten() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly, memory: 16 << 30)
        let (card, pane) = try await pane(rig)
        defer { pane.close() }
        #expect(pane.texts().contains(onlyAfterYouAgree + notesStayHere), "\(pane.texts())")
        let key = try rig.key(rig.neverSearched())
        #expect(
            await rig.source.onlyAssistant(for: key)
                == ActionOnlyAssistant(notesOnThisMac: true, memoryNeeded: 48))

        rig.plugin.ui.model.notes.enabled = false
        pane.turn()

        #expect(card.state.choiceBody == onlyAfterYouAgree)
        #expect(pane.texts().contains(onlyAfterYouAgree), "\(pane.texts())")
        #expect(!pane.texts().contains(onlyAfterYouAgree + notesStayHere), "\(pane.texts())")
        #expect(
            await rig.source.onlyAssistant(for: key)
                == ActionOnlyAssistant(notesOnThisMac: false, memoryNeeded: 48))
        await rig.stop()
    }

    @Test("with the model on this Mac, the words over its choice name no notes while none are written")
    func theWordsOfTheReleasedModelWithNotesOff() async throws {
        let on = try ActionsCardRig(["plugins.meetings.notesEnabled": .bool(true)], macModelReleased: true)
        await on.model.refresh()
        #expect(on.model.state.choiceBody == "Choose how Lintel finds actions." + notesStayHere)

        let off = try ActionsCardRig(["plugins.meetings.notesEnabled": .bool(false)], macModelReleased: true)
        await off.model.refresh()
        #expect(off.model.state.choiceBody == chooseHow)
    }

    // MARK: After "Not now"

    private func paused(_ released: Bool) async throws -> [String] {
        let rig = try ActionsCardRig([ActionsCardRig.askedKey: .bool(true)], macModelReleased: released)
        await rig.model.refresh()
        return texts(of: rig.model)
    }

    /// What the card says and offers as it is now.
    private func texts(of card: MeetingActionsSettingsModel) -> [String] {
        let pane = OpenPane(SettingsPane { MeetingActionsSection(actions: card.card) })
        defer { pane.close() }
        return pane.texts()
    }

    @Test("after Not now, with no model on this Mac, only Claude and Change… are named")
    func thePausedBar() async throws {
        let off = try await paused(false)
        #expect(off.contains("Actions are paused") && off.contains(onlyClaudeCanFindThem), "\(off)")
        #expect(off.contains("Change…") && !off.contains("Choose…") && !off.contains(chooseHow), "\(off)")

        let on = try await paused(true)
        #expect(on.contains(chooseHow) && on.contains("Choose…"), "\(on)")
        #expect(!on.contains(onlyClaudeCanFindThem) && !on.contains("Change…"), "\(on)")
    }

    /// What every click of "Not now" has to leave: nothing goes, for the next meetings, after a restart and with the
    /// information drawn later.
    private func expectNothingGoes(
        _ rig: FollowRig, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let runs = rig.actionRuns
        await rig.showNotice()
        let first = try await rig.meeting()
        rig.plugin.notes.regenerate(first)
        await rig.settle()
        rig.provider.chooseModel("opus")
        await rig.settle()
        try await rig.restart()
        await rig.showNotice()
        try await rig.meeting()
        #expect(rig.actionRuns == runs, sourceLocation: sourceLocation)
        #expect(await rig.source.searchNotice() == nil, sourceLocation: sourceLocation)
    }

    /// The card was drawn before the strip was shown elsewhere and is clicked after that.
    @Test(arguments: [true, false])
    func notNowOnTheCardThatStayedStopsAsBeforeTheStrip(earlier: Bool) async throws {
        let rig = try await rig(earlier: earlier)
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()
        #expect(card.state.writer == nil)
        await rig.showNotice()
        #expect(rig.stored("notesProviderCoversActions") && rig.stored("actionsNotice"))

        await card.perform(.notNow)?.value
        await rig.settle()

        // As if it had been clicked before the strip: the switch stays on and the showing is taken back.
        #expect(!rig.stored("notesProviderCoversActions") && !rig.stored("actionsNotice"))
        #expect(card.state.findsActions && card.state.saidNotNow && card.state.writer == nil)
        #expect(!rig.sentence.contains("actions"), "\(rig.sentence)")
        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    @Test("Not now on the card also after the strip was closed with its ✕")
    func notNowAfterTheStripWasClosed() async throws {
        let rig = try await rig(earlier: true)
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()
        await rig.showNotice()
        await rig.source.dismissSearchNotice()

        await card.perform(.notNow)?.value
        await rig.settle()

        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    @Test("Not now stops a search that waits for its turn, and the one before it that has sent nothing yet")
    func notNowStopsASearchThatWaitsForItsTurn() async throws {
        let check = LintelTestSupport.Latch()
        let rig = try await rig(earlier: true, holdsChecks: check)
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()
        await rig.source.searchNoticeWasShown()
        let first = try rig.record()
        let second = try rig.record()
        #expect(
            await waitFor("the first at its check, the second behind it") {
                rig.looks.get() == 1 && !rig.plugin.notes.isBusy
                    && (try? rig.store.notesStatus(of: second)) == .ok
            })
        #expect(rig.actionRuns == 0)

        await card.perform(.notNow)?.value
        check.open()
        await rig.settle()

        #expect(rig.actionRuns == 0)
        #expect(try rig.store.actionsStatus(of: first) == .needsWriter)
        #expect(try rig.store.actionsStatus(of: second) == .needsWriter)
        try await expectNothingGoes(rig)
        await rig.stop()
    }

    @Test("Not now stops a search that already runs")
    func notNowStopsARunningSearch() async throws {
        let answer = LintelTestSupport.Latch()
        let rig = try await rig(earlier: true, holdsActions: answer)
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()
        await rig.source.searchNoticeWasShown()
        let id = try rig.record()
        #expect(await waitFor("Claude looks") { rig.actionRuns == 1 })

        await card.perform(.notNow)?.value
        #expect(await rig.interrupted.wait(), "the program is stopped")
        await rig.settle()

        #expect(try rig.store.actionsStatus(of: id) == .needsWriter)
        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    /// The choice of Claude for the actions is taken back; the switch stays.
    @Test("Not now takes back a choice of Claude for the actions made elsewhere and leaves the switch on")
    func notNowWithClaudeChosenForActionsElsewhere() async throws {
        let rig = try await rig(earlier: true)
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()
        MeetingsSettings(rig.harness.context.settings).setActionsWriterChoice(.claude)
        await rig.plugin.actions.writerChanged()
        await rig.settle()

        await card.perform(.notNow)?.value
        await rig.settle()

        #expect(card.state.findsActions && card.state.saidNotNow && card.state.writer == nil)
        #expect(!rig.stored("actionsWriter") && rig.stored("notesProvider"))
        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    @Test("Not now holds where Claude was chosen again for the notes under words naming actions; the switch stays on")
    func notNowWithANewChoiceOfClaudeForTheNotes() async throws {
        let rig = try await rig(earlier: true)
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()
        rig.provider.useLocal()
        await rig.settle()
        rig.provider.choose(.claudeCode)
        await rig.settle()
        #expect(rig.stored("notesProviderCoversActions") && !rig.stored("actionsNotice"))
        #expect(card.state.writer == .claudeForNotes)

        await card.perform(.notNow)?.value
        await rig.settle()

        #expect(card.state.findsActions && card.state.saidNotNow && card.state.writer == nil)
        expectNotesOnly(rig)
        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    // MARK: A model of the notes chosen after "Not now"

    /// Neither the sentence under the choice of the notes' model nor its list names the actions.
    private func expectNotesOnly(_ rig: FollowRig, sourceLocation: SourceLocation = #_sourceLocation) {
        let actions = rig.plugin.actions.notesChoiceActions
        #expect(!actions.listsWhatActionsSend && !actions.noticeNamesActions, sourceLocation: sourceLocation)
        #expect(!rig.sentence.contains("actions"), "\(rig.sentence)", sourceLocation: sourceLocation)
    }

    /// How the user came to "Not now".
    enum Before: CaseIterable { case notesOnThisMac, claudeBeforeTheStrip, claudeAfterTheStrip }

    @Test(arguments: Before.allCases)
    func notNowHoldsWhenClaudeIsChosenForTheNotesLater(before: Before) async throws {
        let rig = try await before == .notesOnThisMac ? FollowRig(FollowRig.notesOnly) : FollowRig()
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()
        if before == .claudeAfterTheStrip { await rig.showNotice() }
        await card.perform(.notNow)?.value
        await rig.settle()
        if before != .notesOnThisMac {
            rig.provider.useLocal()
            await rig.settle()
        }
        expectNotesOnly(rig)

        rig.provider.choose(.claudeCode)
        await rig.settle()

        expectNotesOnly(rig)
        #expect(!rig.stored("notesProviderCoversActions"))
        #expect(card.state.findsActions && card.state.saidNotNow && card.state.writer == nil)
        let old = try rig.neverSearched()
        #expect(try await rig.plugin.actions.findFirstActions(old, with: .anthropic) == false)
        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    @Test("without Not now a new choice of Claude for the notes names the actions and searches, as before")
    func aNewChoiceWithoutNotNowSearches() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        #expect(rig.plugin.actions.notesChoiceActions.listsWhatActionsSend)

        rig.provider.choose(.claudeCode)
        await rig.settle()

        #expect(rig.plugin.actions.notesChoiceActions.noticeNamesActions)
        #expect(rig.stored("notesProviderCoversActions"))
        try await rig.meeting()
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    /// "Not now" and the consent of the notes' choice stored side by side, as before this rule; with the switch off
    /// where that "Not now" left it so, and then switched on by the user.
    @Test(arguments: [true, false])
    func notNowHoldsOverWhatWasStoredEarlier(switchedOff: Bool) async throws {
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.notesProviderCoversActions"] = .bool(true)
        settings[ActionsCardRig.askedKey] = .bool(true)
        if switchedOff { settings[ActionsCardRig.enabledKey] = .bool(false) }
        let rig = try await FollowRig(settings)
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()
        if switchedOff {
            await card.perform(.setFindsActions(true))?.value
            await rig.settle()
        }

        #expect(card.state.findsActions && card.state.saidNotNow && card.state.writer == nil)
        expectNotesOnly(rig)
        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    /// "Not now", then Claude is chosen for the actions on the card.
    private func chosenForActionsAfterNotNow(_ rig: FollowRig) async -> MeetingActionsSettingsModel {
        // The rig's own card: its look at Claude's program finds it usable.
        let card = await rig.card()
        await card.perform(.notNow)?.value
        await rig.settle()
        card.perform(.choose)
        card.perform(.showClaudeConsent)
        await card.perform(.useClaude)?.value
        await rig.settle()
        return card
    }

    @Test("after Not now a choice of Claude for the actions searches, and Stop Using Claude ends it")
    func onlyAChoiceForTheActionsSearchesAfterNotNow() async throws {
        let rig = try await FollowRig()
        let card = await chosenForActionsAfterNotNow(rig)
        try await rig.meeting()
        #expect(rig.actionRuns == 1)

        // The notes' choice made anew: Claude does look, so the notice says so before and after the click.
        rig.provider.useLocal()
        await rig.settle()
        #expect(rig.plugin.actions.notesChoiceActions.noticeNamesActions)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        #expect(rig.plugin.actions.notesChoiceActions.noticeNamesActions)
        #expect(rig.sentence.contains("actions"), "\(rig.sentence)")

        // Stop Using Claude is offered while this Mac writes the notes; a later choice of them brings nothing back.
        rig.provider.useLocal()
        await rig.settle()
        #expect(card.state.offersStoppingClaude)
        await card.perform(.stopUsingClaude)?.value
        await rig.settle()
        rig.provider.choose(.claudeCode)
        await rig.settle()
        #expect(card.state.writer == nil)
        expectNotesOnly(rig)
        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    @Test("after Not now, Stop Using Claude is offered while Claude writes the notes too, and nothing more goes")
    func stopUsingClaudeAfterNotNowWhileClaudeWritesTheNotes() async throws {
        let rig = try await FollowRig()
        let card = await chosenForActionsAfterNotNow(rig)
        #expect(card.state.writer == .claude && !card.state.notesOnThisMac)
        #expect(texts(of: card).contains("Change…"), "\(texts(of: card))")
        card.perform(.change)
        #expect(texts(of: card).contains("Stop Using Claude"), "\(texts(of: card))")

        await card.perform(.stopUsingClaude)?.value
        await rig.settle()

        #expect(card.state.writer == nil && card.state.saidNotNow && card.state.findsActions)
        expectNotesOnly(rig)
        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    @Test("without Not now there is no Stop Using Claude while Claude writes the notes, as before")
    func noStopUsingClaudeWithoutNotNow() async throws {
        let rig = try await FollowRig()
        let card = await rig.card()
        card.perform(.showClaudeConsent)
        await card.perform(.useClaude)?.value
        await rig.settle()

        #expect(card.state.writer == .claude && !card.state.notesOnThisMac && !card.state.saidNotNow)
        #expect(!card.state.offersStoppingClaude && !card.state.offersAChange)
        await rig.stop()
    }

    @Test("with Claude chosen for the actions the notice at the notes' model names them, before the click too")
    func theNoticeNamesActionsClaudeAlreadyFinds() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        let card = await rig.card()
        card.perform(.showClaudeConsent)
        await card.perform(.useClaude)?.value
        await rig.settle()

        #expect(rig.plugin.actions.notesChoiceActions.noticeNamesActions)
        #expect(rig.sentence.contains("actions"), "\(rig.sentence)")
        await rig.stop()
    }

    @Test("with the switch off nothing is searched, also with Claude chosen for the actions after Not now")
    func theSwitchOffStopsAChoiceForTheActions() async throws {
        let rig = try await FollowRig()
        let card = await chosenForActionsAfterNotNow(rig)
        await card.perform(.setFindsActions(false))?.value
        await rig.settle()

        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    // MARK: "Not now" on a meeting's tab that stayed on screen

    /// What changed in Settings after the tab drew its offer.
    enum Since: CaseIterable {
        case nothing, claudeForNotes, claudeForActions, both

        var notesByClaude: Bool { self == .claudeForNotes || self == .both }
    }

    @Test(arguments: Since.allCases)
    func notNowOnAStaleTabIsTheLastWord(since: Since) async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        try await rig.meetingWithNotesFromThisMac()
        let id = try rig.neverSearched()
        try rig.store.write {
            try $0.execute(
                sql: """
                    UPDATE meeting SET actions_status = 'needsWriter', notes_provider = NULL, \
                    notes_provider_model = NULL WHERE id = ?
                    """, arguments: [id])
        }
        let key = try rig.key(id)
        #expect(await rig.source.choiceOffer(for: key) == .anthropic)

        // The rig's own card: its look at Claude's program finds it usable.
        if since == .claudeForActions || since == .both {
            let card = await rig.card()
            card.perform(.showClaudeConsent)
            await card.perform(.useClaude)?.value
            #expect(rig.stored("actionsWriter"))
        }
        if since.notesByClaude { rig.provider.choose(.claudeCode) }
        await rig.settle()
        let before = rig.actionRuns

        await rig.source.declineAssistantChoice(for: key)
        await rig.settle()

        let settings = MeetingsSettings(rig.harness.context.settings)
        #expect(settings.actionsWriterAsked && settings.actionsWriterChoice == .none)
        #expect(settings.actionsEnabled, "Not now leaves the switch")
        #expect(await rig.source.choiceOffer(for: key) == nil, "the tab shows the state after the click")
        #expect(rig.stored("notesProvider") == since.notesByClaude, "the model of the notes stays")

        if since.notesByClaude {
            try await rig.meeting()
        } else {
            try await rig.meetingWithNotesFromThisMac()
        }
        try await rig.restart()
        if since.notesByClaude {
            try await rig.meeting()
        } else {
            try await rig.meetingWithNotesFromThisMac()
        }
        #expect(rig.actionRuns == before)
        await rig.stop()
    }

    @Test("the tab is told of a choice made in Settings, so it draws it without a click")
    func theTabHearsOfTheChoicesOfSettings() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        try await rig.meetingWithNotesFromThisMac()
        // The rig's own card: its look at Claude's program finds it usable.
        let card = await rig.card()

        func isTold(_ what: String, sourceLocation: SourceLocation = #_sourceLocation, _ change: () async -> Void)
            async
        {
            let heard = LintelTestSupport.CountLatch()
            let changes = rig.source.changes()
            let listening = Task { for await _ in changes { heard.increment() } }
            defer { listening.cancel() }
            await change()
            #expect(await heard.wait(atLeast: 1), "\(what)", sourceLocation: sourceLocation)
            await rig.settle()
        }
        await isTold("Claude for the notes") { rig.provider.choose(.claudeCode) }
        await isTold("the notes back on this Mac") { rig.provider.useLocal() }
        await isTold("Claude for the actions") {
            card.perform(.showClaudeConsent)
            await card.perform(.useClaude)?.value
        }
        await isTold("Stop Using Claude") { await card.perform(.stopUsingClaude)?.value }
        await isTold("the switch off") { await card.perform(.setFindsActions(false))?.value }
        await isTold("the switch on") { await card.perform(.setFindsActions(true))?.value }
        await isTold("Not now on the card") { await card.perform(.notNow)?.value }
        await rig.stop()
    }

    @Test("Not now with nobody named leaves the switch on")
    func notNowBeforeTheStripLeavesTheSwitch() async throws {
        let rig = try await rig(earlier: true)
        let card = try #require(rig.plugin.actionsSettings)
        await card.refresh()

        await card.perform(.notNow)?.value
        await rig.settle()

        #expect(card.state.findsActions && card.state.saidNotNow)
        try await expectNothingGoes(rig)
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }
}

/// A view kept open in a window that is never on screen, read the way VoiceOver does it.
@MainActor
private final class OpenPane {
    private let window: NSWindow
    private let host: NSHostingView<AnyView>

    init(_ view: some View) {
        _ = NSApplication.shared
        // Tall enough for the whole pane: a row outside the window is not built.
        let size = NSSize(width: 700, height: 4_000)
        host = NSHostingView(rootView: AnyView(view))
        window = OffScreenWindow(
            contentRect: NSRect(origin: OffScreen.origin, size: size), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        Self.assistive(true)
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
    }

    func close() {
        window.contentView = nil
        window.close()
        Self.assistive(false)
    }

    /// Lets the view hear of a change and draw it.
    func turn() {
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            host.layoutSubtreeIfNeeded()
        }
    }

    func texts() -> [String] {
        host.layoutSubtreeIfNeeded()
        return names(below: host)
    }

    private static func assistive(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }

    // SwiftUI's own nodes answer these without declaring `NSAccessibilityProtocol`, so they are asked by name.
    private func ask(_ object: NSObject, _ method: String) -> Any? {
        let selector = NSSelectorFromString(method)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private func names(below object: NSObject) -> [String] {
        let own = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
            .compactMap { ask(object, $0) as? String }
        let children = ask(object, "accessibilityChildren") as? [Any] ?? []
        return own.filter { !$0.isEmpty } + children.compactMap { $0 as? NSObject }.flatMap { names(below: $0) }
    }
}
