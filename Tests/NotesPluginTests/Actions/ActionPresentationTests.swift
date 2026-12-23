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

    @Test("an unanswered question keeps approving off")
    func blockedApproval() throws {
        var context = ActionsFixtures.mailContext()
        context.recipientChoice = ActionRecipientChoice(
            name: "Sigrid", field: ActionFieldID(rawValue: "to"), candidates: ActionsFixtures.sigrids)
        let which = presentation(ActionsFixtures.routePlan(), context)
        #expect(which.buttons.filter(\.isEnabled).map(\.id) == [.dismiss])

        var assumed = ActionsFixtures.context("Jira")
        assumed.speakerReview = .assumed(assignee: "Marek Lis")
        let unconfirmed = presentation(ActionsFixtures.jira(), assumed)
        #expect(unconfirmed.buttons.first?.isEnabled == false)
        assumed.speakerReview = .confirmed
        #expect(presentation(ActionsFixtures.jira(), assumed).buttons.first?.isEnabled == true)
    }

    @Test("the status is a word and a symbol, never the colour alone")
    func statusHasWordAndSymbol() {
        let items = ActionsFixtures.nordlysItems() + ActionsFixtures.doneItems()
        let contexts = ActionsFixtures.nordlysContexts(items)
        for item in items {
            let status = presentation(item, contexts[item.key] ?? ActionsFixtures.context("Jira")).status
            #expect(!status.text.isEmpty && !status.symbol.isEmpty)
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

/// While actions are off the running app must show nothing of them: only the gallery hands the views a way in.
struct ActionsStayHiddenTests {
    @Test("no code outside the gallery offers the Actions tab, the sidebar row or the task marks")
    func onlyTheGalleryOffersActions() throws {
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
            let calls = ["NotePreviewActions(", "NotesSidebarActions(", "NoteTaskAccessory {", "NoteTaskAccessory("]
            if calls.contains(where: text.contains) { offenders.append(file.lastPathComponent) }
        }
        #expect(scanned > 100)
        #expect(offenders.isEmpty, "\(offenders)")
    }
}
#endif
