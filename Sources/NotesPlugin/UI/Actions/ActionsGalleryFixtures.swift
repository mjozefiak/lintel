#if DEBUG
import Foundation
import LintelKit
import LintelUI

/// DEBUG only: the invented meetings of the actions scenes (the approved prototype's), in the language of the
/// process. The people, companies and addresses do not exist.
enum ActionsFixtures {
    @MainActor static var isPolish: Bool { GalleryRenderer.processLanguage == "pl" }

    @MainActor static func text(_ english: String, _ polish: String) -> String { isPolish ? polish : english }

    @MainActor static func resource(_ english: String, _ polish: String) -> LocalizedStringResource {
        "\(text(english, polish))"
    }

    // MARK: - Time

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    /// Tuesday 24 November 2026, after the client call.
    static let now = date(2026, 11, 24, 11, 52)

    @MainActor static var format: ActionFormatting {
        ActionFormatting(
            locale: Locale(identifier: isPolish ? "pl_PL" : "en_GB"),
            timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt)
    }

    // MARK: - People and accounts

    static let ingrid = ActionPerson(name: "Ingrid Halvorsen", address: "ingrid.halvorsen@nordlys.example")
    static let marek = ActionPerson(name: "Marek Lis", address: "marek.lis@brightline.example")
    static let account = ActionAccount(
        id: "google:anna", connectorID: ConnectorID(rawValue: "google"), appName: "Google",
        address: "anna.nowak@brightline.example")

    @MainActor static var you: ActionSpeaker { ActionSpeaker(name: text("You", "Ty"), role: .`self`) }

    // MARK: - Meetings

    static let nordlys = NoteKey(pluginID: "meetings", id: "nordlys")

    // MARK: - Building blocks

    @MainActor static func field(
        _ id: String, _ english: String, _ polish: String, _ type: ActionFieldType, _ value: ActionValue,
        required: Bool = false, editable: Bool = true, vendorAI: Bool = false,
        hint: LocalizedStringResource? = nil,
        constraints: ActionFieldConstraints = ActionFieldConstraints()
    ) -> ActionField {
        ActionField(
            id: ActionFieldID(rawValue: id), label: .verbatim(text(english, polish)), type: type, value: value,
            isRequired: required, isEditable: editable, isVendorAI: vendorAI, hint: hint, constraints: constraints)
    }

    static func choice(_ title: String) -> ActionValue { .choice(ActionChoice(id: title, title: title)) }

    @MainActor static func item(
        _ id: String, note: NoteKey = nordlys, kind: ActionKind, connector: String, title: String,
        quote: String, speaker: ActionSpeaker, fields: [ActionField], layout: ActionCardLayout? = nil,
        via: LocalizedStringResource, state: ActionState = .ready, isEdited: Bool = false, task: Int? = nil
    ) -> ActionItem {
        ActionItem(
            key: ActionKey(pluginID: "meetings", id: id), noteKey: note, kind: kind,
            connectorID: ConnectorID(rawValue: connector), title: title,
            quote: ActionQuote(text: quote, startMs: 60_000), speaker: speaker, fields: fields,
            layout: layout ?? .native(kind), viaLine: via, revision: "1", state: state, isEdited: isEdited,
            taskRef: task.map { ActionTaskRef(ordinal: $0, textHash: id) }, createdAt: now)
    }

    @MainActor static func context(_ appName: String) -> ActionCardContext {
        var context = ActionCardContext(appName: appName)
        context.now = now
        context.format = format
        return context
    }

    @MainActor static func mailContext() -> ActionCardContext {
        var context = context("Gmail")
        context.account = account
        return context
    }

    @MainActor static func noMailContext() -> ActionCardContext {
        var context = context("Mail")
        context.canConnectGoogle = true
        return context
    }

    // MARK: - Mail

    @MainActor static func mail(
        state: ActionState = .ready, isEdited: Bool = false, subject: String? = nil
    ) -> ActionItem {
        item(
            "recap", kind: .mail, connector: "google",
            title: text("Email Ingrid a recap", "Mail do Ingrid z podsumowaniem"),
            quote: text(
                "Great. I’ll send you a short recap today.", "Świetnie. Wyślę Ci dziś krótkie podsumowanie."),
            speaker: you,
            fields: [
                field("to", "To", "Do", .people, .people([ingrid]), required: true),
                field(
                    "subject", "Subject", "Temat", .text,
                    .text(subject ?? text("Recap: we start on 12 January", "Podsumowanie: startujemy 12 stycznia")),
                    required: true),
                field(
                    "body", "Message", "Treść", .longText,
                    .longText(
                        text(
                            "Hi Ingrid,\n\nThanks for today. A short recap:\n– We start on 12 January.\n– The price stays as quoted.\n– Marek sends you the service levels by Wednesday.\n\nI’ll send the invite for the kick-off separately.\n\nBest,\nAnna",
                            "Cześć Ingrid,\n\ndziękuję za dzisiejszą rozmowę. Krótko podsumowuję:\n– startujemy 12 stycznia,\n– cena zostaje jak w ofercie,\n– Marek prześle Ci poziomy usług do środy.\n\nZaproszenie na spotkanie startowe wyślę osobno.\n\nPozdrawiam\nAnna"
                        )), required: true),
            ],
            via: resource(
                "Sends from anna.nowak@brightline.example (Google).",
                "Wysyłka z anna.nowak@brightline.example (Google)."),
            state: state, isEdited: isEdited, task: 1)
    }

    // MARK: - Calendar

    static func range(_ day: Date, _ start: Int, _ end: Int) -> ActionValue {
        .timeRange(
            ActionTimeRange(
                start: day.addingTimeInterval(TimeInterval(start - 12) * 3600),
                end: day.addingTimeInterval(TimeInterval(end - 12) * 3600)))
    }

    @MainActor static func eventGuests(state: ActionState = .ready) -> ActionItem {
        item(
            "kickoff", kind: .event, connector: "google",
            title: text("Set up the kick-off on 12 January", "Spotkanie startowe 12 stycznia"),
            quote: text(
                "January works. Let’s put the kick-off on the 12th at ten, with Marek.",
                "Styczeń pasuje. Umówmy start na dwunastego o dziesiątej, z Markiem."),
            speaker: you,
            fields: [
                field(
                    "title", "Title", "Tytuł", .text,
                    .text(text("Kick-off: Nordlys Energy", "Start projektu: Nordlys Energy")), required: true),
                field("when", "When", "Kiedy", .timeRange, range(date(2027, 1, 12), 10, 11), required: true),
                field("guests", "Guests", "Goście", .people, .people([ingrid, marek])),
                field("where", "Where", "Gdzie", .text, .text("Google Meet")),
                field(
                    "description", "Description", "Opis", .longText,
                    .longText(
                        text(
                            "Start of the Nordlys Energy project: plan, service levels, who does what in January.",
                            "Start projektu Nordlys Energy: plan, poziomy usług, kto co robi w styczniu."))),
                field("calendar", "Calendar", "Kalendarz", .choice, choice(text("Work", "Praca"))),
            ],
            via: resource(
                "Google sends the invitations from your account.", "Zaproszenia wyśle Google z Twojego konta."),
            state: state, task: 2)
    }

    @MainActor static func eventMine(state: ActionState = .ready, note: NoteKey = nordlys) -> ActionItem {
        item(
            "forecast", note: note, kind: .event, connector: "calendar.mac",
            title: text("Block time for the Q4 forecast", "Zablokować czas na prognozę Q4"),
            quote: text(
                "I’ll block Friday morning for the forecast.", "Zablokuję sobie piątkowy poranek na prognozę."),
            speaker: you,
            fields: [
                field(
                    "title", "Title", "Tytuł", .text,
                    .text(text("Q4 forecast (focus)", "Prognoza Q4 (skupienie)")), required: true),
                field("when", "When", "Kiedy", .timeRange, range(date(2026, 11, 27), 9, 11), required: true),
                field(
                    "calendar", "Calendar", "Kalendarz", .choice,
                    choice(text("Calendar on this Mac", "Kalendarz na tym Macu"))),
            ],
            via: resource(
                "Goes to Calendar on this Mac. No one else is invited.",
                "Trafi do Kalendarza na tym Macu. Nikt inny nie jest zapraszany."),
            state: state)
    }

    @MainActor static func eventContext() -> ActionCardContext {
        var context = context("Google Calendar")
        context.account = account
        return context
    }

    // MARK: - Tickets

    @MainActor static func jiraFields(
        summary: String, assignee: ActionValue, due: ActionValue, description: String,
        component: ActionValue? = nil
    ) -> [ActionField] {
        var fields = [
            field("project", "Project", "Projekt", .choice, choice("SALES · Sales ops"), required: true),
            field("type", "Type", "Typ", .choice, choice(text("Task", "Zadanie")), required: true),
        ]
        if let component {
            fields.append(field("component", "Component", "Komponent", .choice, component, required: true))
        }
        fields += [
            field("summary", "Summary", "Tytuł", .text, .text(summary), required: true),
            field("assignee", "Assignee", "Osoba", .choice, assignee),
            field("due", "Due", "Termin", .date, due),
            field("description", "Description", "Opis", .longText, .longText(description)),
        ]
        return fields
    }

    @MainActor static var jiraVia: LocalizedStringResource {
        resource(
            "Created in brightline.atlassian.net as you.", "Zakładane w brightline.atlassian.net jako Ty.")
    }

    @MainActor static func jira(
        state: ActionState = .ready, component: ActionValue? = nil,
        speaker: ActionSpeaker = ActionSpeaker(name: "Marek Lis", role: .other), assignee: String = "Marek Lis"
    ) -> ActionItem {
        item(
            "sla", kind: .task, connector: "jira",
            title: text("Ticket: write up the service levels", "Ticket: spisać poziomy usług"),
            quote: text("I’ll write up the service levels by Wednesday.", "Spiszę poziomy usług do środy."),
            speaker: speaker,
            fields: jiraFields(
                summary: text(
                    "Write up the service levels for Nordlys Energy", "Spisać poziomy usług dla Nordlys Energy"),
                assignee: choice(assignee), due: .date(.day(year: 2026, month: 12, day: 2)),
                description: text(
                    "Nordlys Energy needs the service levels in writing before Ingrid Halvorsen signs.",
                    "Nordlys Energy potrzebuje poziomów usług na piśmie, zanim Ingrid Halvorsen podpisze."),
                component: component),
            via: jiraVia, state: state, task: 3)
    }

    @MainActor static func guardMail(state: ActionState = .needsYou) -> ActionItem {
        item(
            "contract", kind: .mail, connector: "google",
            title: text(
                "Email the contract draft to Nordlys’ lawyer", "Mail z projektem umowy do prawnika Nordlys"),
            quote: text(
                "Please send the contract draft to our lawyer, olsen@fjordlaw.example.",
                "Proszę wysłać projekt umowy naszemu prawnikowi, olsen@fjordlaw.example."),
            speaker: ActionSpeaker(name: "Ingrid Halvorsen", role: .other),
            fields: [
                field(
                    "to", "To", "Do", .people, .empty, required: true,
                    hint: resource(
                        "She said an address. Type it here if it’s right.",
                        "Padł adres. Wpisz go tu, jeśli się zgadza.")),
                field(
                    "subject", "Subject", "Temat", .text,
                    .text(text("Contract draft: Nordlys Energy", "Projekt umowy: Nordlys Energy")), required: true),
                field(
                    "body", "Message", "Treść", .longText,
                    .longText(
                        text(
                            "Hello,\n\nIngrid Halvorsen asked me to send you the contract draft for the work starting on 12 January. I will send it as soon as it is ready.\n\nBest regards,\nAnna Nowak",
                            "Dzień dobry,\n\nIngrid Halvorsen poprosiła mnie o przesłanie projektu umowy na prace startujące 12 stycznia. Prześlę go, gdy tylko będzie gotowy.\n\nZ pozdrowieniami\nAnna Nowak"
                        )), required: true),
            ],
            via: resource(
                "Sends from anna.nowak@brightline.example (Google).",
                "Wysyłka z anna.nowak@brightline.example (Google)."),
            state: state, task: 4)
    }

    static let selfCandidate = ActionSpeaker.Candidate(id: "anna", name: "Anna Nowak", isSelf: true)
    static let marekCandidate = ActionSpeaker.Candidate(id: "marek", name: "Marek Lis")

    @MainActor static func unsure(chosen: String? = nil) -> ActionItem {
        item(
            "room", kind: .task, connector: "jira",
            title: text(
                "Ticket: book a room in Bergen for the workshop",
                "Ticket: zarezerwować salę w Bergen na warsztat"),
            quote: text("I’ll book a room in Bergen for the workshop.", "Zarezerwuję salę w Bergen na warsztat."),
            speaker: ActionSpeaker(
                name: "?", role: .unsure, candidates: [selfCandidate, marekCandidate], chosenCandidateID: chosen),
            fields: jiraFields(
                summary: text(
                    "Book a room in Bergen for the Nordlys workshop",
                    "Zarezerwować salę w Bergen na warsztat z Nordlys"),
                assignee: chosen == marekCandidate.id
                    ? choice("Marek Lis") : chosen == nil ? .empty : choice("Anna Nowak"),
                due: .empty,
                description: text(
                    "Room for the January workshop with Nordlys Energy in Bergen.",
                    "Sala na styczniowy warsztat z Nordlys Energy w Bergen.")),
            via: jiraVia, state: chosen == nil ? .needsYou : .ready, task: 5)
    }

    @MainActor static func jiraContext() -> ActionCardContext { context("Jira") }

    @MainActor static func linear(
        state: ActionState = .ready, layout: ActionCardLayout? = nil, cycle: Bool = false, note: NoteKey = nordlys
    ) -> ActionItem {
        var fields = [
            field("team", "Team", "Zespół", .choice, choice("CRM"), required: true),
            field("priority", "Priority", "Priorytet", .choice, choice(text("High", "Wysoki"))),
            field(
                "summary", cycle ? "Title" : "Summary", "Tytuł", .text,
                .text(text("CSV export drops the last row", "Eksport CSV gubi ostatni wiersz")), required: true),
            field(
                "description", "Description", "Opis", .longText,
                .longText(
                    text(
                        "Seen by sales twice this week. Steps: export any list with more than 100 rows.",
                        "Sprzedaż trafiła na to dwa razy w tym tygodniu. Kroki: wyeksportuj dowolną listę z ponad 100 wierszami."
                    ))),
        ]
        if cycle { fields.append(field("cycle", "Cycle", "Cykl", .choice, .empty)) }
        return item(
            "export", note: note, kind: .task, connector: "mcp.linear",
            title: text(
                "Issue: CRM export drops the last row", "Zgłoszenie: eksport z CRM gubi ostatni wiersz"),
            quote: text("I’ll log the export bug for the CRM team.", "Zgłoszę błąd eksportu zespołowi CRM."),
            speaker: you, fields: fields, layout: layout,
            via: resource(
                "Through Linear’s connector. Linear gets exactly these fields.",
                "Przez łącznik Linear. Linear dostaje dokładnie te pola."),
            state: state)
    }

    // MARK: - Results

    @MainActor static func receipt(
        _ english: String, _ polish: String, link: (String, String)? = nil
    ) -> ActionState {
        .done(
            ActionReceiptSummary(
                line: resource(english, polish), completedAt: now,
                link: link.flatMap { titles in
                    ActionLink(title: resource(titles.0, titles.1), url: URL(filePath: "/result"))
                }))
    }

    @MainActor static var sentMail: ActionState {
        receipt("Sent at 11:52", "Wysłano o 11:52", link: ("Open in Gmail", "Otwórz w Gmailu"))
    }

    /// The same five actions after the user went through them: four done, one dismissed.
    @MainActor static func doneItems() -> [ActionItem] {
        [
            mail(state: sentMail),
            eventGuests(
                state: receipt(
                    "Added to Work · 2 invitations sent", "Dodano do kalendarza Praca · wysłano zaproszenia: 2",
                    link: ("Open in Calendar", "Otwórz w Kalendarzu"))),
            jira(
                state: receipt(
                    "Created SALES-142", "Założono SALES-142", link: ("Open in Jira", "Otwórz w Jirze"))),
            guardMail(state: .dismissed),
            {
                var room = unsure(chosen: marekCandidate.id)
                room.state = receipt(
                    "Created SALES-143", "Założono SALES-143", link: ("Open in Jira", "Otwórz w Jirze"))
                return room
            }(),
        ]
    }

    // MARK: - The meeting's list

    /// The five actions of the client call, in card order.
    @MainActor static func nordlysItems() -> [ActionItem] {
        [mail(), eventGuests(), jira(), guardMail(), unsure()]
    }

    @MainActor static func nordlysContexts(
        _ items: [ActionItem], mailConnected: Bool = true
    ) -> [ActionKey: ActionCardContext] {
        var contexts: [ActionKey: ActionCardContext] = [:]
        for item in items {
            switch item.kind {
            case .mail: contexts[item.key] = mailConnected ? mailContext() : noMailContext()
            case .event: contexts[item.key] = eventContext()
            default:
                contexts[item.key] = context(item.connectorID.rawValue == "jira" ? "Jira" : "Linear")
            }
        }
        return contexts
    }
}
#endif
