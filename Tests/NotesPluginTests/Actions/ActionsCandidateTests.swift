import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// "Whose task is it" with the people of the meeting (LIN-59): one click, or a digit or a name from the keyboard.
@MainActor
@Suite("Notes: people offered for a task", .timeLimit(.minutes(1)))
struct ActionsCandidateTests {
    private let key = ActionCards.key("task")
    private let assignee = ActionFieldID(rawValue: "assignee")
    private let people = [
        ActionSpeaker.Candidate(id: "1", name: "Ola Nowak"),
        ActionSpeaker.Candidate(id: "2", name: "Łukasz Lis"),
        ActionSpeaker.Candidate(id: "3", name: "Ola Kowal"),
    ]

    private func task() -> ActionItem {
        var item = ActionCards.event("task")
        item.kind = .task
        item.fields = [ActionField(id: assignee, label: .verbatim("Assignee"), type: .people, value: .people([]))]
        item.questions = [ActionQuestion(kind: .owner, field: assignee, candidates: people)]
        item.state = .needsYou
        return item
    }

    private func shown() async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([task()], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        if rig.model.openKey != key { rig.model.toggle(key) }
        return (rig, following)
    }

    private func edit(_ index: Int) -> ScriptedActionSource.Call {
        let person = ActionPerson(name: people[index].name, speakerID: people[index].id)
        return .edit(key, assignee, .people([person]))
    }

    @Test("offered under the question, and one click is an edit of the field")
    func click() async throws {
        let (rig, following) = await shown()
        let card = try #require(rig.model.items.first)
        #expect(rig.model.content.context(of: card).fieldCandidates == [assignee: people])
        #expect(rig.source.calls.isEmpty)
        await rig.model.pick(people[1], for: assignee, on: key)?.value
        #expect(rig.source.calls == [edit(1)])
        following.cancel()
    }

    @Test(
        "one suggestion is named in the question, two are said as equals, and the digits run through everybody",
        arguments: [1, 2])
    func suggested(_ count: Int) async throws {
        var item = task()
        item.questions = [
            ActionQuestion(
                kind: .owner, field: assignee, names: people.prefix(count).map(\.name), candidates: people,
                suggestedCandidates: count)
        ]
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        if rig.model.openKey != key { rig.model.toggle(key) }

        let context = rig.model.content.context(of: try #require(rig.model.items.first))
        let text =
            count == 1
            ? ActionStrings.ownerSuggested("Ola Nowak") : ActionStrings.ownerEither("Ola Nowak", "Łukasz Lis")
        #expect(context.fieldQuestions == [assignee: text])
        #expect(context.suggestedCandidates == [assignee: count])
        #expect(context.fieldCandidates == [assignee: people])
        // Nothing is in the field, so no button confirms it.
        #expect(context.confirmableFields.isEmpty)
        await rig.model.pickCandidate(3)?.value
        #expect(rig.source.calls == [edit(2)])
        following.cancel()
    }

    @Test("a ticket may be left with nobody, which is an edit of the field to empty, never to whom is suggested")
    func nobody() async throws {
        var item = task()
        item.questions = [
            ActionQuestion(
                kind: .owner, field: assignee, names: [people[0].name], candidates: people, suggestedCandidates: 1,
                mayBeNobody: true)
        ]
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        if rig.model.openKey != key { rig.model.toggle(key) }

        let card = try #require(rig.model.items.first)
        #expect(rig.model.content.context(of: card).noPersonFields == [assignee])
        await rig.model.change(key, .field(assignee, .empty))?.value
        #expect(rig.source.calls == [.edit(key, assignee, .empty)])
        following.cancel()
    }

    @Test("a card that does not allow it offers no such answer")
    func somebody() async throws {
        let (rig, following) = await shown()
        let card = try #require(rig.model.items.first)
        #expect(rig.model.content.context(of: card).noPersonFields.isEmpty)
        following.cancel()
    }

    @Test("its button and Command-Return send nothing and put the cursor at the question")
    func asks() async {
        let (rig, following) = await shown()
        #expect(rig.model.approveOpenCard() == nil)
        #expect(rig.model.content.contexts[key]?.askedClick == ActionAskedClick(field: assignee, count: 1))
        rig.model.cardHandlers(key).approve()
        #expect(rig.model.content.contexts[key]?.askedClick == ActionAskedClick(field: assignee, count: 2))
        #expect(rig.source.calls.isEmpty)
        following.cancel()
    }

    @Test("a digit picks the person with that number, and no other digit does anything")
    func digit() async {
        let (rig, following) = await shown()
        #expect(rig.model.pickCandidate(4) == nil)
        #expect(rig.model.pickCandidate(0) == nil)
        await rig.model.pickCandidate(3)?.value
        #expect(rig.source.calls == [edit(2)])
        following.cancel()
    }

    @Test("a typed name means the person offered only when it names one of them")
    func typed() {
        #expect(ActionsModel.candidate(typed: "lukasz", in: people)?.id == "2")
        #expect(ActionsModel.candidate(typed: "ola kowal", in: people)?.id == "3")
        #expect(ActionsModel.candidate(typed: "2", in: people)?.id == "2")
        #expect(ActionsModel.candidate(typed: "Ola", in: people) == nil)
        #expect(ActionsModel.candidate(typed: "Lis", in: people) == nil)
        #expect(ActionsModel.candidate(typed: "9", in: people) == nil)
    }

    @Test("Return in the box takes the offered person, and another name is added as typed")
    func entered() async {
        for (text, person) in [
            ("Łukasz", ActionPerson(name: "Łukasz Lis", speakerID: "2")), ("Zosia", ActionPerson(name: "Zosia")),
        ] {
            let (rig, following) = await shown()
            rig.model.typeEntry(text, of: assignee, on: key)
            await rig.model.addEntry(assignee, on: key)?.value
            #expect(rig.source.calls == [.edit(key, assignee, .people([person]))])
            following.cancel()
        }
    }
}
