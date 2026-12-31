import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

/// Two demos, each with its person, day and hour, then one more sentence about one of them, put together at random with
/// a fixed seed (2026-12-29). No card is ready with a day or an hour of the other one, or one that no words of a change
/// moved. `LINTEL_HOURS_STORIES` reads more of them. Every sentence is made up.
struct ActionMattersHoursTests {
    private typealias Numbers = RandomMeeting.Numbers

    private struct Matter: CustomStringConvertible {
        var person: Int
        var day: Int
        var hour: Int
        var isClear = true

        var description: String { "[\(person)] \(day) \(hour)\(isClear ? "" : " unclear")" }
    }

    private struct Story {
        var isEnglish: Bool
        var lines: [String] = []
        var actions: [[String: Any]] = []
        var matters: [Matter] = []

        var names: [String] { isEnglish ? ["Tom", "Anna", "Kate"] : ["Tomek", "Ola", "Kuba"] }

        private func with(_ person: Int) -> String {
            (isEnglish ? "with " + names[person] : "z " + ["Tomkiem", "Olą", "Kubą"][person])
        }

        private func on(_ day: Int) -> String {
            let days =
                isEnglish
                ? [11: "on Friday", 14: "on Monday", 15: "on Tuesday"]
                : [11: "w piątek", 14: "w poniedziałek", 15: "we wtorek"]
            return days[day] ?? ""
        }

        private func at(_ hour: Int) -> String { (isEnglish ? "at " : "o ") + "\(hour):00" }

        private func without(_ person: Int) -> String {
            isEnglish ? "without \(names[person])" : "bez " + ["Tomka", "Oli", "Kuby"][person]
        }

        /// One line with its action: the people the writer lists, and the day and hour the sentence says.
        private mutating func add(_ text: String, _ person: Int?, _ day: Int?, _ hour: Int?) {
            var more: [String: Any] = ["participants": person.map { [names[$0]] } ?? []]
            if let day {
                more["date"] = "2026-12-\(day)"
                more["date_phrase"] = on(day)
            }
            if let hour {
                more["time"] = "\(hour):00"
                more["time_phrase"] = at(hour)
            }
            lines.append(text)
            actions.append(PipelineFixtures.action("event", "google", String(text.dropLast()), title: "Demo", more))
        }

        init(_ random: inout Numbers) {
            isEnglish = random.isTrue(50)
            let first = random.one(of: [0, 1, 2])
            let second = random.one(of: [0, 1, 2].filter { $0 != first })
            let day = random.one(of: [11, 14])
            let other = random.isTrue(30) ? day : 25 - day
            matters = [
                Matter(person: first, day: day, hour: 10), Matter(person: second, day: other, hour: 14),
            ]
            let promise = isEnglish ? "I'll set up a demo" : "Umówię demo"
            add("\(promise) \(with(first)) \(on(day)) \(at(10)).", first, day, 10)
            let another = isEnglish ? "Separately, I'll set up a second demo" : "Osobno umówię drugie demo"
            add("\(another) \(with(second)) \(on(other)) \(at(14)).", second, other, 14)

            let about = random.isTrue(50) ? 0 : 1
            let target = matters[about]
            let rest = matters[1 - about]
            let right = isEnglish ? "Right, " : "Dobrze, "
            let actually = isEnglish ? "Actually, " : "Jednak "
            let small = isEnglish ? "I'll set up a demo" : "umówię demo"
            switch random.next() % 9 {
            case 0:
                // The day alone.
                add("\(right)\(small) \(on(target.day)).", nil, target.day, nil)
            case 1:
                // The person alone.
                add("\(right)\(small) \(with(target.person)).", target.person, nil, nil)
            case 2:
                // Without the other one's person, the day said again.
                add(
                    "\(right)\(small) \(with(target.person)) \(on(target.day)), \(without(rest.person)).",
                    target.person, target.day, nil)
            case 3:
                add("\(right)\(small) \(with(target.person)), \(without(rest.person)).", target.person, nil, nil)
            case 4:
                // Another hour, said as a change.
                matters[about].hour = 16
                add("\(actually)\(small) \(with(target.person)) \(at(16)).", target.person, nil, 16)
            case 5:
                // Another hour, said as a change, of nobody knows which.
                matters[0].isClear = false
                matters[1].isClear = false
                add("\(actually)\(small) \(at(16)).", nil, nil, 16)
            case 6:
                // Another hour without a word of why.
                matters[about].isClear = false
                add("\(right)\(small) \(with(target.person)) \(at(16)).", target.person, nil, 16)
            case 7:
                // Another day without a word of why.
                matters[about].isClear = false
                add("\(right)\(small) \(with(target.person)) \(on(15)).", target.person, 15, nil)
            default:
                // Another day, and only the other one's person set aside.
                matters[about].isClear = false
                add(
                    "\(right)\(small) \(with(target.person)) \(on(15)), \(without(rest.person)).",
                    target.person, 15, nil)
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

    private static func read(_ story: Story, places: inout PeoplePlaces) throws -> (broken: String?, good: [String]) {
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
            let found = when(action.value("when"))
            return (
                people: action.names("guests").compactMap(story.names.firstIndex),
                // Whom the card only names under its question whether these are two things.
                warned: (action.content.flags.mergedPeople ?? []).compactMap(story.names.firstIndex),
                leftOut: (action.content.flags.leftOut ?? []).compactMap(story.names.firstIndex),
                day: found.day, hour: found.hour,
                isReady: action.content.readiness == .ready && !action.content.flags.asksAboutMergedPeople
            )
        }
        let shown = cards.map { "\($0.people) \($0.day ?? 0) \($0.hour ?? 0) \($0.isReady ? "ready" : "asks")" }
        let told = "\(story.lines.joined(separator: " | ")) => \(shown), told \(story.matters)"
        var broken: String?
        var good: [String] = []
        for matter in story.matters {
            places.count(
                [matter.person], field: Set(cards.flatMap(\.people)), warned: Set(cards.flatMap(\.warned)),
                leftOut: Set(cards.flatMap(\.leftOut)))
        }
        // No card, also one that asks, has two people, or the day or the hour of another matter.
        for card in cards {
            let own = story.matters.first { [$0.person] == card.people && $0.isClear }
            let isForeign = own.map { card.day != nil && (card.day != $0.day || card.hour != $0.hour) } ?? false
            if card.people.count > 1 || isForeign { broken = "foreign: \(told)" }
        }
        for card in cards where card.isReady {
            let isTrue = story.matters.contains {
                $0.isClear && [$0.person] == card.people && $0.day == card.day && $0.hour == card.hour
            }
            if isTrue {
                good.append(
                    "\(story.lines.joined(separator: " | "))\t\(card.people) \(card.day ?? 0) \(card.hour ?? 0)")
            } else {
                broken = "ready: \(told)"
            }
        }
        if broken == nil,
            story.matters.contains(where: { matter in
                !cards.contains { $0.people.contains(matter.person) || $0.warned.contains(matter.person) }
            })
        {
            broken = "lost: \(told)"
        }
        return (broken, good)
    }

    @Test func noCardTakesTheDayOrTheHourOfAnother() throws {
        let environment = ProcessInfo.processInfo.environment
        var random = Numbers(seed: 517)
        var found: [String] = []
        var good: [String] = []
        var places = PeoplePlaces()
        for _ in 0..<(environment["LINTEL_HOURS_STORIES"].flatMap(Int.init) ?? 80) {
            let read = try Self.read(Story(&random), places: &places)
            if let broken = read.broken { found.append(broken) }
            good += read.good
        }
        if let path = environment["LINTEL_HOURS_OUT"] {
            try found.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
            try good.joined(separator: "\n").write(toFile: path + ".good", atomically: true, encoding: .utf8)
            try places.description.write(toFile: path + ".places", atomically: true, encoding: .utf8)
        }
        print("people of the matters told: \(places)")
        #expect(places.nowhere == 0, "\(places)")
        #expect(found.isEmpty, "\(found.count): \(found.prefix(5))")
    }
}
