/// A counted day ("a fortnight today", "za 3 tygodnie w piątek", "w przyszłym tygodniu we wtorek") said beside a date.
/// The two are one day only when both readings give exactly it: one day apart is two days, and the card asks.
extension ActionDateResolver {
    struct Count: Equatable, Sendable {
        var words: Range<Int>
        /// The weekday that belongs to the count is read into it. Two when nothing says which.
        var days: Set<ActionDay>
        /// The words before it do not make it a length, a limit or a denial.
        var isCertain: Bool
        var isNextWeek = false
    }

    /// A count with the same one day as the date said right after it.
    struct Pair {
        var count: Range<Int>
        /// The count, the date and what joins them.
        var said: Range<Int>
        var day: ActionDay
    }

    /// Whether a line holds, beside each other, a counted day and a date that are not one day.
    func saysCountAgainstDate(_ line: String) -> Bool {
        statements(of: line).contains(where: holdsCountAgainstDate)
    }

    /// The sentences of a line. The next one stays with the one before when it opens with the date or with a word that
    /// joins them ("Czyli dziesiątego", "That's a fortnight today"): "do czwartego. W przyszłym tygodniu" is two.
    private func statements(of line: String) -> [String] {
        var result: [String] = []
        let marked = ActionRegex.replacing("([.!?…])\\s+", in: line, with: "$1\n")
        for sentence in marked.split(separator: "\n").map(String.init) {
            let (words, breaks) = Self.clauseWords(sentence)
            let joining: Set<String> = ["that", "so", "which", "czyli", "to", "znaczy"]
            let opensWithDate = writtenDates(in: words, breaks: breaks, except: []).contains {
                $0.words.lowerBound == 0 || $0.words.lowerBound == 1 && words.first == "the"
            }
            if let last = result.last, opensWithDate || words.first.map(joining.contains) == true {
                result[result.count - 1] = last + " " + sentence
            } else {
                result.append(sentence)
            }
        }
        return result
    }

    private func holdsCountAgainstDate(_ text: String) -> Bool {
        let (words, breaks) = Self.clauseWords(text)
        let counted = counts(in: words, breaks: breaks)
        let dates = writtenDates(in: words, breaks: breaks, except: counted.map(\.words))
        let days = counted.reduce(into: Set(dates.map(\.day))) { $0.formUnion($1.days) }
        if !counted.isEmpty, !dates.isEmpty, days.count > 1 { return true }
        // "Jutro, czyli czternastego": tomorrow is counted too, but only beside the date is it a reading of it.
        return words.indices.contains { index in
            let offset: Int? =
                switch words[index] {
                case "tomorrow", "jutro", "jutra": 1
                case "pojutrze": 2
                default: nil
                }
            guard let offset, !counted.contains(where: { $0.words.contains(index) }) else { return false }
            return dates.contains { date in
                let isBeside =
                    date.words.lowerBound > index
                    ? Self.joins(words[(index + 1)..<date.words.lowerBound])
                    : date.words.upperBound <= index && Self.joins(words[date.words.upperBound..<index])
                return isBeside && date.day != meetingDay.adding(days: offset)
            }
        }
    }

    /// "A week on Thursday, the 11th", "za 2 tygodnie w środę 8 września". A count of next week is read by the weekday
    /// readers, so it is not among them.
    func countsBesideTheirDates(in words: [String], breaks: Set<Int>) -> [Pair] {
        guard !words.contains(where: { Self.alternatives.contains($0) || Self.lengthWords.contains($0) }) else {
            return []
        }
        let counted = counts(in: words, breaks: breaks)
        let dates = writtenDates(in: words, breaks: breaks, except: counted.map(\.words))
        return counted.compactMap { count in
            guard count.isCertain, !count.isNextWeek, count.days.count == 1, let day = count.days.first,
                let date = dates.first(where: { $0.words.lowerBound >= count.words.upperBound }),
                date.day == day, Self.joins(words[count.words.upperBound..<date.words.lowerBound]),
                // "That's Friday the 15th" of a Thursday is not the counted day.
                words[count.words.upperBound..<date.words.lowerBound].allSatisfy({ word in
                    !Self.isWeekday(word) || Self.weekday(word) == day.weekday
                })
            else { return nil }
            return Pair(count: count.words, said: count.words.lowerBound..<date.words.upperBound, day: day)
        }
    }

    /// "A fortnight today", "a week tomorrow": a count that is not computed, so the word it counts from is not the day.
    static func saysUncomputedCount(_ text: String) -> Bool {
        ActionRegex.contains(
            " fortnight | (?:a|one|two|three|\\d{1,2}) weeks? (?:today|tomorrow|tonight) ", in: text)
    }

    /// Monday is 0, in either language.
    static func weekday(_ word: String) -> Int? {
        (plWeekdays + enWeekdays).firstIndex { ActionRegex.fullMatch($0, word) != nil }.map { $0 % 7 }
    }

    /// What may stand between a count and the date it is said again as.
    private static func joins(_ words: ArraySlice<String>) -> Bool {
        let joining: Set<String> = [
            "that", "s", "is", "which", "so", "czyli", "to", "jest", "bedzie", "znaczy", "the", "on", "w", "we", "na",
        ]
        return words.allSatisfy { joining.contains($0) || isWeekday($0) }
    }

    func counts(in words: [String], breaks: Set<Int>) -> [Count] {
        var result: [Count] = []
        var index = 0
        while index < words.count {
            guard let count = count(in: words, at: index, breaks: breaks) else {
                index += 1
                continue
            }
            result.append(count)
            index = count.words.upperBound
        }
        return result
    }

    private func count(in words: [String], at start: Int, breaks: Set<Int>) -> Count? {
        func word(_ index: Int) -> String {
            // A clause that ends before this word ends the count with it.
            index < words.count && (index == start || !breaks.contains(index - 1)) ? words[index] : ""
        }
        func number(_ word: String) -> Int? {
            if word == "a" { return 1 }
            return ActionText.cardinal(word) ?? (word.count <= 2 ? Int(word) : nil)
        }
        func isCertain(before index: Int) -> Bool {
            guard index > 0, !breaks.contains(index - 1) else { return true }
            let doubting: Set<String> = [
                "for", "after", "before", "about", "around", "within", "over", "until", "till", "not", "nie", "po",
                "przed", "okolo", "przez", "co", "every",
            ]
            return !doubting.contains(words[index - 1])
        }
        /// The days this many days after "today", "tomorrow" or a weekday.
        func days(_ offset: Int, from base: String) -> Set<ActionDay>? {
            switch base {
            case "today", "now": return [meetingDay.adding(days: offset)]
            case "tomorrow": return [meetingDay.adding(days: offset + 1)]
            default:
                guard let weekday = Self.enWeekdays.firstIndex(of: base) else { return nil }
                let next = Self.nextWeekday(base: meetingDay, weekday: weekday)
                let bases = weekday == meetingDay.weekday ? [meetingDay, next] : [next]
                return Set(bases.map { $0.adding(days: offset) })
            }
        }
        /// The weekday right after or right before the words, in the week that lies `offset` days ahead.
        func inWeek(_ offset: Int, _ range: Range<Int>) -> (days: Set<ActionDay>, words: Range<Int>)? {
            let small: Set<String> = ["w", "we", "on", "na"]
            var after = range.upperBound
            if small.contains(word(after)) { after += 1 }
            let later = meetingDay.adding(days: offset)
            func dayOfThatWeek(_ index: Int) -> Set<ActionDay> { [later.adding(days: index - later.weekday)] }
            if let found = Self.weekday(word(after)) { return (dayOfThatWeek(found), range.lowerBound..<after + 1) }
            var before = range.lowerBound - 1
            if before > 0, small.contains(words[before]) { before -= 1 }
            guard before >= 0, !(before..<range.lowerBound).contains(where: breaks.contains),
                let found = Self.weekday(words[before])
            else { return nil }
            return (dayOfThatWeek(found), before..<range.upperBound)
        }

        let first = words[start]
        // "Two weeks from tomorrow", "a week on Thursday", "a week today".
        if let weeks = number(first), ["week", "weeks"].contains(word(start + 1)) {
            let hasPreposition = ["from", "on"].contains(word(start + 2))
            let base = start + (hasPreposition ? 3 : 2)
            guard hasPreposition || ["today", "tomorrow"].contains(word(base)),
                let found = days(7 * weeks, from: word(base))
            else { return nil }
            return Count(words: start..<base + 1, days: found, isCertain: isCertain(before: start))
        }
        // "A fortnight today", "a fortnight on Monday".
        let fortnight = first == "a" && word(start + 1) == "fortnight" ? start + 1 : start
        if word(fortnight) == "fortnight" {
            let base = fortnight + (["from", "on"].contains(word(fortnight + 1)) ? 2 : 1)
            let found = days(14, from: word(base))
            return Count(
                words: start..<(found == nil ? fortnight : base) + 1,
                days: found ?? [meetingDay.adding(days: 14)], isCertain: isCertain(before: start))
        }
        // "Za 3 tygodnie w piątek", "in two weeks", "za 2 dni".
        if first == "za" || first == "in" {
            var unit = start + 1
            var amount = 1
            if let said = number(word(unit)) {
                amount = said
                unit += 1
            }
            if ["dni", "dzien", "days", "day"].contains(word(unit)) {
                return Count(
                    words: start..<unit + 1, days: [meetingDay.adding(days: amount)],
                    isCertain: isCertain(before: start))
            }
            if ["tydzien", "tygodnie", "tygodni", "week", "weeks"].contains(word(unit)) {
                var end = unit + 1
                if word(end) == "from", ["now", "today"].contains(word(end + 1)) { end += 2 }
                let shifted = inWeek(7 * amount, start..<end)
                return Count(
                    words: shifted?.words ?? start..<end, days: shifted?.days ?? [meetingDay.adding(days: 7 * amount)],
                    isCertain: isCertain(before: start))
            }
            return nil
        }
        // "W przyszłym tygodniu we wtorek": without a weekday a week is no day.
        let isNextWeek =
            first == "next" && word(start + 1) == "week"
            || ActionRegex.fullMatch("przyszlym|nastepnym|kolejnym", first) != nil && word(start + 1) == "tygodniu"
        guard isNextWeek else { return nil }
        let begin = start > 0 && words[start - 1] == "w" ? start - 1 : start
        guard let shifted = inWeek(7, begin..<start + 2) else { return nil }
        return Count(
            words: shifted.words, days: shifted.days, isCertain: isCertain(before: begin), isNextWeek: true)
    }

    /// Whether a text names one of these days: as a date, a day of the month or a word such as "jutro", or by the
    /// weekday of one of them, whichever week it means.
    func names(oneOf days: Set<ActionDay>, in text: String) -> Bool {
        let (words, breaks) = Self.clauseWords(text)
        let weekdays = Set(days.map(\.weekday))
        return !resolve(text).isDisjoint(with: days)
            || words.contains { Self.weekday($0).map(weekdays.contains) == true }
            || writtenDates(in: words, breaks: breaks, except: []).contains { days.contains($0.day) }
    }

    /// The dates a text writes out, outside the words of its counts.
    private func writtenDates(
        in words: [String], breaks: Set<Int>, except counted: [Range<Int>]
    ) -> [(words: Range<Int>, day: ActionDay)] {
        var result: [(words: Range<Int>, day: ActionDay)] = []
        var taken = Set(counted.flatMap { Array($0) })
        for (index, word) in words.enumerated() where !taken.contains(index) {
            guard let month = Self.monthIndexOfWord(word) else { continue }
            var own: Set<Int> = []
            let days =
                Self.days(before: index, in: words, taking: &own) + Self.days(after: index, in: words, taking: &own)
            taken.formUnion(own)
            taken.insert(index)
            for said in days {
                if let date = year(for: month, day: said, base: meetingDay) {
                    result.append((min(index, own.min() ?? index)..<max(index, own.max() ?? index) + 1, date))
                }
            }
        }
        for (index, word) in words.enumerated() {
            guard let match = ActionRegex.fullMatch("(\\d{1,2})\\.(\\d{1,2})(?:\\.(\\d{4}))?", word), match.count > 3,
                let day = match[1].flatMap(Int.init), let monthText = match[2], let month = Int(monthText),
                Self.isNumericDate(words, at: index, month: monthText, hasYear: match[3] != nil),
                let date = match[3].flatMap(Int.init).map({ ActionDay(year: $0, month: month, day: day) })
                    ?? year(for: month, day: day, base: meetingDay)
            else { continue }
            taken.insert(index)
            result.append((index..<index + 1, date))
        }
        for bare in Self.bareDays(in: words, except: taken, breaks: breaks)
        where bare.isCertain || bare.start > 0 && Self.isWeekday(words[bare.start - 1]) {
            if let date = next(dayOfMonth: bare.day) { result.append((bare.start..<bare.start + 1, date)) }
        }
        return result.sorted { $0.words.lowerBound < $1.words.lowerBound }
    }
}
