import Foundation
import Testing

@testable import MeetingsPlugin

/// Random meetings in which the model writes one title in several ways: with a link, a domain or an address, in other
/// cases, spaces, accents and punctuation. Each way folds to the same words, and the guard takes a link out of some of
/// them, so this holds the one rule against the titles **as the model gave them**: a card beside a reported withdrawal
/// is never ready.
///
/// What a title is about is known from how the meeting was put together (`Meeting.Action.thing`), so nothing here folds
/// a title or asks the guard. The seeds are fixed, and every run reads the same meetings.
@Suite(.ownThread) struct RandomTitlesTests {
    /// Meetings of each seed, also in `TitleChangesTests`. **A review of a change here or in `Actions/` runs both suites
    /// with `LINTEL_RANDOM_TITLES=2000`.** An ordinary run reads the first ones of them, because the suites of this
    /// thread wait for each other.
    static let count = ProcessInfo.processInfo.environment["LINTEL_RANDOM_TITLES"].flatMap(Int.init) ?? 150

    @Test(arguments: [418, 12] as [UInt64])
    func noCardIsReadyBesideAWithdrawalOfItsTitle(_ seed: UInt64) throws {
        var random = RandomMeeting.Numbers(seed: seed)
        var missed: [Link: Int] = [:]
        var first: String?
        var controls = 0
        var lostControls = 0
        for index in 0..<Self.count {
            let meeting = Meeting(&random)
            let cards = try meeting.cards()
            if meeting.isEveryWithdrawalSaid {
                controls += 1
                let isKept = cards.contains { $0.evidence.quote == meeting.control && $0.content.readiness == .ready }
                if !isKept { lostControls += 1 }
            }
            for card in cards where card.content.readiness == .ready && card.evidence.quote != meeting.control {
                let action = try #require(meeting.actions.first { card.evidence.quote.contains($0.mark) })
                guard meeting.isWithdrawn(action) else { continue }
                missed[meeting.link, default: 0] += 1
                first = first ?? "\(index): \(meeting.lines) \(meeting.actions) \(meeting.withdrawals)"
            }
        }
        #expect(missed.isEmpty, "\(missed) \(first ?? "")")
        // Not everything asks: the promise of something else, of another kind and said last, stays ready whenever the
        // words of every withdrawal are in the transcript. These answers prove no promise, so most other cards ask.
        #expect(lostControls == 0 && controls > Self.count / 4, "\(lostControls) of \(controls)")
    }

    /// What every title of a meeting has beside its words.
    private enum Link: CaseIterable {
        case none, address, host, page

        /// Equal when they are folded.
        var spellings: [String] {
            switch self {
            case .none: [""]
            case .address: [" ola@firma.pl", " OLA@firma.pl", " ola@firma pl"]
            case .host: [" firma.pl", " Firma.pl", " FIRMA.PL", " firma pl", " firma.pl."]
            case .page:
                [
                    " https://firma.example/a", " https://Firma.example/a", " https://firma.example/a/",
                    " HTTPS://FIRMA.EXAMPLE/A", " https://firma.example/A", " https://firma.example/a?",
                ]
            }
        }
    }

    private struct Meeting {
        struct Action {
            var thing: String
            var title: String
            /// Words only this promise has.
            var mark: String
            var json: [String: Any]
        }

        private typealias Numbers = RandomMeeting.Numbers

        private static let names = ["Tomek", "Ola", "Kuba", "Hania"]
        private static let datives = ["Tomek": "Tomkowi", "Ola": "Oli", "Kuba": "Kubie", "Hania": "Hani"]
        private static let instrumentals = ["Tomek": "Tomkiem", "Ola": "Olą", "Kuba": "Kubą", "Hania": "Hanią"]

        let kind: String
        let link: Link
        let isEnglish: Bool
        private(set) var lines: [String] = []
        private(set) var actions: [Action] = []
        private(set) var withdrawals: [(thing: String, title: String, json: [String: Any])] = []
        private(set) var isEveryWithdrawalSaid = true
        /// The last promise of every meeting, about something no withdrawal is about.
        var control: String { isEnglish ? "I'll pay the invoice for Tomek" : "Opłacę fakturę Tomkowi" }

        init(_ random: inout RandomMeeting.Numbers) {
            kind = random.one(of: ["mail", "mail", "event", "task", "message"])
            link = random.one(of: [.none, .address, .host, .host, .page, .page])
            isEnglish = random.isTrue(40)
            var things = [random.one(of: isEnglish ? ["Report", "Budget plan"] : ["Raport", "Żółty raport końcowy"])]
            if random.isTrue(50) { things.append(random.one(of: ["Demo", "Oferta roczna"])) }
            if link != .none {
                // The user's own spelling, the only one the guard keeps.
                lines.append(
                    isEnglish
                        ? "It is under https://firma.example/a and on firma.pl."
                        : "Mam to pod https://firma.example/a i na firma.pl od wczoraj.")
            }
            for step in random.one(of: ["PW", "WP", "PPW", "PWP", "WPP", "PPWP", "PWPW", "PPPW", "PPPWW", "PWPPW"]) {
                let thing = random.one(of: things)
                let title = title(of: thing, &random)
                if step == "P" { promise(thing, title, &random) } else { takeBack(thing, title, &random) }
            }
            say(control)
        }

        /// The withdrawals have its title, or one that no action has: then every card of the kind asks.
        func isWithdrawn(_ action: Action) -> Bool {
            withdrawals.contains { back in
                back.thing == action.thing || !actions.contains { $0.thing == back.thing }
            }
        }

        func cards() throws -> [DetectedAction] {
            let speakers = (["Marta"] + Self.names).enumerated().map { index, name in
                MeetingDocument.Speaker(
                    id: Int64(index + 1), label: name, isSelf: index == 0, channel: index == 0 ? .mic : .system)
            }
            let document = PipelineFixtures.document(lines.map { (PipelineFixtures.marta, $0) }, speakers: speakers)
            return try PipelineFixtures.pipeline(document)
                .detect([PipelineFixtures.answer(actions.map(\.json) + [other], withdrawals: withdrawals.map(\.json))])
                .actions
        }

        private var other: [String: Any] {
            kind == "task"
                ? PipelineFixtures.action(
                    "mail", "google", control, title: isEnglish ? "Invoice" : "Faktura", ["to": ["Tomek"]])
                : PipelineFixtures.action(
                    "task", "jira", control, title: isEnglish ? "Invoice" : "Faktura", ["assignee": "Marta"])
        }

        // MARK: Sentences

        private func title(of thing: String, _ random: inout Numbers) -> String {
            let words = random.one(of: [
                thing, thing, thing.uppercased(), thing.lowercased(), thing.replacing(" ", with: "  "),
                thing.replacing(" ", with: " – "), "„\(thing)”", "*\(thing)*", thing + "!",
                thing.replacing("ż", with: "z").replacing("ó", with: "o").replacing("ń", with: "n"),
            ])
            return words + random.one(of: link.spellings)
        }

        private func people(_ random: inout Numbers) -> [String] {
            var left = Self.names
            return (0..<random.one(of: [0, 1, 1, 1, 2, 3])).map { _ in
                let name = random.one(of: left)
                left.removeAll { $0 == name }
                return name
            }
        }

        /// " to Tomek and Ola", " Tomkowi i Oli", " z Tomkiem i Olą".
        private func whom(_ people: [String], _ random: inout Numbers) -> String {
            let comma = random.isTrue(50)
            guard !people.isEmpty else { return "" }
            if isEnglish {
                return (kind == "event" ? " with " : " to ") + people.joined(separator: comma ? ", " : " and ")
            }
            let forms = kind == "event" ? Self.instrumentals : Self.datives
            return (kind == "event" ? " z " : " ")
                + people.compactMap { forms[$0] }.joined(separator: comma ? ", " : " i ")
        }

        private var verb: String {
            switch kind {
            case "event": isEnglish ? "book" : "umówię"
            case "task": isEnglish ? "do" : "zrobię"
            case "message": isEnglish ? "send" : "napiszę"
            default: isEnglish ? "send" : "wyślę"
            }
        }

        private mutating func promise(_ thing: String, _ title: String, _ random: inout Numbers) {
            let people = people(&random)
            // A word of its own each: a word every quote had would join every card to every withdrawal (LIN-54).
            let mark = ["akacja", "brzoza", "cedr", "daglezja"][actions.count]
            let quote = (isEnglish ? "I'll " : "") + "\(verb) \(thing) \(mark)" + whom(people, &random)
            var json: [String: Any] = ["quote": quote]
            var line = quote
            switch kind {
            case "event":
                line += isEnglish ? " on Friday at 10 for an hour" : " w piątek o 10 na godzinę"
                json.merge([
                    "participants": people, "date": "2026-12-11", "date_phrase": isEnglish ? "on Friday" : "w piątek",
                    "time": "10:00", "time_phrase": isEnglish ? "at 10" : "o 10", "duration_min": 60,
                ]) { $1 }
            case "task": json["assignee"] = people.first
            case "message": json.merge(["to": people, "text": "Cześć"] as [String: Any]) { $1 }
            default: json["to"] = people
            }
            let target = ["task": "jira", "message": "slack"][kind] ?? "google"
            actions.append(
                Action(
                    thing: thing, title: title, mark: mark,
                    json: PipelineFixtures.action(kind, target, quote, title: title, json)))
            say(line)
        }

        /// Half of them name people. The model's words may be in no line, and its list is often another one.
        private mutating func takeBack(_ thing: String, _ title: String, _ random: inout Numbers) {
            let people = people(&random)
            let words =
                random.isTrue(50)
                ? (isEnglish ? "I won't " : "nie ") + "\(verb) \(thing)" + whom(people, &random)
                : "\(thing) " + (isEnglish ? "is off" : "odpada")
            let isSaid = random.isTrue(75)
            if !isSaid { isEveryWithdrawalSaid = false }
            var json = PipelineFixtures.withdrawal(kind, title, isSaid ? words : "tego nikt nie powiedział")
            if random.isTrue(80) { json["to"] = random.one(of: [people, people, [], [random.one(of: Self.names)]]) }
            withdrawals.append((thing, title, json))
            say(words)
        }

        private mutating func say(_ words: String) {
            lines.append(words.prefix(1).uppercased() + words.dropFirst() + ".")
        }
    }
}
