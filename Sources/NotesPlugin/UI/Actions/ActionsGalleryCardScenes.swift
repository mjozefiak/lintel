#if DEBUG
import Foundation
import LintelKit
import LintelUI

/// The card scenes after the email one.
extension ActionsGallery {
    static var cardScenes: [GalleryScene] {
        [
            cardEventMine, cardEventGuests, cardJira, cardLinear, cardOtherSpeaker, cardUnsure, cardNotConnected,
            cardExpired, cardError, cardNoAnswer, cardSchemaNative,
            cardDynamic, cardZapierSuggestion, cardWebhook, cardReminders,
            cardNeedsYou, cardAsks, cardUnpicked, cardOneClick, cardTinted,
        ]
    }

    private static func scene(_ id: String, _ title: String, _ states: [GalleryState]) -> GalleryScene {
        GalleryScene(id: id, title: title, states: states)
    }

    private static func holding(_ seconds: TimeInterval) -> ActionState {
        .holding(until: ActionsFixtures.date(2026, 11, 24, 11, 52).addingTimeInterval(seconds))
    }

    // MARK: - Calendar

    private static var cardEventMine: GalleryScene {
        scene(
            "actions.card.event-mine", "Actions: your own calendar event",
            [
                card("ready", "A block in your own calendar: nobody is invited.") {
                    (ActionsFixtures.eventMine(), ActionsFixtures.context("Calendar"))
                },
                card("suggested-length", "Nobody said how long: 30 minutes, marked as Lintel's suggestion.") {
                    var item = ActionsFixtures.eventMine()
                    if let index = item.fields.firstIndex(where: { $0.id.rawValue == "when" }) {
                        item.fields[index].value = .timeRange(
                            ActionTimeRange(
                                start: ActionsFixtures.date(2026, 11, 27, 10),
                                end: ActionsFixtures.date(2026, 11, 27, 10, 30)))
                        item.fields[index].hint = ActionsFixtures.resource(
                            "Nobody said how long. Lintel suggests 30 minutes. Change it if you like.",
                            "Nikt nie powiedział, jak długo. Lintel podpowiada 30 minut. Zmień, jeśli trzeba.")
                    }
                    var context = ActionsFixtures.context("Calendar")
                    context.suggestedFields = [ActionFieldID(rawValue: "when")]
                    return (item, context)
                },
                card("holding", "Approved: six seconds to take it back before it is added.") {
                    (ActionsFixtures.eventMine(state: holding(6)), ActionsFixtures.context("Calendar"))
                },
                card("done", "Added: the line and the link.") {
                    (
                        ActionsFixtures.eventMine(
                            state: ActionsFixtures.receipt(
                                "Added to your default calendar", "Dodano do domyślnego kalendarza",
                                link: ("Open in Calendar", "Otwórz w Kalendarzu"))),
                        ActionsFixtures.context("Calendar")
                    )
                },
            ])
    }

    private static var three: [ActionPerson] {
        [ActionPerson(name: "Kofi Mensah"), ActionPerson(name: "Anna Lis"), ActionPerson(name: "Marek Lis")]
    }

    @MainActor private static var addedToThisMac: ActionState {
        ActionsFixtures.receipt(
            "Added to your default calendar", "Dodano do domyślnego kalendarza",
            link: ("Open in Calendar", "Otwórz w Kalendarzu"))
    }

    private static var cardEventGuests: GalleryScene {
        scene(
            "actions.card.event-guests", "Actions: event with guests",
            [
                card("ready", "An event with two guests from your Google account.") {
                    (ActionsFixtures.eventGuests(), ActionsFixtures.eventContext())
                },
                card("holding", "Approved: six seconds before the invitations go out.") {
                    (ActionsFixtures.eventGuests(state: holding(6)), ActionsFixtures.eventContext())
                },
                card("no-account", "No account for invitations: it opens as a mail draft with the event attached.") {
                    (ActionsFixtures.eventOnThisMac(), ActionsFixtures.localEventContext())
                },
                card("no-account-no-address", "No guest has an address: the event alone, and adding one is offered.") {
                    let people = [ActionPerson(name: "Ingrid Halvorsen"), ActionPerson(name: "Marek Lis")]
                    return (ActionsFixtures.eventOnThisMac(people), ActionsFixtures.localEventContext())
                },
                card("no-account-some-addresses", "One guest has no address: the card says who gets no invitation.") {
                    let people = [ActionsFixtures.ingrid, ActionPerson(name: "Marek Lis")]
                    return (ActionsFixtures.eventOnThisMac(people), ActionsFixtures.localEventContext())
                },
                card(
                    "this-mac-three-guests", "Three guests: the bold line is what the description gets, word for word."
                ) {
                    (ActionsFixtures.eventOnThisMac(three), ActionsFixtures.localEventContext())
                },
                card("this-mac-added", "Added to this Mac: the names in the description, and nobody was invited.") {
                    (
                        ActionsFixtures.eventOnThisMac(three, state: addedToThisMac),
                        ActionsFixtures.localEventContext()
                    )
                },
                card("this-mac-added-draft", "Added to this Mac: the names, and who the invitation draft goes to.") {
                    (ActionsFixtures.eventOnThisMac(state: addedToThisMac), ActionsFixtures.localEventContext())
                },
                card("this-mac-only-address", "A guest known only by an address is not named in the description.") {
                    let people = [three[0], ActionPerson(name: "", address: "anna.lis@nordlys.example")]
                    return (ActionsFixtures.eventOnThisMac(people), ActionsFixtures.localEventContext())
                },
                card("done", "Created, invitations sent.") {
                    (
                        ActionsFixtures.eventGuests(
                            state: ActionsFixtures.receipt(
                                "Added to Work · 2 invitations sent",
                                "Dodano do kalendarza Praca · wysłano zaproszenia: 2",
                                link: ("Open in Calendar", "Otwórz w Kalendarzu"))),
                        ActionsFixtures.eventContext()
                    )
                },
            ])
    }

    // MARK: - Tickets

    private static var cardJira: GalleryScene {
        scene(
            "actions.card.jira", "Actions: Jira ticket",
            [
                card("ready", "A ticket with its project, type, assignee and due date.") {
                    (ActionsFixtures.jira(), ActionsFixtures.jiraContext())
                },
                card("holding", "Approved: six seconds to take it back.") {
                    (ActionsFixtures.jira(state: holding(5)), ActionsFixtures.jiraContext())
                },
                card("running", "Being created.") {
                    (ActionsFixtures.jira(state: .running), ActionsFixtures.jiraContext())
                },
                card("done", "Created, with its key and link.") {
                    (
                        ActionsFixtures.jira(
                            state: ActionsFixtures.receipt(
                                "Created SALES-142", "Założono SALES-142",
                                link: ("Open in Jira", "Otwórz w Jirze"))),
                        ActionsFixtures.jiraContext()
                    )
                },
                card("dismissed", "Dismissed, with Restore.") {
                    (ActionsFixtures.jira(state: .dismissed), ActionsFixtures.jiraContext())
                },
            ])
    }

    /// A tracker with no project or team picked yet: the card says where to pick one.
    private static var cardUnpicked: GalleryScene {
        scene(
            "actions.card.unpicked", "Actions: no project or team picked",
            [
                card("jira", "Jira without a project.") {
                    unpicked(
                        ActionsFixtures.jira(state: .needsYou), context: ActionsFixtures.jiraContext(),
                        field: ActionsFixtures.field(
                            "project", "Project", "Projekt", .choice, .empty, required: true, editable: false,
                            hint: ActionsFixtures.resource(
                                "Choose a project in Settings → Trial connections.",
                                "Wybierz projekt w Ustawieniach → Połączenia próbne.")))
                },
                card("linear", "Linear without a team.") {
                    unpicked(
                        ActionsFixtures.linear(state: .needsYou), context: ActionsFixtures.context("Linear"),
                        field: ActionsFixtures.field(
                            "team", "Team", "Zespół", .choice, .empty, required: true, editable: false,
                            hint: ActionsFixtures.resource(
                                "Choose a team in Settings → Trial connections.",
                                "Wybierz zespół w Ustawieniach → Połączenia próbne.")))
                },
            ])
    }

    private static func unpicked(
        _ item: ActionItem, context: ActionCardContext, field: ActionField
    ) -> (ActionItem, ActionCardContext) {
        var (item, context) = (item, context)
        item.fields = [field] + item.fields.filter { $0.id != field.id }
        context.invalidFields = [field.id]
        return (item, context)
    }

    private static var cardLinear: GalleryScene {
        scene(
            "actions.card.linear", "Actions: Linear issue",
            [
                card("ready", "An issue with team and priority.") {
                    (ActionsFixtures.linear(), ActionsFixtures.context("Linear"))
                },
                card("holding", "Approved: six seconds to take it back.") {
                    (ActionsFixtures.linear(state: holding(5)), ActionsFixtures.context("Linear"))
                },
                card("done", "Created, with its key and link.") {
                    (
                        ActionsFixtures.linear(
                            state: ActionsFixtures.receipt(
                                "Created CRM-88", "Założono CRM-88",
                                link: ("Open in Linear", "Otwórz w Linear"))),
                        ActionsFixtures.context("Linear")
                    )
                },
                card("own-task", "The user's own issue: they are on the card and not in the description.") {
                    assigned("Person", "Osoba", to: ["Anna Nowak"])
                },
                card("shared-task", "The user and somebody else: only the other name goes into the description.") {
                    assigned(
                        "Person (in the description, without you)", "Osoba (w opisie, bez Ciebie)",
                        to: ["Anna Nowak", "Marek Lis"])
                },
            ])
    }

    private static func said(_ english: String, _ polish: String, at startMs: Int) -> ActionSaid {
        ActionSaid(
            speaker: "Marek Lis",
            quote: ActionQuote(text: ActionsFixtures.text(english, polish), startMs: startMs))
    }

    private static func assigned(
        _ english: String, _ polish: String, to names: [String]
    ) -> (ActionItem, ActionCardContext) {
        var item = ActionsFixtures.linear()
        item.fields.append(
            ActionsFixtures.field(
                "assignee", english, polish, .people, .people(names.map { ActionPerson(name: $0) })))
        item.viaLine = ActionsFixtures.connectorVias["linear"]?.ownTask ?? item.viaLine
        return (item, ActionsFixtures.context("Linear"))
    }

    // MARK: - Who

    private static var cardOtherSpeaker: GalleryScene {
        scene(
            "actions.card.other-speaker", "Actions: asked by somebody else",
            [
                card("needs-you", "Somebody else asked: the address from their words is not filled in.") {
                    (ActionsFixtures.guardMail(), ActionsFixtures.mailContext())
                },
                card("missing-address", "Approve with the recipient empty: the field says what is missing.") {
                    var context = ActionsFixtures.mailContext()
                    context.invalidFields = [ActionFieldID(rawValue: "to")]
                    return (ActionsFixtures.guardMail(), context)
                },
            ])
    }

    private static var cardUnsure: GalleryScene {
        scene(
            "actions.card.unsure", "Actions: who will do it",
            [
                card("asked", "Two people could have taken the task: the card asks.") {
                    (ActionsFixtures.unsure(), ActionsFixtures.jiraContext())
                },
                card("room-nobody-named", "One microphone, nobody named: the user is the only one to pick.") {
                    let speaker = ActionSpeaker(
                        name: ActionsFixtures.text("Speaker 1", "Mówca 1"), role: .unsure,
                        candidates: [ActionsFixtures.selfCandidate])
                    return (ActionsFixtures.unsure(speaker: speaker), ActionsFixtures.jiraContext())
                },
                card("unanswered", "Approve before the answer: the question is marked.") {
                    var context = ActionsFixtures.jiraContext()
                    context.needsOwnerAnswer = true
                    return (ActionsFixtures.unsure(), context)
                },
                card("answered", "Answered: the assignee follows the answer.") {
                    (ActionsFixtures.unsure(chosen: ActionsFixtures.marekCandidate.id), ActionsFixtures.jiraContext())
                },
            ])
    }

    private static var cardNeedsYou: GalleryScene {
        scene(
            "actions.card.needs-you", "Actions: which person, a file, an assumed speaker",
            [
                card("which", "Two people carry that name: which one?") {
                    var context = ActionsFixtures.mailContext()
                    context.recipientChoice = ActionRecipientChoice(
                        name: "Sigrid", field: ActionFieldID(rawValue: "to"), candidates: ActionsFixtures.sigrids)
                    return (ActionsFixtures.routePlan(), context)
                },
                card("which-chosen", "Chosen: the card is ready.") {
                    var context = ActionsFixtures.mailContext()
                    context.recipientChoice = ActionRecipientChoice(
                        name: "Sigrid", field: ActionFieldID(rawValue: "to"), candidates: ActionsFixtures.sigrids,
                        chosen: ActionsFixtures.sigrids[0])
                    return (ActionsFixtures.routePlan(to: ActionsFixtures.sigrids[0]), context)
                },
                card("file", "A file was promised: only a draft, the file is added by hand.") {
                    var context = ActionsFixtures.mailContext()
                    context.missingFile = ActionsFixtures.text("the route plan", "plan tras")
                    return (
                        ActionsFixtures.routePlan(to: ActionsFixtures.sigrids[0], attachment: true), context
                    )
                },
                card("two-matters", "Two lists of people: maybe two things, and To has who is on both.") {
                    var item = ActionsFixtures.routePlan(to: ActionsFixtures.sigrids[0])
                    let people = [ActionsFixtures.sigrids[0].name, "Ingrid Halvorsen"]
                    item.questions = [ActionQuestion(kind: .maybeTwoMatters, names: people)]
                    item.state = .needsYou
                    var context = ActionsFixtures.mailContext()
                    context.mergedPeople = people
                    return (item, context)
                },
                card("two-matters-all", "Everybody named is in To: it asks whether it goes to all of them.") {
                    let both = [
                        ActionsFixtures.sigrids[0],
                        ActionPerson(name: "Ingrid Halvorsen", address: "ingrid@example.com"),
                    ]
                    var item = ActionsFixtures.routePlan(to: both[0])
                    item.fields[0].value = .people(both)
                    item.questions = [
                        ActionQuestion(kind: .maybeTwoMatters, names: both.map(\.name), quoteNamesNobodyElse: true)
                    ]
                    item.state = .needsYou
                    var context = ActionsFixtures.mailContext()
                    context.mergedPeople = both.map(\.name)
                    context.quoteNamesNobodyElse = true
                    return (item, context)
                },
                card("two-matters-quoted", "The quote names somebody who is not in To: the title says so.") {
                    var item = ActionsFixtures.routePlan(
                        to: ActionsFixtures.sigrids[0],
                        said: ActionsFixtures.text(
                            "I’ll send Sigrid and Ingrid the route plan.", "Wyślę Sigrid i Ingrid plan tras."))
                    let people = [ActionsFixtures.sigrids[0].name, "Ingrid Halvorsen"]
                    item.questions = [
                        ActionQuestion(kind: .maybeTwoMatters, names: people, quoteNamesSomebodyElse: true)
                    ]
                    item.state = .needsYou
                    var context = ActionsFixtures.mailContext()
                    context.mergedPeople = people
                    context.quoteNamesSomebodyElse = true
                    return (item, context)
                },
                card("assumed-speaker", "One microphone, two voices: confirm before approving.") {
                    var context = ActionsFixtures.jiraContext()
                    context.speakerReview = .assumed(assignee: "Anna Nowak")
                    return (ActionsFixtures.assumedSpeaker(confirmed: false), context)
                },
                card("confirmed-speaker", "Confirmed: the card is ready.") {
                    var context = ActionsFixtures.jiraContext()
                    context.speakerReview = .confirmed
                    return (ActionsFixtures.assumedSpeaker(confirmed: true), context)
                },
            ])
    }

    // MARK: - One click

    /// The four looks of one card's main button, side by side in the gallery: full, tinted twice, full again.
    private static var cardTinted: GalleryScene {
        scene(
            "actions.card.tinted", "Actions: the main button of a card that asks",
            [
                card("ready", "Ready: the button is full.") {
                    (ActionsFixtures.linear(), ActionsFixtures.context("Linear"))
                },
                card("waits-for-a-person", "It asks who it is for: tinted, a press shows the question.") {
                    let field = ActionFieldID(rawValue: "assignee")
                    var item = ActionsFixtures.linear(state: .needsYou)
                    item.fields.append(ActionsFixtures.field("assignee", "Person", "Osoba", .people, .people([])))
                    item.questions = [ActionQuestion(kind: .owner, field: field)]
                    var context = ActionsFixtures.context("Linear")
                    context.fieldQuestions[field] = ActionStrings.unsureNeedWho
                    return (item, context)
                },
                card("no-team", "No team picked: tinted.") {
                    unpicked(
                        ActionsFixtures.linear(state: .needsYou), context: ActionsFixtures.context("Linear"),
                        field: ActionsFixtures.field(
                            "team", "Team", "Zespół", .choice, .empty, required: true, editable: false,
                            hint: ActionsFixtures.resource(
                                "Choose a team in Settings → Meetings.",
                                "Wybierz zespół w Ustawieniach → Spotkania.")))
                },
                card("confirm", "One proposal the button names: full.") {
                    let field = ActionFieldID(rawValue: "due")
                    var item = ActionsFixtures.linear(state: .needsYou)
                    item.fields.append(
                        ActionField(
                            id: field, label: .verbatim(ActionsFixtures.text("Due date", "Termin")), type: .date,
                            value: .date(.day(year: 2027, month: 11, day: 19))))
                    item.questions = [ActionQuestion(kind: .unconfirmedDate, field: field)]
                    var context = ActionsFixtures.context("Linear")
                    context.fieldQuestions[field] = ActionStrings.dayText
                    context.confirmableFields = [field]
                    context.noDayFields = [field]
                    return (item, context)
                },
            ])
    }

    private static var cardOneClick: GalleryScene {
        scene(
            "actions.card.one-click", "Actions: one proposal, one click",
            [
                card("day", "The only question is the day: the button confirms it and creates the issue.") {
                    var item = ActionsFixtures.jira()
                    let field = ActionFieldID(rawValue: "due")
                    let value = ActionValue.date(.day(year: 2027, month: 11, day: 19))
                    if let index = item.fields.firstIndex(where: { $0.id == field }) {
                        item.fields[index].value = value
                    } else {
                        item.fields.append(
                            ActionField(id: field, label: .verbatim("Due date"), type: .date, value: value))
                    }
                    item.questions = [ActionQuestion(kind: .unconfirmedDate, field: field)]
                    item.state = .needsYou
                    var context = ActionsFixtures.jiraContext()
                    context.fieldQuestions[field] = ActionStrings.dayText
                    context.confirmableFields = [field]
                    context.noDayFields = [field]
                    return (item, context)
                },
                card("person", "The only question is the person, shown with the address.") {
                    let person = ActionsFixtures.sigrids[0]
                    var item = ActionsFixtures.routePlan(to: person)
                    let to = ActionFieldID(rawValue: "to")
                    item.questions = [
                        ActionQuestion(kind: .unconfirmedPerson, field: to, names: [person.name], isSuggestion: true)
                    ]
                    item.state = .needsYou
                    var context = ActionsFixtures.mailContext()
                    context.fieldQuestions[to] = ActionStrings.personSuggested(person.name)
                    context.confirmableFields = [to]
                    context.suggestedFields = [to]
                    return (item, context)
                },
                card("file-ready", "The switch of question 88 on: ready, a draft only, the button names the file.") {
                    var item = ActionsFixtures.routePlan(to: ActionsFixtures.sigrids[0], attachment: true)
                    let file = ActionsFixtures.text("the route plan", "plan tras")
                    item.questions = [ActionQuestion(kind: .missingFile, names: [file])]
                    item.state = .ready
                    var context = ActionsFixtures.mailContext()
                    context.missingFile = file
                    return (item, context)
                },
            ])
    }

    // MARK: - What the card asks and what the app says

    /// A ticket with nobody on it, with so many of the meeting's people suggested under its question.
    @MainActor private static func offeredOwner(_ count: Int) -> (ActionItem, ActionCardContext) {
        let field = ActionFieldID(rawValue: "assignee")
        let people = [
            ActionSpeaker.Candidate(id: "2", name: "Marek Lis"),
            ActionSpeaker.Candidate(id: "3", name: "Ingrid Halvorsen"),
            ActionSpeaker.Candidate(id: "1", name: "Anna Nowak", isSelf: true),
        ]
        var context = ActionsFixtures.jiraContext()
        context.fieldQuestions[field] =
            count == 2
            ? ActionStrings.ownerEither(people[0].name, people[1].name) : ActionStrings.ownerSuggested(people[0].name)
        context.fieldCandidates[field] = people
        context.suggestedCandidates[field] = count
        context.noPersonFields = [field]
        var item = ActionsFixtures.jira()
        if let index = item.fields.firstIndex(where: { $0.id == field }) { item.fields[index].value = .people([]) }
        item.state = .needsYou
        return (item, context)
    }

    /// A ticket whose voice is known and whose name is not, with the switch of that button on.
    @MainActor private static func unnamedVoice() -> (ActionItem, ActionCardContext) {
        let field = ActionFieldID(rawValue: "assignee")
        let (item, offered) = offeredOwner(1)
        var context = offered
        context.namesVoices = true
        context.fieldQuestions[field] = ActionStrings.ownerSuggested("Mówca 3")
        context.fieldCandidates[field]?[0] = ActionSpeaker.Candidate(id: "2", name: "Mówca 3", unnamedVoice: 3)
        return (item, context)
    }

    private static var cardAsks: GalleryScene {
        func mail(
            _ id: String, _ summary: String, _ make: @escaping @MainActor @Sendable (inout ActionCardContext) -> Void
        ) -> GalleryState {
            card(id, summary) {
                var context = ActionsFixtures.mailContext()
                make(&context)
                var item = ActionsFixtures.mail()
                item.state = .needsYou
                return (item, context)
            }
        }
        func day(_ id: String, _ summary: String, suggested: Bool) -> GalleryState {
            card(id, summary) {
                var context = ActionsFixtures.jiraContext()
                var item = ActionsFixtures.jira()
                let field = ActionFieldID(rawValue: "due")
                let value = ActionValue.date(.day(year: 2027, month: 11, day: 19))
                if let index = item.fields.firstIndex(where: { $0.id == field }) {
                    item.fields[index].value = suggested ? value : .empty
                } else {
                    item.fields.append(
                        ActionField(
                            id: field, label: .verbatim("Due date"), type: .date, value: suggested ? value : .empty))
                }
                context.fieldQuestions[field] = suggested ? ActionStrings.dayText : ActionStrings.dayUnknown
                if suggested {
                    context.confirmableFields = [field]
                    context.suggestedFields.insert(field)
                }
                context.noDayFields = [field]
                item.state = .needsYou
                return (item, context)
            }
        }
        let to = ActionFieldID(rawValue: "to")
        return scene(
            "actions.card.asks", "Actions: what a card asks and what an app says",
            [
                mail("person", "Is this the right person? Confirm it, or change the list.") { context in
                    context.fieldQuestions[to] = ActionStrings.personText
                    context.confirmableFields = [to]
                },
                mail("person-named", "Somebody was left out and their name is known.") { context in
                    context.fieldQuestions[to] = ActionStrings.personLeftOut("Kasia")
                    context.confirmableFields = [to]
                },
                card("person-suggested", "A name Lintel heard badly stands in the list, with no address.") {
                    let to = ActionFieldID(rawValue: "to")
                    var context = ActionsFixtures.mailContext()
                    context.fieldQuestions[to] = [
                        ActionStrings.personSuggested("Ingrid"), ActionStrings.addressNeeded("Ingrid"),
                    ].joined(separator: " ")
                    context.confirmableFields = [to]
                    context.suggestedFields = [to]
                    var item = ActionsFixtures.routePlan(to: ActionPerson(name: "Ingrid"))
                    item.state = .needsYou
                    return (item, context)
                },
                card("owner-suggested", "A person for the task that Lintel only suggests: take them, or pick.") {
                    let field = ActionFieldID(rawValue: "assignee")
                    var context = ActionsFixtures.jiraContext()
                    context.fieldQuestions[field] = ActionStrings.ownerSuggested("Marek Lis")
                    context.confirmableFields = [field]
                    context.suggestedFields = [field]
                    context.noPersonFields = [field]
                    context.fieldCandidates[field] = [
                        ActionSpeaker.Candidate(id: "2", name: "Marek Lis"),
                        ActionSpeaker.Candidate(id: "1", name: "Anna Nowak", isSelf: true),
                    ]
                    var item = ActionsFixtures.jira()
                    item.state = .needsYou
                    return (item, context)
                },
                card("owner-offered", "Lintel means one person and writes nobody in: take them, or somebody else.") {
                    offeredOwner(1)
                },
                card("owner-either", "Two people may be meant: both as equals, the field empty.") {
                    offeredOwner(2)
                },
                card("owner-voice", "A voice with no name took it (the switch is off in the app): name them.") {
                    unnamedVoice()
                },
                card("owner-none", "Answered with No Person: nobody on the ticket, and it is ready.") {
                    var item = ActionsFixtures.jira()
                    let field = ActionFieldID(rawValue: "assignee")
                    if let index = item.fields.firstIndex(where: { $0.id == field }) {
                        item.fields[index].value = .people([])
                    }
                    return (item, ActionsFixtures.jiraContext())
                },
                card("time-suggested", "An hour Lintel only suggests stands with its day: one button takes both.") {
                    let when = ActionFieldID(rawValue: "when")
                    var context = ActionsFixtures.localEventContext()
                    context.fieldQuestions[when] = ActionStrings.timeSuggested
                    context.confirmableFields = [when]
                    context.suggestedTimeFields = [when]
                    context.suggestedFields = [when]
                    var item = ActionsFixtures.eventOnThisMac()
                    item.state = .needsYou
                    return (item, context)
                },
                day("day-suggested", "A day Lintel isn't sure of: take it, change it, or none.", suggested: true),
                day("day-unknown", "No day could be told: pick one, or none.", suggested: false),
                mail("address", "No address for a person of the list.") { context in
                    context.fieldQuestions[to] = ActionStrings.addressNeeded("Ingrid")
                },
                card("whose-task", "Nobody was named: the meeting's people, none picked.") {
                    var context = ActionsFixtures.jiraContext()
                    let field = ActionFieldID(rawValue: "assignee")
                    context.fieldQuestions[field] = ActionStrings.unsureNeedWho
                    context.noPersonFields = [field]
                    // In the app's order: who said the quote, then whom it names, then the rest.
                    context.fieldCandidates[field] = [
                        ActionSpeaker.Candidate(id: "2", name: "Marek Lis"),
                        ActionSpeaker.Candidate(id: "1", name: "Anna Nowak", isSelf: true),
                        ActionSpeaker.Candidate(id: "3", name: "Ingrid Halvorsen"),
                    ]
                    var item = ActionsFixtures.jira()
                    if let index = item.fields.firstIndex(where: { $0.id == field }) {
                        item.fields[index].value = .people([])
                    }
                    item.state = .needsYou
                    return (item, context)
                },
                mail("claim", "The text says it is done already.") { context in
                    context.fieldQuestions[ActionFieldID(rawValue: "body")] = ActionStrings.claimText
                },
                mail("withdrawn", "The promise was taken back in the meeting, and these are the words.") { context in
                    context.promiseWithdrawn = true
                    context.askedWords = said(
                        "Actually, don’t send anything yet. Ingrid wants to talk to her board first.",
                        "Jednak nic jeszcze nie wysyłaj. Ingrid chce najpierw porozmawiać z zarządem.", at: 1_935_000)
                },
                card("withdrawn-day", "Taken back or not, and the day that was said is only suggested.") {
                    var context = ActionsFixtures.localEventContext()
                    context.promiseWithdrawn = true
                    context.askedWords = said(
                        "Scratch that note then, I won't email them at all.",
                        "To tej notatki nie piszę, w ogóle do nich nie piszę.", at: 1_935_000)
                    let when = ActionFieldID(rawValue: "when")
                    context.fieldQuestions[when] = ActionStrings.dayText
                    context.confirmableFields = [when]
                    context.suggestedFields = [when]
                    var item = ActionsFixtures.eventOnThisMac()
                    item.state = .needsYou
                    return (item, context)
                },
                card("title-from-quote", "The title had a number nobody said: the quote stands in its place.") {
                    var context = ActionsFixtures.mailContext()
                    let subject = ActionFieldID(rawValue: "subject")
                    context.fieldQuestions[subject] = ActionStrings.checkText
                    context.confirmableFields = [subject]
                    var item = ActionsFixtures.mail(
                        subject: ActionsFixtures.text(
                            "Great. I’ll send you a short recap today.",
                            "Świetnie. Wyślę Ci dziś krótkie podsumowanie."))
                    item.state = .needsYou
                    return (item, context)
                },
                mail("unchecked-number", "The text has a number nobody said: the card names it.") { context in
                    context.fieldQuestions[ActionFieldID(rawValue: "body")] = ActionStrings.checkNumbers(["12"])
                    context.confirmableFields = [ActionFieldID(rawValue: "body")]
                },
                mail("condition", "The promise has a condition, and these are the words.") { context in
                    context.conditionUnconfirmed = true
                    context.askedWords = said(
                        "only if the price stays as quoted", "tylko jeśli cena zostaje jak w ofercie", at: 761_000)
                },
                mail("condition-no-words", "A condition whose words Lintel cannot point at: the way to the transcript.")
                { context in
                    context.conditionUnconfirmed = true
                },
                mail("model-this-mac", "A model on this Mac wrote the card: the user checks it first.") { context in
                    context.uncheckedModel = .modelOnThisMac
                },
                mail("model-server", "A model on the user's server wrote the card.") { context in
                    context.uncheckedModel = .modelOnServer
                },
                card("account-changed", "The account changed: the card waits for a new approval.") {
                    var item = ActionsFixtures.mail()
                    item.notice = ActionsFixtures.resource(
                        "The account changed. Check the card and approve it again.",
                        "Konto się zmieniło. Sprawdź kartę i zatwierdź ją ponownie.")
                    return (item, ActionsFixtures.mailContext())
                },
                card("calendar-denied", "macOS refused access to Calendar.") {
                    var context = ActionsFixtures.context("Calendar")
                    context.accessDenied = true
                    context.hasCalendarAccount = false
                    return (ActionsFixtures.failed(ActionsFixtures.eventMine(), .forbidden), context)
                },
                card("no-calendar", "No default calendar in the Calendar app.") {
                    var context = ActionsFixtures.context("Calendar")
                    context.hasCalendarAccount = false
                    let failure = ActionFailure.needsField(ActionFieldID(rawValue: "calendar"))
                    return (ActionsFixtures.failed(ActionsFixtures.eventMine(), failure), context)
                },
                card("can-undo", "Created, and it can be taken back.") {
                    var item = ActionsFixtures.jira(
                        state: ActionsFixtures.receipt(
                            "Created SALES-142", "Założono SALES-142", link: ("Open in Jira", "Otwórz w Jirze")))
                    item.canUndo = true
                    return (item, ActionsFixtures.jiraContext())
                },
                card("undo-failed", "Undo did not work: the card says so and stays done.") {
                    var item = ActionsFixtures.jira(
                        state: ActionsFixtures.receipt("Created SALES-142", "Założono SALES-142"))
                    item.canUndo = true
                    var context = ActionsFixtures.jiraContext()
                    context.undoFailure = ActionStrings.undoFailed
                    return (item, context)
                },
            ])
    }

    // MARK: - Connection and errors

    private static var cardNotConnected: GalleryScene {
        scene(
            "actions.card.not-connected", "Actions: app not connected",
            [
                card("jira", "Jira is not connected: Connect, or copy the text.") {
                    (
                        ActionsFixtures.failed(ActionsFixtures.jira(), .notConnected),
                        ActionsFixtures.jiraContext()
                    )
                }
            ])
    }

    private static var cardExpired: GalleryScene {
        scene(
            "actions.card.expired", "Actions: sign-in expired",
            [
                card("mail", "The sign-in ended: sign in again, the draft is kept.") {
                    (
                        ActionsFixtures.failed(ActionsFixtures.mail(), .signInExpired),
                        ActionsFixtures.mailContext()
                    )
                }
            ])
    }

    private static func failure(
        _ id: String, _ summary: String, _ failure: ActionFailure, component: Bool = false
    ) -> GalleryState {
        card(id, summary, includesLarge: false) {
            let value: ActionValue? = component ? .empty : nil
            return (
                ActionsFixtures.failed(ActionsFixtures.jira(component: value), failure),
                ActionsFixtures.jiraContext()
            )
        }
    }

    private static var cardError: GalleryScene {
        scene(
            "actions.card.error", "Actions: every error",
            [
                card("offline", "No connection: the email is kept.") {
                    (ActionsFixtures.failed(ActionsFixtures.mail(), .offline), ActionsFixtures.mailContext())
                },
                failure("offline-ticket", "No connection on a ticket.", .offline),
                failure(
                    "needs-field", "The app requires a field: it is marked red.",
                    .needsField(ActionFieldID(rawValue: "component")), component: true),
                failure("rate-limited", "Too many requests.", .rateLimited),
                failure("timeout", "No answer and nothing was sent.", .timeout),
                failure("forbidden", "No permission.", .forbidden),
                failure("not-found", "The project is gone.", .notFound),
                failure("rejected", "The app rejected the request.", .rejected),
                failure("server-error", "The app failed.", .serverError),
                failure("schema-changed", "The app changed its form.", .schemaChanged),
                failure(
                    "unsupported-field", "A required field Lintel cannot fill.",
                    .unsupportedField("Story points")),
                failure("unsupported", "The app cannot do this.", .unsupported),
                failure("unknown-outcome", "Sent, but no answer: check before trying again.", .unknownOutcome),
            ])
    }

    /// What the source hands over after a try with no answer: the outcome, the warning of that try and, for an email,
    /// the question about the Sent folder.
    private static var cardNoAnswer: GalleryScene {
        scene(
            "actions.card.no-answer", "Actions: no answer",
            [
                card("mail", "An email with no answer: check the Sent folder; no button sends it.") {
                    var item = ActionsFixtures.mail(state: .unknownOutcome)
                    item.unconfirmedEarlierTry = true
                    item.questions = [ActionQuestion(kind: .unconfirmedSend)]
                    // The Google connector names no address to open, so its card has no "Open" button.
                    item.appLink = nil
                    var context = ActionsFixtures.mailContext()
                    context.appName = "Google"
                    return (item, context)
                },
                card("ticket", "A ticket with no answer: trying again only looks; a button says it is not there.") {
                    var item = ActionsFixtures.failed(ActionsFixtures.jira(), .unknownOutcome)
                    item.unconfirmedEarlierTry = true
                    item.questions = [ActionQuestion(kind: .unconfirmedIssue)]
                    return (item, ActionsFixtures.jiraContext())
                },
            ])
    }

    // MARK: - Forms from a schema

    private static var cardSchemaNative: GalleryScene {
        scene(
            "actions.card.schema-native", "Actions: the app changed its form",
            [
                card("linear", "The Linear card redrawn as a standard form with the new required field.") {
                    var item = ActionsFixtures.linear(
                        layout: .dynamic(toolTitle: "save_issue", replacesNative: true), cycle: true)
                    if let index = item.fields.firstIndex(where: { $0.id.rawValue == "cycle" }) {
                        item.fields[index].isRequired = true
                    }
                    item.state = .needsYou
                    return (item, ActionsFixtures.context("Linear"))
                }
            ])
    }

    private static var cardDynamic: GalleryScene {
        scene(
            "actions.card.dynamic", "Actions: a form from a tool's schema",
            [
                card("all-types", "Every field type; a required number nobody said is empty.") {
                    (ActionsFixtures.sheetLead(), ActionsFixtures.context("Zapier"))
                },
                card("holding", "Approved: ten seconds before the tool runs.", includesLarge: false) {
                    (ActionsFixtures.sheetLead(deal: 48_000, state: holding(8)), ActionsFixtures.context("Zapier"))
                },
                card("long", "Many fields: the empty optional ones are folded away.") {
                    (ActionsFixtures.trello(), ActionsFixtures.context("Make"))
                },
                card("long-open", "The folded fields open, with two Lintel cannot fill.", includesLarge: false) {
                    var context = ActionsFixtures.context("Make")
                    context.showsAllFields = true
                    return (ActionsFixtures.trello(), context)
                },
                card("vendor-ai", "A field the vendor's assistant reads carries a warning.") {
                    (ActionsFixtures.zapierDraft(), ActionsFixtures.context("Zapier"))
                },
            ])
    }

    private static var cardZapierSuggestion: GalleryScene {
        func state(
            _ id: String, _ summary: String, notYetEnabled: Bool,
            _ value: @escaping @MainActor @Sendable () -> ActionState
        ) -> GalleryState {
            card(id, summary, includesLarge: false) {
                (
                    ActionsFixtures.suggestion(notYetEnabled: notYetEnabled, state: value()),
                    ActionsFixtures.context("Zapier")
                )
            }
        }
        return scene(
            "actions.card.zapier-suggestion", "Actions: a Zapier suggestion",
            [
                state("not-on", "Not on in Zapier yet: approving turns it on and runs it.", notYetEnabled: true) {
                    .ready
                },
                state("on", "Already on.", notYetEnabled: false) { .ready },
                state("holding", "Ten seconds; Undo turns nothing on.", notYetEnabled: true) {
                    holding(8)
                },
                card("done", "Done through Zapier.", includesLarge: false) {
                    (
                        ActionsFixtures.suggestion(
                            notYetEnabled: false,
                            state: ActionsFixtures.receipt(
                                "Done in Notion through Zapier", "Zrobione w Notion przez Zapiera",
                                link: ("Open in Zapier", "Otwórz w Zapierze"))),
                        ActionsFixtures.context("Zapier")
                    )
                },
            ])
    }

    private static var cardWebhook: GalleryScene {
        func context(_ count: Int, destination: String? = nil) -> ActionCardContext {
            var context = ActionsFixtures.jiraContext()
            context.automations = Array(ActionsFixtures.automations.prefix(count))
            context.automationDestination = destination
            return context
        }
        return scene(
            "actions.card.webhook", "Actions: send to an automation",
            [
                card("one", "One webhook: its own button.") { (ActionsFixtures.jira(), context(1)) },
                card("several", "Several webhooks: a menu of names.") { (ActionsFixtures.jira(), context(3)) },
                card("holding", "Approved for a webhook: ten seconds.") {
                    (ActionsFixtures.jira(state: holding(8)), context(1, destination: "Sales Zap"))
                },
                card("done", "Sent to the automation.") {
                    (
                        ActionsFixtures.jira(
                            state: ActionsFixtures.receipt(
                                "Sent to Sales Zap at 11:52", "Wysłano do: Sales Zap o 11:52")),
                        context(1, destination: "Sales Zap")
                    )
                },
            ])
    }

    private static var cardReminders: GalleryScene {
        scene(
            "actions.card.reminders", "Actions: Reminders",
            [
                card("ready", "A reminder with a day, in your list.") {
                    (ActionsFixtures.reminder(), ActionsFixtures.remindersContext())
                },
                card("no-day", "Nobody said when: no day.") {
                    (ActionsFixtures.reminder(dated: false), ActionsFixtures.remindersContext())
                },
                card("access-denied", "macOS refused access to Reminders.") {
                    var context = ActionsFixtures.remindersContext()
                    context.accessDenied = true
                    return (ActionsFixtures.reminder(), context)
                },
                card("done", "Added.") {
                    (
                        ActionsFixtures.reminder(
                            state: ActionsFixtures.receipt(
                                "Added to Reminders", "Dodano do Przypomnień",
                                link: ("Open in Reminders", "Otwórz w Przypomnieniach"))),
                        ActionsFixtures.remindersContext()
                    )
                },
            ])
    }
}
#endif
