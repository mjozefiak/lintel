import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// What a card asks, where it says it and what a click on it does (LIN-59).
@MainActor
@Suite("Notes: what an action card asks", .timeLimit(.minutes(1)))
struct ActionsQuestionTests {
    private let mail = ActionCards.key("mail")
    private let body = ActionFieldID(rawValue: "body")
    private let to = ActionFieldID(rawValue: "to")

    /// A mail that waits, with a body and the given questions.
    private func asking(_ questions: [ActionQuestion], to people: [ActionPerson]? = nil) -> ActionItem {
        var item = ActionCards.mail()
        item.fields.append(
            ActionField(id: body, label: .verbatim("Body"), type: .longText, value: .longText("I am sending the list."))
        )
        if let people { item.fields[0].value = .people(people) }
        item.questions = questions
        item.state = .needsYou
        return item
    }

    /// A mail that waits for who will do it.
    private func heard(_ speaker: ActionSpeaker) -> ActionItem {
        ActionItem(
            key: mail, noteKey: ActionCards.note, kind: .mail, connectorID: ConnectorID(rawValue: "mail.draft"),
            title: "Card", quote: ActionQuote(text: "I will do it."), speaker: speaker,
            fields: ActionCards.mail().fields, layout: .native(.mail), viaLine: "Via", revision: "1",
            state: .needsYou, createdAt: Date(timeIntervalSinceReferenceDate: 0))
    }

    private func open(_ item: ActionItem) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task)
    }

    private func context(_ rig: ActionsRig) throws -> ActionCardContext {
        try #require(rig.model.content.contexts[mail])
    }

    @Test("a card that waits says what for at the field, before any click")
    func saidAtTheField() async throws {
        let (rig, task) = await open(asking([ActionQuestion(kind: .textClaim)]))
        let context = try context(rig)
        #expect(context.fieldQuestions == [body: ActionStrings.claimText])
        #expect(context.askedClick == nil)
        task.cancel()
    }

    private nonisolated static let anna = ActionSpeaker.Candidate(id: "a", name: "Anna")
    private nonisolated static let marek = ActionSpeaker.Candidate(id: "m", name: "Marek")
    private nonisolated static let user = ActionSpeaker.Candidate(id: "u", name: "Ja", isSelf: true)

    /// Whom an unsure speaker's card may offer: what `owners()` gives, and what it could give.
    nonisolated static let offered: [[ActionSpeaker.Candidate]] = [
        [], [user], [anna], [user, anna], [anna, marek], [user, anna, marek],
    ]

    @Test("a card that asks who will do it shows the question, whoever there is to offer", arguments: offered)
    func theOwnerIsAlwaysAsked(_ candidates: [ActionSpeaker.Candidate]) async throws {
        let (rig, task) = await open(
            heard(ActionSpeaker(name: "Speaker 1", role: .unsure, candidates: candidates)))
        let shown = try #require(rig.model.items.first)
        let question = try #require(rig.model.content.presentation(of: shown).ownerQuestion)
        let others = candidates.filter { !$0.isSelf }.map(\.name)
        if candidates.contains(where: \.isSelf), others.isEmpty { #expect(question == ActionStrings.unsureTextSelf) }
        if !candidates.contains(where: \.isSelf), others.count < 2 {
            #expect(question == ActionStrings.unsureTextAnyone)
        }
        // A click before the answer says so at the question, and sends nothing.
        rig.model.cardHandlers(mail).openAsDraft()
        #expect(try context(rig).needsOwnerAnswer)
        #expect(rig.source.calls.isEmpty)
        task.cancel()
    }

    /// Every kind of question a source has today, and a card that waits with none.
    nonisolated static let reasons: [[ActionQuestion]] = [
        [],
        [ActionQuestion(kind: .withdrawnPromise)],
        [ActionQuestion(kind: .unconfirmedCondition)],
        [ActionQuestion(kind: .missingFile)],
        [ActionQuestion(kind: .textClaim)],
        [ActionQuestion(kind: .maybeTwoMatters, names: ["Tomek", "Ola"])],
        [ActionQuestion(kind: .owner, field: ActionFieldID(rawValue: "to"))],
        [ActionQuestion(kind: .unconfirmedPerson, field: ActionFieldID(rawValue: "to"))],
        [ActionQuestion(kind: .missingAddress, field: ActionFieldID(rawValue: "to"), names: ["Tomek"])],
    ]

    @Test("no card waits without saying what for and offering a way to answer", arguments: reasons)
    func noCardWaitsSilently(_ questions: [ActionQuestion]) async throws {
        let (rig, task) = await open(asking(questions))
        try saysWhatForAndHowToAnswer(rig)
        task.cancel()
    }

    /// A field the card marks as missing is a way to answer only when it can be changed, or says where to pick.
    private func saysWhatForAndHowToAnswer(_ rig: ActionsRig) throws {
        let shown = try #require(rig.model.items.first)
        let presentation = rig.model.content.presentation(of: shown)
        let context = try context(rig)
        let notices = Set(presentation.notices.map(\.id))
        let said =
            presentation.ownerQuestion != nil
            || !notices.isDisjoint(with: ["withdrawn", "condition", "matters", "file", "check"])
            || !context.fieldQuestions.isEmpty || !context.invalidFields.isEmpty
        // A button of its own, the draft that answers a file, or a field that can be changed.
        let answerable =
            !notices.isDisjoint(with: ["withdrawn", "condition", "matters"]) || context.checkField != nil
            || notices.contains("file") && presentation.buttons.contains { $0.id == .openAsDraft && $0.isEnabled }
            || Set(context.fieldQuestions.keys).union(context.invalidFields)
                .contains { id in
                    shown.fields.contains { $0.id == id && ($0.isEditable || presentation.pickNeeded($0) != nil) }
                }
        #expect(said && answerable)
    }

    /// A required field with nothing in it: one the card can fill, and a tracker's project or team, which it cannot.
    @Test("no card waits silently for an empty required field", arguments: [false, true])
    func anEmptyRequiredFieldIsSaid(pickedElsewhere: Bool) async throws {
        var item = asking([], to: pickedElsewhere ? nil : [])
        let project = ActionFieldID(rawValue: "project")
        if pickedElsewhere {
            item.fields.insert(
                ActionField(
                    id: project, label: .verbatim("Project"), type: .choice, value: .empty, isRequired: true,
                    isEditable: false, hint: "Choose a project in the settings."), at: 0)
        }
        let (rig, task) = await open(item)
        try saysWhatForAndHowToAnswer(rig)
        let shown = try #require(rig.model.items.first)
        let empty = try #require(shown.fields.first { $0.id == (pickedElsewhere ? project : to) })
        let presentation = rig.model.content.presentation(of: shown)
        #expect(try context(rig).invalidFields == [empty.id])
        #expect(presentation.pickNeeded(empty) == (pickedElsewhere ? "Choose a project in the settings." : nil))
        #expect(rig.model.approveOpenCard() == nil)
        #expect(try context(rig).askedClick == ActionAskedClick(field: empty.id, count: 1))
        #expect(rig.source.calls.isEmpty)
        task.cancel()
    }

    @Test("a suggested day is asked about at its field and taken with one click; a task may also have none")
    func theDayIsAskedAbout() async throws {
        let due = ActionFieldID(rawValue: "due")
        let value = ActionValue.date(.day(year: 2027, month: 11, day: 19))
        var item = asking([ActionQuestion(kind: .unconfirmedDate, field: due)])
        item.kind = .task
        item.fields.append(ActionField(id: due, label: .verbatim("Due"), type: .date, value: value))
        let (rig, task) = await open(item)
        #expect(try context(rig).fieldQuestions == [due: ActionStrings.dayText])
        #expect(try context(rig).confirmableFields == [due])
        #expect(try context(rig).noDayFields == [due])
        #expect(rig.model.approveOpenCard() == nil)
        #expect(rig.source.calls.isEmpty)

        rig.model.cardHandlers(mail).confirmField(due)
        await waitUntil { rig.model.content.contexts[mail]?.awaitsSave == false }
        #expect(rig.source.calls == [.edit(mail, due, value)])
        task.cancel()
    }

    @Test("an event's suggested day without an hour asks for the hour and offers no button the source refuses")
    func anEventsDayAloneAsksForTheHour() async throws {
        let when = ActionFieldID(rawValue: "when")
        var item = asking([ActionQuestion(kind: .unconfirmedDate, field: when)])
        item.kind = .event
        item.fields.append(
            ActionField(
                id: when, label: .verbatim("When"), type: .timeRange,
                value: .date(.day(year: 2027, month: 11, day: 19))))
        let (rig, task) = await open(item)
        #expect(try context(rig).fieldQuestions == [when: ActionStrings.dayNeedsTime])
        #expect(try context(rig).confirmableFields.isEmpty)
        task.cancel()
    }

    @Test(
        "a condition and a withdrawal each say their own words",
        arguments: [ActionQuestion.Kind.unconfirmedCondition, .withdrawnPromise])
    func theConditionAndTheWithdrawalSayTheirOwnWords(_ kind: ActionQuestion.Kind) async throws {
        let (rig, task) = await open(asking([ActionQuestion(kind: kind)]))
        let shown = try #require(rig.model.items.first)
        let notices = rig.model.content.presentation(of: shown).notices
        let isCondition = kind == .unconfirmedCondition
        #expect(notices.map(\.id) == [isCondition ? "condition" : "withdrawn"])
        #expect(notices.first?.title == (isCondition ? ActionStrings.conditionTitle : ActionStrings.withdrawnTitle))
        #expect(notices.first?.text == (isCondition ? ActionStrings.conditionText : ActionStrings.withdrawnText))
        task.cancel()
    }

    @Test("two lists of people are asked about by name, and the answer is its own")
    func twoListsAreAskedAbout() async throws {
        let question = ActionQuestion(kind: .maybeTwoMatters, names: ["Tomek", "Ola"])
        let (rig, task) = await open(asking([question]))
        let shown = try #require(rig.model.items.first)
        let presentation = rig.model.content.presentation(of: shown)
        let words = ActionStrings.twoMatters(presentation.twoMattersCard, ["Tomek", "Ola"])
        #expect(presentation.notices.map(\.id) == ["matters"])
        #expect(presentation.notices.first?.title == words.title)
        #expect(presentation.notices.first?.text == words.text)
        #expect(words.text.contains("Tomek, Ola"))
        #expect(presentation.notices.first?.spoken == words.spoken)
        rig.model.cardHandlers(mail).confirmMergedPeople()
        await waitUntil { rig.model.isIdle }
        #expect(rig.source.calls == [.confirmMergedPeople(mail)])
        task.cancel()
    }

    @Test("with no day to suggest there is nothing to confirm")
    func noDayToConfirm() async throws {
        let due = ActionFieldID(rawValue: "due")
        var item = asking([ActionQuestion(kind: .unconfirmedDate, field: due)])
        item.kind = .event
        item.fields.append(ActionField(id: due, label: .verbatim("Due"), type: .date, value: .empty))
        let (rig, task) = await open(item)
        #expect(try context(rig).fieldQuestions == [due: ActionStrings.dayUnknown])
        #expect(try context(rig).confirmableFields.isEmpty)
        // An invitation cannot be left without a day.
        #expect(try context(rig).noDayFields.isEmpty)
        task.cancel()
    }

    @Test("a click on a card that asks puts the cursor at the field and is never silent")
    func clickExplains() async throws {
        let (rig, task) = await open(asking([ActionQuestion(kind: .textClaim)]))

        #expect(rig.model.approveOpenCard() == nil)
        #expect(try context(rig).askedClick == ActionAskedClick(field: body, count: 1))
        rig.model.cardHandlers(mail).openAsDraft()
        #expect(try context(rig).askedClick == ActionAskedClick(field: body, count: 2))
        #expect(rig.source.calls.isEmpty)

        await rig.model.change(mail, .field(body, .longText("The list follows.")))?.value
        #expect(try context(rig).askedClick == nil)
        task.cancel()
    }

    @Test("a required field with no value is marked at once")
    func emptyRequired() async throws {
        let (rig, task) = await open(asking([], to: []))
        #expect(try context(rig).invalidFields == [to])
        #expect(try context(rig).checkField == nil)
        task.cancel()
    }

    @Test("a card that waits with nothing to show for it can be confirmed, so it is never stuck")
    func nothingSaysWhy() async throws {
        let (rig, task) = await open(asking([]))
        #expect(try context(rig).checkField == to)

        rig.model.cardHandlers(mail).confirmField(to)
        await waitUntil { rig.model.content.contexts[mail]?.awaitsSave == false }
        #expect(
            rig.source.calls == [
                .edit(mail, to, .people([ActionPerson(name: "Ada", address: "ada@example.com")]))
            ])
        task.cancel()
    }

    @Test("a person Lintel left out is asked about at the list, and List Is Right answers it")
    func listIsRight() async throws {
        let (rig, task) = await open(asking([ActionQuestion(kind: .unconfirmedPerson, field: to)]))
        #expect(try context(rig).confirmableFields == [to])
        #expect(try context(rig).fieldQuestions[to] == ActionStrings.personText)
        task.cancel()
    }

    @Test("who was left out is named at the list, when Lintel has the name")
    func leftOutIsNamed() async throws {
        let question = ActionQuestion(kind: .unconfirmedPerson, field: to, leftOut: ["Kasia", "Ola"])
        let (rig, task) = await open(asking([question]))
        #expect(try context(rig).fieldQuestions[to] == ActionStrings.personLeftOut("Kasia, Ola"))
        #expect(ActionStrings.personLeftOut("Kasia, Ola").contains("Kasia, Ola"))
        #expect(try context(rig).confirmableFields == [to])
        task.cancel()
    }

    @Test("a person only suggested is named at the list, with who was left out, and List Is Right takes them")
    func suggestedPerson() async throws {
        let question = ActionQuestion(
            kind: .unconfirmedPerson, field: to, names: ["Ada"], leftOut: ["Ola"], isSuggestion: true)
        let (rig, task) = await open(asking([question]))
        #expect(
            try context(rig).fieldQuestions[to]
                == "\(ActionStrings.personSuggested("Ada")) \(ActionStrings.personLeftOut("Ola"))")
        #expect(try context(rig).confirmableFields == [to])
        #expect(ActionStrings.personSuggested("Ada").contains("Ada"))
        task.cancel()
    }

    @Test("a person only suggested for a task can be taken by a click, not only picked")
    func suggestedOwner() async throws {
        let assignee = ActionFieldID(rawValue: "assignee")
        let question = ActionQuestion(kind: .owner, field: assignee, names: ["Ada"], isSuggestion: true)
        let (rig, task) = await open(asking([question]))
        #expect(try context(rig).fieldQuestions[assignee] == ActionStrings.ownerSuggested("Ada"))
        #expect(try context(rig).confirmableFields == [assignee])
        #expect(ActionStrings.ownerSuggested("Ada").contains("Ada"))
        task.cancel()
    }

    @Test("an hour that is only suggested: the card says so, and its button takes the time")
    func suggestedTime() async throws {
        let when = ActionFieldID(rawValue: "when")
        var item = asking([ActionQuestion(kind: .unconfirmedDate, field: when, isSuggestion: true)])
        item.kind = .event
        let start = Date(timeIntervalSince1970: 1_826_618_400)
        item.fields.append(
            ActionField(
                id: when, label: .verbatim("When"), type: .timeRange,
                value: .timeRange(ActionTimeRange(start: start, end: start.addingTimeInterval(1800)))))
        let (rig, task) = await open(item)
        #expect(try context(rig).fieldQuestions == [when: ActionStrings.timeSuggested])
        #expect(try context(rig).confirmableFields == [when])
        #expect(try context(rig).suggestedTimeFields == [when])
        #expect(ActionStrings.confirm(.timeRange, isTimeSuggested: true) == ActionStrings.timeConfirm)
        #expect(ActionStrings.confirm(.timeRange) == ActionStrings.dayConfirm)
        task.cancel()
    }

    @Test("a guest typed by name alone: the card asks for the address at the list, and only there")
    func guestWithoutAddress() async throws {
        var item = asking([ActionQuestion(kind: .missingAddress, field: to, names: ["Tomek"])])
        item.fields[0].value = .people([ActionPerson(name: "Tomek")])
        let (rig, task) = await open(item)
        #expect(try context(rig).fieldQuestions == [to: ActionStrings.addressNeeded("Tomek")])
        let shown = try #require(rig.model.items.first)
        #expect(rig.model.content.presentation(of: shown).addressNote(shown.fields[0]) == nil)

        #expect(rig.model.approveOpenCard() == nil)
        #expect(try context(rig).askedClick == ActionAskedClick(field: to, count: 1))
        #expect(rig.source.calls.isEmpty)
        task.cancel()
    }

    @Test("Still Holds tells the source")
    func stillHolds() async throws {
        let (rig, task) = await open(asking([ActionQuestion(kind: .withdrawnPromise)]))
        #expect(try context(rig).promiseWithdrawn)

        await rig.model.confirmPromise(mail)?.value
        #expect(rig.source.calls == [.confirmPromise(mail)])
        #expect(try context(rig).promiseWithdrawn == false)
        task.cancel()
    }

    @Test(
        "a card of another model says which and Checked tells the source",
        arguments: [ActionQuestion.Kind.modelOnThisMac, .modelOnServer, .modelNotRecorded])
    func checked(_ kind: ActionQuestion.Kind) async throws {
        let (rig, task) = await open(asking([ActionQuestion(kind: kind)]))
        let shown = try #require(rig.model.items.first)
        let presentation = rig.model.content.presentation(of: shown)
        #expect(presentation.status.text == ActionStrings.statusNeedsYou)
        #expect(presentation.notices.map(\.title) == [ActionStrings.modelText(kind)])
        #expect(presentation.notices.map(\.id) == ["model"])
        #expect(try context(rig).checkField == nil)

        // A click to send says what is asked and calls nothing.
        #expect(rig.model.approveOpenCard() == nil)
        #expect(rig.source.calls.isEmpty)

        // Through what the card's button is wired to.
        rig.model.cardHandlers(mail).confirmChecked()
        await waitUntil { rig.model.isIdle }
        #expect(rig.source.calls == [.confirmChecked(mail)])
        #expect(try context(rig).uncheckedModel == nil)
        task.cancel()
    }

    @Test("the three model sentences differ")
    func modelSentences() {
        let kinds: [ActionQuestion.Kind] = [.modelOnThisMac, .modelOnServer, .modelNotRecorded]
        #expect(Set(kinds.map(ActionStrings.modelText)).count == 3)
    }

    @Test("asking for the draft of a card that needs a file answers that and opens what was shown")
    func fileDraft() async throws {
        let item = asking([ActionQuestion(kind: .missingFile, names: ["list.pdf"])])
        let (rig, task) = await open(item)
        rig.source.fileAnswerMakesReady = true
        #expect(try context(rig).missingFile == "list.pdf")

        await rig.model.cardHandlers(mail).openAsDraftTask(rig)
        #expect(
            rig.source.calls == [
                .confirmNeededFile(mail), .openAsDraft(mail, revision: "2", account: nil),
            ])
        task.cancel()
    }

    @Test("a card changed elsewhere is shown before its draft is opened")
    func fileDraftChanged() async throws {
        let (rig, task) = await open(asking([ActionQuestion(kind: .missingFile)]))
        rig.source.fileAnswerMakesReady = true
        let click = rig.model.cardHandlers(mail)
        rig.source.changeElsewhere(mail) { $0.fields[1].value = .text("Another subject") }

        await click.openAsDraftTask(rig)
        #expect(rig.source.calls == [.confirmNeededFile(mail)])
        task.cancel()
    }
}

extension ActionCardHandlers {
    /// Clicks "Open as Draft" and waits for what it started.
    fileprivate func openAsDraftTask(_ rig: ActionsRig) async {
        openAsDraft()
        await waitUntil { rig.model.isIdle }
    }
}
