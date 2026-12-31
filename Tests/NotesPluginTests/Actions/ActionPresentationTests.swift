#if DEBUG
import AppKit
import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// What a card, the tab and the inbox say and offer for each state. No view is drawn here.
@MainActor
struct ActionPresentationTests {
    private func presentation(
        _ item: ActionItem, _ context: ActionCardContext = ActionsFixtures.context("Jira")
    ) -> ActionCardPresentation {
        ActionCardPresentation(item, context)
    }

    private func buttons(_ presentation: ActionCardPresentation) -> [ActionButton.ID] {
        presentation.buttons.map(\.id)
    }

    @Test("a question about a taken back promise or a condition shows its words, or only the way to them")
    func theSecondQuote() {
        var context = ActionsFixtures.mailContext()
        context.conditionUnconfirmed = true
        var shown = presentation(ActionsFixtures.mail(), context)
        #expect(shown.askedWordsLine == nil)
        #expect(shown.linksAskedWords, "the card's own sentence is in the transcript")

        context.askedWords = ActionSaid(
            speaker: "Marek Lis", quote: ActionQuote(text: "only if the price stays", startMs: 761_000))
        shown = presentation(ActionsFixtures.mail(), context)
        #expect(shown.askedWordsLine == "12:41 · Marek Lis: “only if the price stays”")
        #expect(shown.linksAskedWords)

        context.askedWords = ActionSaid(speaker: nil, quote: ActionQuote(text: "maybe not"))
        shown = presentation(ActionsFixtures.mail(), context)
        #expect(shown.askedWordsLine == "“maybe not”", "no name and no time are made up")
        #expect(!shown.linksAskedWords)

        context.askedWords = ActionSaid(speaker: "Ja", isSelf: true, quote: ActionQuote(text: "no", startMs: 0))
        #expect(presentation(ActionsFixtures.mail(), context).askedWordsLine == "0:00 · You: “no”")
    }

    @Test("the line about sending stands only while something waits for a decision")
    func theTrustLine() {
        let waiting: [ActionState] = [
            .ready, .needsYou, .failed(.offline), .unknownOutcome, .notConnected, .signInExpired,
        ]
        let decided: [ActionState] = [
            .holding(until: .distantFuture), .running,
            .done(ActionReceiptSummary(line: "Done", completedAt: .distantPast)), .dismissed,
        ]
        for state in waiting {
            let items = [ActionsFixtures.mail(state: .dismissed), ActionsFixtures.mail(state: state)]
            #expect(ActionTrustLine.applies(to: items), "\(state)")
        }
        for state in decided {
            #expect(!ActionTrustLine.applies(to: [ActionsFixtures.mail(state: state)]), "\(state)")
        }
        #expect(!ActionTrustLine.applies(to: []))
    }

    @Test("the key line says the buttons' own words and no key for a button that is off")
    func theKeyLine() {
        let context = ActionsFixtures.mailContext()
        let ready = presentation(ActionsFixtures.mail(), context)
        let send = ready.buttons.first { $0.id == .approve }?.title ?? "?"
        #expect(ready.keysLine == "⌘↩ \(send) · ⌘⌫ \(ActionStrings.buttonDismiss)")
        var invalid = context
        invalid.unreadableFields = [ActionFieldID(rawValue: "to")]
        let off = presentation(ActionsFixtures.mail(), invalid)
        #expect(off.buttons.first { $0.id == .approve }?.isEnabled == false)
        #expect(off.keysLine == "⌘⌫ \(ActionStrings.buttonDismiss)")
        #expect(presentation(ActionsFixtures.mail(state: .dismissed), context).keysLine == nil)
    }

    @Test("every error code offers the buttons of the spec's table, the first one primary")
    func errorButtons() {
        let table: [(ActionFailure, [ActionButton.ID])] = [
            (.offline, [.tryAgain, .dismiss]),
            (.notConnected, [.connect, .copyText, .dismiss]),
            (.signInExpired, [.signIn, .dismiss]),
            (.forbidden, [.openApp, .copyText, .dismiss]),
            (.notFound, [.copyText, .openApp, .dismiss]),
            (.rateLimited, [.tryAgain, .dismiss]),
            (.timeout, [.tryAgain, .dismiss]),
            (.needsField(ActionFieldID(rawValue: "component")), [.tryAgain, .dismiss]),
            (.rejected, [.tryAgain, .copyText, .dismiss]),
            (.serverError, [.tryAgain, .dismiss]),
            (.schemaChanged, [.copyText, .openApp, .dismiss]),
            (.unsupportedField("Story points"), [.copyText, .openApp, .dismiss]),
            (.unknownOutcome, [.openApp, .tryAgain, .dismiss]),
            (.unsupported, [.copyText, .dismiss]),
        ]
        for (failure, expected) in table {
            let card = presentation(ActionsFixtures.failed(ActionsFixtures.jira(), failure))
            #expect(buttons(card) == expected, "\(failure)")
            #expect(card.buttons.first?.isPrimary == true, "\(failure)")
            #expect(card.buttons.dropFirst().allSatisfy { !$0.isPrimary }, "\(failure)")
            #expect([.attention, .error].contains(card.status.tone), "\(failure)")
        }
    }

    @Test("a card that left the user's hands has no button")
    func finishedCardsHaveNoButtons() {
        let states: [ActionState] = [
            .holding(until: ActionsFixtures.now.addingTimeInterval(8)), .running, ActionsFixtures.sentMail, .dismissed,
        ]
        for state in states {
            #expect(presentation(ActionsFixtures.mail(state: state), ActionsFixtures.mailContext()).buttons.isEmpty)
        }
    }

    @Test("without a mail account the email only opens as a draft, and Google is offered only when it can connect")
    func draftOnly() {
        let offered = presentation(ActionsFixtures.mail(), ActionsFixtures.noMailContext())
        #expect(buttons(offered) == [.openAsDraft, .dismiss])
        #expect(offered.offersGoogle)
        var context = ActionsFixtures.noMailContext()
        context.canConnectGoogle = false
        let plain = presentation(ActionsFixtures.mail(), context)
        #expect(!plain.offersGoogle)
        #expect(plain.webhooks.isEmpty)
        #expect(!presentation(ActionsFixtures.mail(), ActionsFixtures.mailContext()).offersGoogle)
    }

    @Test("that no mail is connected is said only on a card that offers the draft while none is")
    func noMailFooter() {
        let plain = presentation(ActionsFixtures.mail(), ActionsFixtures.noMailContext())
        #expect(plain.viaText == ActionStrings.viaDraftOnly)

        // A draft card made before the account was connected.
        var connected = ActionsFixtures.noMailContext()
        connected.hasMailAccount = true
        let old = presentation(ActionsFixtures.mail(), connected)
        #expect(buttons(old) == [.openAsDraft, .dismiss])
        #expect(old.viaText == nil && !old.offersGoogle)

        // A card of a connected app whose sign-in ran out has no account and offers no draft.
        let expired = presentation(ActionsFixtures.mail(state: .signInExpired), ActionsFixtures.noMailContext())
        #expect(!buttons(expired).contains(.openAsDraft))
        #expect(expired.viaText == nil && !expired.offersGoogle)
    }

    @Test("a question never turns approving off: the click says what is missing")
    func questionKeepsApproving() throws {
        var context = ActionsFixtures.mailContext()
        context.recipientChoice = ActionRecipientChoice(
            name: "Sigrid", field: ActionFieldID(rawValue: "to"), candidates: ActionsFixtures.sigrids)
        let which = presentation(ActionsFixtures.routePlan(), context)
        #expect(which.buttons.first?.isEnabled == true)

        var assumed = ActionsFixtures.context("Jira")
        assumed.speakerReview = .assumed(assignee: "Marek Lis")
        let unconfirmed = presentation(ActionsFixtures.jira(), assumed)
        #expect(unconfirmed.buttons.first?.isEnabled == true)
    }

    @Test("the status is a word, with a symbol for every state but Ready: never the colour alone")
    func statusHasWordAndSymbol() {
        let items = ActionsFixtures.nordlysItems() + ActionsFixtures.doneItems()
        let contexts = ActionsFixtures.nordlysContexts(items)
        for item in items {
            let status = presentation(item, contexts[item.key] ?? ActionsFixtures.context("Jira")).status
            #expect(!status.text.isEmpty)
            #expect(status.symbol.isEmpty == (status.text == ActionStrings.statusReady))
        }
    }

    @Test("the tab counts what waits, what needs the user, what is done and what was dismissed")
    func tabCounts() {
        let waiting = ActionsFixtures.nordlysItems()
        let content = ActionsTabContent(
            status: .ready(count: 5), items: waiting, contexts: ActionsFixtures.nordlysContexts(waiting))
        #expect(content.waiting.count == 5)
        #expect(content.needingYou == 2)
        let done = ActionsTabContent(status: .ready(count: 5), items: ActionsFixtures.doneItems())
        #expect(done.waiting.isEmpty)
        #expect(done.doneCount == 4)
        #expect(done.dismissedCount == 1)
    }

    @Test("the inbox footer says how long items stay, and the picked action is found in its group")
    func inbox() {
        #expect(ActionsInboxContent(keptDays: nil).footer == ActionStrings.inboxKeptForever)
        // An action is deleted with its meeting (`ActionsStoreTests.actionsGoWithTheirMeeting`): no "always".
        #expect(ActionStrings.inboxKeptForever == "Actions stay here as long as their meeting.")
        #expect(ActionsInboxContent(keptDays: 1).footer == ActionStrings.inboxKeptOneDay)
        #expect(ActionsInboxContent(keptDays: 30).footer == ActionStrings.inboxKeptDays(30))
        let mail = ActionsFixtures.mail()
        let group = ActionsInboxContent.Group(id: ActionsFixtures.nordlys, title: "Call", items: [mail])
        #expect(ActionsInboxContent(groups: [group], selected: mail.key).picked?.item == mail)
        #expect(ActionsInboxContent(groups: [group]).picked == nil)
    }

    @Test("a held card says what is happening to it, and a card sent to an automation was sent")
    func inFlightWords() {
        let held = ActionState.holding(until: ActionsFixtures.now.addingTimeInterval(8))
        #expect(presentation(ActionsFixtures.mail(state: held)).status.text == ActionStrings.statusWaitingSend)
        #expect(presentation(ActionsFixtures.eventGuests(state: held)).status.text == ActionStrings.statusWaitingAdd)
        #expect(presentation(ActionsFixtures.jira(state: held)).status.text == ActionStrings.statusWaitingCreate)
        #expect(presentation(ActionsFixtures.sheetLead(state: held)).status.text == ActionStrings.statusWaitingRun)
        var webhook = ActionsFixtures.context("Jira")
        webhook.automationDestination = "Sales Zap"
        #expect(presentation(ActionsFixtures.jira(state: held), webhook).status.text == ActionStrings.statusWaitingSend)
        let running = ActionsFixtures.jira(state: .running)
        #expect(presentation(running).status.text == ActionStrings.statusCreating)
        #expect(presentation(running, webhook).status.text == ActionStrings.statusSending)
        let sent = ActionsFixtures.jira(state: ActionsFixtures.sentMail)
        #expect(presentation(sent, webhook).status.text == ActionStrings.statusSent)
        #expect(presentation(sent).status.text == ActionStrings.statusCreated)
    }

    @Test("an app Polish cannot decline follows the word for app, so its name stays as it is")
    func appNames() {
        let other = ActionAppName(name: "Make")
        #expect(other.object == ActionStrings.appOtherObject("Make"))
        #expect(other.within == ActionStrings.appOtherWithin("Make"))
        #expect(ActionAppName(name: "Jira").within == ActionStrings.appJiraWithin)
        #expect(ActionAppName(name: "Zapier").of == ActionStrings.appZapierOf)
    }

    @Test("an assumed speaker has its own box and no second question")
    func assumedSpeaker() {
        var context = ActionsFixtures.jiraContext()
        context.speakerReview = .assumed(assignee: "Anna Nowak")
        let card = presentation(ActionsFixtures.assumedSpeaker(confirmed: false), context)
        #expect(card.ownerQuestion == nil)
        #expect(card.evidenceLabel == ActionStrings.evidenceYouOr("Marek Lis"))
    }

    @Test("an unsure speaker nobody is asked about has no box and keeps the words over the quote")
    func speakerNotAsked() {
        var speaker = ActionSpeaker(
            name: "?", role: .unsure, candidates: [ActionsFixtures.selfCandidate, ActionsFixtures.marekCandidate])
        let asked = presentation(ActionsFixtures.jira(speaker: speaker), ActionsFixtures.jiraContext())
        #expect(asked.ownerQuestion == ActionStrings.unsureTextYou("Marek Lis"))
        speaker.isAsked = false
        let quiet = presentation(ActionsFixtures.jira(speaker: speaker), ActionsFixtures.jiraContext())
        #expect(quiet.ownerQuestion == nil)
        #expect(quiet.evidenceLabel == ActionStrings.evidenceYouOr("Marek Lis"))
    }

    @Test("while a field holds text that is not its value, nothing sends the card")
    func unreadableFieldBlocksSending() {
        var context = ActionsFixtures.context("Jira")
        context.unreadableFields = [ActionFieldID(rawValue: "value")]
        let ready = presentation(ActionsFixtures.jira(), context)
        #expect(ready.blocksSending)
        #expect(ready.buttons.filter(\.isEnabled).map(\.id) == [.dismiss])
        let failed = presentation(ActionsFixtures.failed(ActionsFixtures.jira(), .offline), context)
        #expect(failed.buttons.filter(\.isEnabled).map(\.id) == [.dismiss])
        var mail = ActionsFixtures.mailContext()
        mail.unreadableFields = context.unreadableFields
        #expect(presentation(ActionsFixtures.mail(), mail).buttons.filter(\.isEnabled).map(\.id) == [.dismiss])
        #expect(!presentation(ActionsFixtures.jira()).blocksSending)
    }

    @Test("with no assistant and no choice to offer on the tab, the tab sends to Settings")
    func noAssistant() {
        #expect(ActionsTabContent(status: .needsWriter(asked: false)).sendsToSettings)
        #expect(ActionsTabContent(status: .needsWriter(asked: true)).sendsToSettings)
        #expect(!ActionsTabContent(status: .ready(count: 1)).sendsToSettings)
        #expect(!ActionsTabContent(status: .failed).sendsToSettings)
    }

    @Test("an edited card says so in its row for VoiceOver")
    func editedRow() {
        #expect(presentation(ActionsFixtures.mail(isEdited: true)).accessibilityRow.hasSuffix(ActionStrings.edited))
        #expect(!presentation(ActionsFixtures.mail()).accessibilityRow.hasSuffix(ActionStrings.edited))
    }

    @Test("a long title is as tall as the lines it wraps to, so it shows whole")
    func textHeight() {
        let font = NSFont.systemFont(ofSize: 17)
        let title = "Podsumowanie: startujemy 12 stycznia, cena zostaje jak w ofercie, a Marek prześle poziomy usług"
        let one = ActionTextView.height(of: "Krótko", font: font, width: 340, minimumLines: 1)
        let wrapped = ActionTextView.height(of: title, font: font, width: 340, minimumLines: 1)
        #expect(wrapped >= one * 3 - 3)
        #expect(ActionTextView.height(of: title, font: font, width: 2000, minimumLines: 1) == one)
        #expect(ActionTextView.height(of: "", font: font, width: 340, minimumLines: 2) >= one * 2 - 2)
        #expect(ActionTextView.height(of: "a\n", font: font, width: 340, minimumLines: 1) >= one * 2 - 2)
    }

    @Test("the card under a task lists the few fields of its kind")
    func keyLines() {
        #expect(presentation(ActionsFixtures.mail(), ActionsFixtures.mailContext()).keyLines.lines.count == 2)
        #expect(presentation(ActionsFixtures.eventGuests(), ActionsFixtures.eventContext()).keyLines.lines.count == 2)
        #expect(presentation(ActionsFixtures.jira()).keyLines.lines.count == 3)
        #expect(presentation(ActionsFixtures.jira()).keyLines.preview != nil)
        let tool = presentation(ActionsFixtures.sheetLead(), ActionsFixtures.context("Zapier")).keyLines
        #expect(tool.lines.count == 2)
    }
}

/// While actions are off the running app must show nothing of them. Outside the gallery the Actions tab is offered
/// only by `ActionsModel` and the sidebar row only by `NotesWorkspaceModel`, both from what an action source
/// answers, and there is none while the release gate is closed (`ActionsModelTests.noSourceNoTab`,
/// `ActionsSidebarTests.gateClosed`); the task marks have no way in yet.
struct ActionsStayHiddenTests {
    @Test("outside the gallery only the two models offer the tab and the sidebar row; nothing offers task marks")
    func onlyTheModelsAndTheGalleryOfferActions() throws {
        var root = URL(filePath: #filePath).deletingLastPathComponent()
        while root.path != "/", !FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path) {
            root = root.deletingLastPathComponent()
        }
        let sources = root.appending(path: "Sources", directoryHint: .isDirectory)
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        var scanned = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            guard !file.lastPathComponent.contains("Gallery") else { continue }
            let text = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "struct NoteTaskAccessory {", with: "")
            scanned += 1
            var calls = ["NoteTaskAccessory {", "NoteTaskAccessory("]
            if file.lastPathComponent != "NotesWorkspaceModel.swift" { calls.append("NotesSidebarActions(") }
            if file.lastPathComponent != "ActionsModel.swift" { calls.append("NotePreviewActions(") }
            if calls.contains(where: text.contains) { offenders.append(file.lastPathComponent) }
        }
        #expect(scanned > 100)
        #expect(offenders.isEmpty, "\(offenders)")
    }
}
#endif
