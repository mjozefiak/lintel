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

    // MARK: - Mail

    @MainActor static func mail(state: ActionState = .ready, isEdited: Bool = false) -> ActionItem {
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
                    .text(text("Recap: we start on 12 January", "Podsumowanie: startujemy 12 stycznia")),
                    required: true),
                field(
                    "body", "Message", "Treść", .longText,
                    .longText(
                        text(
                            "Hi Ingrid,\n\nThanks for today. A short recap:\n– We start on 12 January.\n– The price stays as quoted.\n– Marek sends you the service levels by Wednesday.\n\nI’ve also sent you an invite for the kick-off.\n\nBest,\nAnna",
                            "Cześć Ingrid,\n\ndziękuję za dzisiejszą rozmowę. Krótko podsumowuję:\n– startujemy 12 stycznia,\n– cena zostaje jak w ofercie,\n– Marek prześle Ci poziomy usług do środy.\n\nWysłałam też zaproszenie na spotkanie startowe.\n\nPozdrawiam\nAnna"
                        )), required: true),
            ],
            via: resource(
                "Sends from anna.nowak@brightline.example (Google).",
                "Wysyłka z anna.nowak@brightline.example (Google)."),
            state: state, isEdited: isEdited, task: 1)
    }
}
#endif
