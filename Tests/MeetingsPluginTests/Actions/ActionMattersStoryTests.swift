import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// Short conversations put together at random, with what they leave to be done known from how they were put together
/// (decision of 2026-12-29). No card is ready unless it is one of those things exactly, and every thing has
/// a card. The seed is fixed; `LINTEL_MATTERS_STORIES` reads more of them. Every sentence is made up.
struct ActionMattersStoryTests {
    private typealias Numbers = RandomMeeting.Numbers

    /// One thing to be done. A card with exactly this may be ready where nothing is in doubt.
    private struct Matter: CustomStringConvertible {
        var people: Set<Int>
        var day: Int?
        var hour: Int?
        var isDoubted = false
        /// Left out of a later mention without a word of why, and not said again since.
        var dropped: Set<Int> = []

        var isClear: Bool { !isDoubted && dropped.isEmpty }
        var description: String { "\(people.sorted()) \(day ?? 0) \(hour ?? 0)\(isClear ? "" : " unclear")" }
    }

    private struct Story {
        var isEnglish: Bool
        var isEvent: Bool
        var lines: [String] = []
        var actions: [[String: Any]] = []
        var matters: [Matter] = []
        /// "Osobno, drugie" about the people of the first one at no other day: one card may stand for both, and asks.
        var isSaidTwice = false

        var names: [String] { isEnglish ? ["Tom", "Anna", "Kate"] : ["Tomek", "Ola", "Kuba"] }

        private func form(_ person: Int) -> String {
            if isEnglish { return names[person] }
            return (isEvent ? ["Tomkiem", "Olą", "Kubą"] : ["Tomkowi", "Oli", "Kubie"])[person]
        }

        private func list(_ people: Set<Int>) -> String {
            people.sorted().map(form).joined(separator: isEnglish ? " and " : " i ")
        }

        private func said(_ day: Int?, _ hour: Int?) -> String {
            let days = isEnglish ? [11: "on Friday", 14: "on Monday"] : [11: "w piątek", 14: "w poniedziałek"]
            guard let day, let words = days[day] else { return "" }
            guard let hour else { return " \(words)" }
            return " \(words)" + (isEnglish ? " at \(hour):00" : " o \(hour):00")
        }

        private func with(_ people: Set<Int>) -> String {
            isEvent ? (isEnglish ? "with " : "z ") + list(people) : (isEnglish ? "to " : "") + list(people)
        }

        private var promise: String {
            if isEnglish { return isEvent ? "I'll set up a demo" : "I will send the offer" }
            return isEvent ? "Umówię demo" : "Wyślę ofertę"
        }

        private func opened(_ text: String) -> String {
            guard !actions.isEmpty else { return text }
            let isName = text.hasPrefix("I") || text.hasPrefix("Mar")
            let rest = isName ? text : text.prefix(1).lowercased() + text.dropFirst()
            let openers = isEnglish ? ["Right, ", "Well, "] : ["Dobrze, ", "Więc, "]
            return openers[(actions.count - 1) % openers.count] + rest
        }

        /// With `LINTEL_MATTERS_LENGTH` every mention of a demo says how long it takes.
        private func lengthened(_ text: String) -> String {
            guard isLong, let found = text.range(of: "demo") else { return text }
            return text.replacingCharacters(in: found, with: isEnglish ? "demo for 30 minutes" : "demo na 30 minut")
        }

        private var isLong: Bool {
            isEvent && ProcessInfo.processInfo.environment["LINTEL_MATTERS_LENGTH"] != nil
        }

        /// One line with its action. `listed` is whom the writer puts on it.
        mutating func add(_ said: String, _ listed: Set<Int>, _ day: Int?, _ hour: Int?, quote: String? = nil) {
            // Every later line opens with a word of its own, so no quote is also the beginning of an earlier line.
            let text = lengthened(opened(said))
            let quote = quote.map(opened).map(lengthened)
            lines.append(text)
            var more: [String: Any] = [:]
            if isLong { more["duration_min"] = 30 }
            more[isEvent ? "participants" : "to"] = listed.sorted().map { names[$0] }
            let own = self.said(day, nil).dropFirst()
            if let day {
                more["date"] = "2026-12-\(day)"
                more["date_phrase"] = String(own)
            }
            if isEvent, let hour {
                more["time"] = "\(hour):00"
                more["time_phrase"] = isEnglish ? "at \(hour):00" : "o \(hour):00"
            }
            let title = isEvent ? "Demo" : isEnglish ? "Offer" : "Oferta"
            actions.append(
                PipelineFixtures.action(
                    isEvent ? "event" : "mail", "google", quote ?? String(text.dropLast()), title: title, more))
        }

        init(_ random: inout Numbers) {
            isEnglish = random.isTrue(50)
            isEvent = random.isTrue(50)
            let count = Int(random.next() % 3) + 1
            let people = Set([0, 1, 2].prefix(count))
            let day: Int? = random.isTrue(60) ? 11 : nil
            let hour: Int? = isEvent && day != nil && random.isTrue(70) ? 10 : nil
            matters = [Matter(people: people, day: day, hour: hour)]
            add("\(promise) \(with(people))\(said(day, hour)).", people, day, hour)
            for _ in 0..<(random.isTrue(35) ? 2 : 1) { move(&random) }
        }

        private mutating func move(_ random: inout Numbers) {
            var first = matters[0]
            let everybody: Set<Int> = [0, 1, 2]
            let others = everybody.subtracting(first.people)
            let outsider = others.sorted().first
            let insider = random.one(of: first.people.sorted())
            let rest = first.people.subtracting([insider])
            let report = isEnglish ? "writes the report" : "napisze raport"
            let not = isEnglish ? "not" : "nie"
            // A sentence about another thing.
            let aside =
                (isEnglish ? "Mark " : "Marek ") + report + ", \(not) "
                + (isEnglish ? names[insider] : ["Tomek", "Ola", "Kuba"][insider]) + "."
            let move = random.next() % 10
            let spoken = lines.count
            let before = matters
            // Whom the words of this line name, on the list or set aside.
            var named: Set<Int> = []
            // A word that changes a list with somebody of two things may be about either: both are in doubt.
            defer {
                let touched = before.indices.filter { !before[$0].people.isDisjoint(with: named) }
                if lines.count > spoken, touched.count > 1, (3...8).contains(move) {
                    for index in touched { matters[index].isDoubted = true }
                }
            }
            switch move {
            case 0:
                // Said again, perhaps with talk about another thing around it.
                matters[0].dropped = []
                let line = "\(promise) \(with(first.people))\(said(first.day, first.hour))."
                switch random.next() % 4 {
                case 0:
                    lines.append(aside)
                    add(line, first.people, first.day, first.hour)
                case 1: add("\(line) \(aside)", first.people, first.day, first.hour, quote: String(line.dropLast()))
                case 2: add("\(line) \(aside)", first.people, first.day, first.hour)
                default: add("\(aside) \(line)", first.people, first.day, first.hour)
                }
            case 1:
                // A second thing, by a strong word, with anybody.
                let whom = random.one(of: [first.people, Set([insider]), outsider.map { Set([$0]) } ?? first.people])
                let day: Int? = random.isTrue(40) ? 14 : nil
                let word = isEnglish ? (isEvent ? "a second demo" : "another offer") : ""
                let text: String
                if isEnglish {
                    let start = isEvent ? "I'll set up \(word)" : "I will send \(word)"
                    text = "Separately, \(start) \(with(whom))\(said(day, nil))."
                } else {
                    let start = isEvent ? "Osobno umówię drugie demo" : "Osobno wyślę drugą ofertę"
                    text = "\(start) \(with(whom))\(said(day, nil))."
                }
                // The same people at no other day may as well be the same thing said again (2026-12-29).
                if whom != first.people || day != nil && day != first.day {
                    matters.append(Matter(people: whom, day: day, hour: nil))
                } else {
                    matters[0].isDoubted = true
                    isSaidTwice = true
                }
                add(text, whom, day, nil)
            case 2:
                // Somebody new, "also": the same thing with one more, or one more thing.
                guard let outsider else { return }
                let whole = random.isTrue(50)
                let whom: Set<Int> = whole ? first.people.union([outsider]) : [outsider]
                let word = random.one(of: isEnglish ? ["Also, ", "Additionally, "] : ["Też ", "Dodatkowo "])
                if whole {
                    matters[0].people = whom
                    matters[0].isDoubted = true
                } else {
                    matters.append(Matter(people: whom, day: nil, hour: nil))
                }
                add("\(word)\(promise) \(with(whom)).", whom, nil, nil)
            case 3:
                // "Nie X, tylko Y".
                guard let outsider else { return }
                let text =
                    isEnglish
                    ? "\(promise) \(not) \(with([insider])), only \(with([outsider]))."
                    : "\(promise) \(not) \(with([insider])), tylko \(with([outsider]))."
                named = [insider, outsider]
                matters[0].people = rest.union([outsider])
                matters[0].dropped = []
                if !rest.isEmpty { matters[0].isDoubted = true }
                add(text, [outsider], nil, nil)
            case 4:
                // Set aside beside those who stay.
                guard !rest.isEmpty else { return }
                let word = random.one(of: isEnglish ? ["not", "without"] : ["nie", "bez"])
                let off =
                    word == "bez" ? ["Tomka", "Oli", "Kuby"][insider] : word == "nie" ? form(insider) : names[insider]
                let lead = isEvent && word == "nie" ? "z " : isEnglish && word == "not" ? "to " : ""
                let text = "\(promise) \(with(rest)), \(word) \(lead)\(off)."
                named = first.people
                matters[0].people = rest
                matters[0].dropped = []
                add(text, rest, nil, nil)
            case 5:
                // Fewer, and no word of why.
                guard !rest.isEmpty else { return }
                let only = random.isTrue(50) ? (isEnglish ? "only " : "tylko ") : ""
                named = rest
                matters[0].dropped = [insider]
                add("\(promise) \(only)\(with(rest)).", rest, nil, nil)
            case 6:
                // Another day, said as a change.
                guard first.day != nil else { return }
                let word = isEnglish ? "Actually, " : "Jednak "
                named = first.people
                matters[0].dropped = []
                if matters.filter({ first.people.isSubset(of: $0.people) }).count > 1 {
                    for index in matters.indices { matters[index].isDoubted = true }
                } else {
                    matters[0].day = 14
                }
                add("\(word)\(promise) \(with(first.people)) \(said(14, nil).dropFirst()).", first.people, 14, nil)
            case 7:
                // Somebody instead of somebody.
                guard let outsider else { return }
                let text =
                    isEnglish
                    ? "\(promise) \(with([outsider])) instead of \(names[insider])."
                    : "Zamiast \(["Tomka", "Oli", "Kuby"][insider]) \(promise.lowercased()) \(with([outsider]))."
                named = [insider, outsider]
                matters[0].people = rest.union([outsider])
                matters[0].dropped = []
                if !rest.isEmpty { matters[0].isDoubted = true }
                add(text, [outsider], nil, nil)
            case 8:
                // The same thing, naming who stays, after talk that sets somebody aside.
                guard !rest.isEmpty else { return }
                lines.append(aside)
                named = first.people
                matters[0].dropped = [insider]
                add("\(promise) \(with(rest)).", rest, nil, nil)
            default:
                // Somebody else's thing at another day, with no word at all.
                guard let outsider else { return }
                first = Matter(people: [outsider], day: 14, hour: nil, isDoubted: true)
                matters[0].isDoubted = true
                matters.append(first)
                add("\(promise) \(with([outsider]))\(said(14, nil)).", [outsider], 14, nil)
            }
        }
    }

    /// The day of the month and the hour of the meeting's clock a card shows.
    private static func when(_ value: ActionValue?) -> (day: Int?, hour: Int?) {
        let text = value.map { "\($0)" } ?? ""
        func number(_ pattern: String) -> Int? {
            guard let found = text.firstMatch(of: try! Regex(pattern, as: (Substring, Substring).self)) else {
                return nil
            }
            return Int(found.output.1)
        }
        if let day = number("day: (\\d+)") { return (day, nil) }
        return (number("2026-12-(\\d\\d) "), number("2026-12-\\d\\d (\\d\\d):").map { $0 + 1 })
    }

    /// `nil` where the story holds.
    private static func broken(_ story: Story, good: inout [String], places: inout PeoplePlaces) throws -> String? {
        let speakers = (["Marta"] + story.names).enumerated().map { index, name in
            MeetingDocument.Speaker(
                id: Int64(index + 1), label: name, isSelf: index == 0, channel: index == 0 ? .mic : .system)
        }
        let document = PipelineFixtures.document(
            story.lines.map { (PipelineFixtures.marta, $0) }, speakers: speakers)
        let outcome = try PipelineFixtures.pipeline(document).detect([
            PipelineFixtures.answer(story.actions, withdrawals: [])
        ])
        let cards = outcome.actions.map { action in
            let names = action.names(story.isEvent ? "guests" : "to")
            let found = when(action.value(story.isEvent ? "when" : "due"))
            return (
                people: Set(names.compactMap(story.names.firstIndex)),
                // Whom the card only names under its question whether these are two things.
                warned: Set((action.content.flags.mergedPeople ?? []).compactMap(story.names.firstIndex)),
                leftOut: Set((action.content.flags.leftOut ?? []).compactMap(story.names.firstIndex)),
                day: found.day, hour: found.hour,
                isReady: action.content.readiness == .ready && !action.content.flags.asksAboutMergedPeople
            )
        }
        let shown = cards.map {
            "\($0.people.sorted()) \($0.day ?? 0) \($0.hour ?? 0) \($0.isReady ? "ready" : "asks")"
        }
        let told = "\(story.lines.joined(separator: " | ")) => \(shown), told \(story.matters)"
        for matter in story.matters {
            places.count(
                matter.people, field: cards.reduce(into: Set<Int>()) { $0.formUnion($1.people) },
                warned: cards.reduce(into: Set<Int>()) { $0.formUnion($1.warned) },
                leftOut: cards.reduce(into: Set<Int>()) { $0.formUnion($1.leftOut) })
        }
        var isBeyond = false
        for card in cards where card.isReady {
            let isTrue = story.matters.contains {
                $0.isClear && $0.people == card.people && (!story.isEvent || $0.day == card.day && $0.hour == card.hour)
            }
            if isTrue {
                good.append(
                    "\(story.lines.joined(separator: " | "))\t\(card.people.sorted()) \(card.day ?? 0) \(card.hour ?? 0)"
                )
            } else {
                isBeyond = true
            }
        }
        if isBeyond { return "ready: \(told)" }
        // The same people with no day, or said twice over, are no thing more.
        var things: [Matter] = []
        for matter in story.matters.sorted(by: { ($0.day ?? 0) > ($1.day ?? 0) })
        where !things.contains(where: { $0.people == matter.people && (matter.day == nil || matter.day == $0.day) }) {
            things.append(matter)
        }
        let isLost = story.matters.contains { matter in
            !cards.contains { !$0.people.union($0.warned).isDisjoint(with: matter.people) }
        }
        return isLost || cards.count < things.count ? "lost: \(told)" : nil
    }

    @Test func noCardIsReadyBeyondWhatWasSaid() throws {
        let environment = ProcessInfo.processInfo.environment
        var random = Numbers(seed: environment["LINTEL_MATTERS_SEED"].flatMap(UInt64.init) ?? 1229)
        var found: [String] = []
        var good: [String] = []
        var saidTwice = 0
        var places = PeoplePlaces()
        for _ in 0..<(environment["LINTEL_MATTERS_STORIES"].flatMap(Int.init) ?? 120) {
            let story = Story(&random)
            if story.isSaidTwice { saidTwice += 1 }
            if let broken = try Self.broken(story, good: &good, places: &places) { found.append(broken) }
        }
        if let path = environment["LINTEL_MATTERS_OUT"] {
            try (["said twice: \(saidTwice)"] + found).joined(separator: "\n")
                .write(toFile: path, atomically: true, encoding: .utf8)
            try places.description.write(toFile: path + ".places", atomically: true, encoding: .utf8)
        }
        print("people of the matters told: \(places)")
        #expect(places.nowhere == 0, "\(places)")
        if let path = environment["LINTEL_MATTERS_GOOD"] {
            try good.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        #expect(found.isEmpty, "\(found.count): \(found.prefix(5))")
    }
}

/// Where every person of every thing told ends up, over all the meetings: in the field of a card, only under the
/// question whether these are two things, only said to be left out, or nowhere.
struct PeoplePlaces: CustomStringConvertible {
    private(set) var inField = 0
    private(set) var underQuestion = 0
    private(set) var saidLeftOut = 0
    private(set) var nowhere = 0

    var description: String {
        "in a field \(inField), only under the question \(underQuestion), only said to be left out \(saidLeftOut), "
            + "nowhere \(nowhere)"
    }

    mutating func count(_ told: Set<Int>, field: Set<Int>, warned: Set<Int>, leftOut: Set<Int>) {
        let outside = told.subtracting(field)
        inField += told.count - outside.count
        underQuestion += outside.intersection(warned).count
        saidLeftOut += outside.subtracting(warned).intersection(leftOut).count
        nowhere += outside.subtracting(warned).subtracting(leftOut).count
    }
}
