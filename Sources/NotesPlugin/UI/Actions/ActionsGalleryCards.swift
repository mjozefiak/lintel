#if DEBUG
import Foundation
import LintelKit
import LintelUI

/// Data of the dynamic, webhook, Reminders and "needs you" cards (texts of the prototype).
extension ActionsFixtures {
    static let hiring = NoteKey(pluginID: "meetings", id: "hiring")
    static let pipeline = NoteKey(pluginID: "meetings", id: "pipeline")
    static let fjord = NoteKey(pluginID: "meetings", id: "fjord")

    static func choices(_ titles: [String]) -> [ActionChoice] {
        titles.map { ActionChoice(id: $0, title: $0) }
    }

    @MainActor static func failed(_ item: ActionItem, _ failure: ActionFailure) -> ActionItem {
        var item = item
        item.state =
            switch failure {
            case .notConnected: .notConnected
            case .signInExpired: .signInExpired
            case .unknownOutcome: .unknownOutcome
            default: .failed(failure)
            }
        return item
    }

    // MARK: - Dynamic forms

    @MainActor static func tool(
        _ id: String, connector: String, toolTitle: String, title: String, quote: String, speaker: ActionSpeaker,
        fields: [ActionField], server: String, state: ActionState = .ready, note: NoteKey = pipeline
    ) -> ActionItem {
        item(
            id, note: note, kind: .task, connector: connector, title: title, quote: quote, speaker: speaker,
            fields: fields, layout: .dynamic(toolTitle: toolTitle, replacesNative: false),
            via: resource(
                "Through \(server)’s connector. It runs “\(toolTitle)” with exactly these fields.",
                "Przez łącznik \(server). Uruchamia „\(toolTitle)” dokładnie z tymi polami."),
            state: state)
    }

    /// Zapier "Add lead to Google Sheet": every field type, and a required number nobody said.
    @MainActor static func sheetLead(deal: Decimal? = nil, state: ActionState = .needsYou) -> ActionItem {
        let ingridContact = ActionPerson(name: "Ingrid Halvorsen", address: "ingrid.halvorsen@nordlys.example")
        return tool(
            "lead", connector: "mcp.zapier", toolTitle: "Add lead to Google Sheet",
            title: text("Add Nordlys to the pipeline sheet", "Dodać Nordlys do arkusza lejka"),
            quote: text(
                "Nordlys is in, I’ll add them to the pipeline sheet today.",
                "Nordlys jest, dodam ich dziś do arkusza lejka."),
            speaker: you,
            fields: [
                field("sheet", "Spreadsheet", "Arkusz", .choice, choice("Pipeline 2027"), required: true),
                field(
                    "name", "Name", "Nazwa", .text, .text("Ingrid Halvorsen · Nordlys Energy"), required: true,
                    constraints: ActionFieldConstraints(maxLength: 120)),
                field("contact", "Contact", "Kontakt", .people, .people([ingridContact])),
                field(
                    "notes", "Notes", "Notatki", .longText,
                    .longText(
                        text(
                            "Accepts the price if work starts in January. Needs the service levels in writing before signing.",
                            "Akceptuje cenę, jeśli prace ruszą w styczniu. Przed podpisem potrzebuje poziomów usług na piśmie."
                        )), constraints: ActionFieldConstraints(maxLength: 500)),
                field(
                    "deal", "Deal size", "Wartość oferty", .number, deal.map { .number($0) } ?? .empty,
                    required: true,
                    hint: resource(
                        "A number has to be said in the meeting. Lintel left this empty.",
                        "Liczba musi paść na spotkaniu. Lintel zostawił to pole puste."),
                    constraints: ActionFieldConstraints(minimum: 0, maximum: 10_000_000)),
                field(
                    "close", "Expected close", "Planowane zamknięcie", .date,
                    .date(.day(year: 2027, month: 1, day: 12))),
                field(
                    "remind", "Reminder", "Przypomnienie", .dateTime,
                    .date(.dateTime(date(2027, 1, 8, 9)))),
                field("hot", "Hot lead", "Gorący lead", .toggle, .toggle(false)),
                field(
                    "tags", "Tags", "Tagi", .textList, .textList(["nordlys", "q1"]),
                    constraints: ActionFieldConstraints(maxItems: 5)),
                field("source", "Source", "Źródło", .text, .text("Lintel"), editable: false),
            ],
            server: "Zapier", state: state)
    }

    /// Make "Create Trello card": many fields, folded, and two Lintel cannot fill.
    @MainActor static func trello() -> ActionItem {
        tool(
            "trello", connector: "mcp.make", toolTitle: "Create Trello card",
            title: text("Trello card: update the pricing page", "Karta w Trello: zaktualizować stronę z cennikiem"),
            quote: text(
                "The pricing page update needs a card on our board. I’ll do it by Friday.",
                "Aktualizacja cennika wymaga karty na naszej tablicy. Zrobię to do piątku."),
            speaker: ActionSpeaker(name: "Ola Berg", role: .other),
            fields: [
                field("board", "Board", "Tablica", .choice, choice("Marketing site"), required: true),
                field("list", "List", "Lista", .choice, choice("To do"), required: true),
                field(
                    "title", "Card title", "Tytuł karty", .text,
                    .text(text("Update the pricing page", "Zaktualizować stronę z cennikiem")), required: true),
                field(
                    "desc", "Description", "Opis", .longText,
                    .longText(
                        text(
                            "New plans and the January discount rule. Copy from the pricing review.",
                            "Nowe plany i zasada rabatu od stycznia. Treść z przeglądu cennika."))),
                field("due", "Due", "Termin", .date, .date(.day(year: 2026, month: 12, day: 4))),
                field("labels", "Labels", "Etykiety", .textList, .textList(["pricing", "web"])),
                field("pos", "Position", "Pozycja", .choice, choice("Top")),
                field("color", "Cover colour", "Kolor okładki", .choice, .empty),
                field("start", "Start date", "Data rozpoczęcia", .date, .empty),
                field("estimate", "Estimate (hours)", "Szacunek (godziny)", .number, .empty),
                field("check", "Checklist", "Lista kontrolna", .textList, .textList([])),
                field("watch", "Watch the card", "Obserwuj kartę", .toggle, .toggle(true)),
                field("urgent", "Mark as urgent", "Oznacz jako pilne", .toggle, .toggle(false)),
                field("source", "Source", "Źródło", .text, .text("Lintel"), editable: false),
                field("members", "Members", "Członkowie", .people, .people([])),
                field(
                    "attach", "Attachments", "Załączniki", .unsupported,
                    .unsupported(reason: text("a list of files", "lista plików"))),
                field(
                    "custom", "Custom fields", "Pola własne", .unsupported,
                    .unsupported(reason: text("a group of settings", "grupa ustawień"))),
            ],
            server: "Make")
    }

    /// Zapier "Draft message with Zapier AI": a field the vendor's assistant reads.
    @MainActor static func zapierDraft() -> ActionItem {
        tool(
            "draft", connector: "mcp.zapier", toolTitle: "Draft message with Zapier AI",
            title: text("Zapier: draft a renewal reminder for Fjord", "Zapier: przypomnienie o odnowieniu dla Fjord"),
            quote: text(
                "And I’ll ask the assistant to draft a renewal reminder for Fjord.",
                "I poproszę asystenta o szkic przypomnienia o odnowieniu dla Fjord."),
            speaker: you,
            fields: [
                field("to", "Recipient", "Adresat", .text, .text("Sigrid Dahl"), required: true),
                field(
                    "instruction", "Instruction", "Polecenie", .longText,
                    .longText(
                        text(
                            "Write a short, friendly renewal reminder for Fjord Logistics. Renewal is in March.",
                            "Napisz krótkie, życzliwe przypomnienie o odnowieniu dla Fjord Logistics. Odnowienie w marcu."
                        )), required: true, vendorAI: true, constraints: ActionFieldConstraints(maxLength: 500)),
            ],
            server: "Zapier")
    }

    /// A Zapier action the assistant suggested: approving turns it on and runs it.
    @MainActor static func suggestion(notYetEnabled: Bool = true, state: ActionState = .ready) -> ActionItem {
        item(
            "notion", note: pipeline, kind: .task, connector: "mcp.zapier.agent",
            title: text(
                "Notion: put the meeting notes in the database", "Notion: dodać notatki ze spotkania do bazy"),
            quote: text(
                "Please put the notes from today in our Notion workspace, in the meeting notes database.",
                "Proszę wrzucić dzisiejsze notatki do naszego Notion, do bazy notatek ze spotkań."),
            speaker: ActionSpeaker(name: "Marek Lis", role: .other),
            fields: [
                field(
                    "db", "Database", "Baza", .choice, choice(text("Meeting notes", "Notatki ze spotkań")),
                    required: true),
                field(
                    "title", "Page title", "Tytuł strony", .text,
                    .text(text("Pipeline review: Q1 deals", "Przegląd lejka: oferty na Q1")), required: true,
                    constraints: ActionFieldConstraints(maxLength: 120)),
                field(
                    "body", "Content", "Treść", .longText,
                    .longText(
                        text(
                            "Nordlys is in. Pricing page update by Friday. Forecast moved to the 20th.",
                            "Nordlys jest. Cennik do piątku. Prognoza przeniesiona na 20."))),
                field("tags", "Tags", "Tagi", .textList, .textList(["pipeline", "Q1"])),
            ],
            layout: .zapierSuggestion(app: "Notion", action: "Create page", notYetEnabled: notYetEnabled),
            via: resource(
                "Through Zapier’s suggestions connector. It runs “Create page” in Notion with exactly these fields.",
                "Przez łącznik propozycji Zapiera. Uruchamia „Create page” w Notion dokładnie z tymi polami."),
            state: state)
    }

    // MARK: - Webhooks

    static let automations = [
        ActionAutomation(id: "sales", name: "Sales Zap"),
        ActionAutomation(id: "alerts", name: "Pipeline alerts"),
        ActionAutomation(id: "crm", name: "n8n: CRM sync"),
    ]

    // MARK: - An assumed speaker

    /// Two people spoke into one microphone: nobody is named over the quote, and Lintel assumed the user.
    @MainActor static func assumedSpeaker(confirmed: Bool) -> ActionItem {
        jira(
            state: confirmed ? .ready : .needsYou,
            speaker: ActionSpeaker(
                name: "?", role: .unsure, candidates: [selfCandidate, marekCandidate],
                chosenCandidateID: confirmed ? selfCandidate.id : nil),
            assignee: "Anna Nowak")
    }

    // MARK: - Reminders

    @MainActor static func remindersContext() -> ActionCardContext {
        context(text("Reminders", "Przypomnienia"))
    }

    @MainActor static func reminder(dated: Bool = true, state: ActionState = .ready) -> ActionItem {
        let list = text("Work", "Praca")
        return item(
            "recruiter", note: hiring, kind: .task, connector: "reminders",
            title: text("Reminder: call the recruiter", "Przypomnienie: zadzwonić do rekrutera"),
            quote: dated
                ? text(
                    "I’ll call the recruiter about the interview slots on Friday.",
                    "W piątek zadzwonię do rekrutera w sprawie terminów rozmów.")
                : text(
                    "I’ll call the recruiter about the interview slots.",
                    "Zadzwonię do rekrutera w sprawie terminów rozmów."),
            speaker: you,
            fields: [
                field(
                    "title", "Title", "Tytuł", .text,
                    .text(
                        text(
                            "Call the recruiter about the interview slots",
                            "Zadzwonić do rekrutera w sprawie terminów rozmów")), required: true),
                field(
                    "due", "Due", "Termin", .date,
                    dated ? .date(.day(year: 2026, month: 11, day: 27)) : .empty,
                    hint: resource("The day only. No alarm time.", "Sam dzień. Bez godziny alarmu.")),
                field("list", "List", "Lista", .choice, choice(list)),
            ],
            via: resource(
                "Lintel adds a reminder to Reminders only when you approve it. Goes to your list “\(list)” on this Mac.",
                "Lintel dodaje przypomnienie do Przypomnień dopiero wtedy, gdy je zatwierdzisz. Trafia do Twojej listy „\(list)” na tym Macu."
            ),
            state: state)
    }

    // MARK: - Needs you

    /// Two people carry the name said in the meeting.
    static let sigrids = [
        ActionPerson(name: "Sigrid Dahl", address: "sigrid.dahl@fjord.example"),
        ActionPerson(name: "Sigrid Moen", address: "sigrid.moen@fjord.example"),
    ]

    @MainActor static func routePlan(to: ActionPerson? = nil, attachment: Bool = false) -> ActionItem {
        item(
            "route", note: fjord, kind: .mail, connector: "google",
            title: text("Email Sigrid the route plan", "Mail do Sigrid z planem tras"),
            quote: attachment
                ? text(
                    "I’ll send Sigrid the route plan this afternoon, with the file.",
                    "Dziś po południu wyślę Sigrid plan tras razem z plikiem.")
                : text(
                    "I’ll send Sigrid the route plan this afternoon.",
                    "Dziś po południu wyślę Sigrid plan tras."),
            speaker: you,
            fields: [
                field("to", "To", "Do", .people, to.map { .people([$0]) } ?? .empty, required: true),
                field(
                    "subject", "Subject", "Temat", .text, .text(text("Route plan", "Plan tras")), required: true),
                field(
                    "body", "Message", "Treść", .longText,
                    .longText(
                        text(
                            "Hi Sigrid,\n\nHere is the route plan we talked about.\n\nBest,\nAnna",
                            "Cześć Sigrid,\n\nprzesyłam plan tras, o którym rozmawialiśmy.\n\nPozdrawiam\nAnna")),
                    required: true),
            ],
            via: resource(
                "Sends from anna.nowak@brightline.example (Google).",
                "Wysyłka z anna.nowak@brightline.example (Google)."),
            state: to == nil || attachment ? .needsYou : .ready)
    }
}
#endif
