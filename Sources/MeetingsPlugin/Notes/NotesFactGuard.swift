import Foundation
import LintelCore

/// Checks the facts of notes the model wrote itself (the whole-transcript track), against the WHOLE cleaned
/// transcript and the speaker labels. It checks facts, not words: a rewritten sentence passes, a number, date,
/// weekday, hour, name or owner that nobody said does not.
///
/// What the guard promises:
/// - a line that fails is removed, never replaced by transcript text: every line of the result is a line of the
///   answer, at most without its owner or due date, or cut to a limit;
/// - the summary is never composed from the items; if no sentence of it passes there is no summary;
/// - links, images, HTML, control and bidi characters never reach the notes;
/// - only counters and codes leave this type; it never logs text.
///
/// What it cannot see (named limits): a false sentence without a number, date or proper noun passes. A capitalised
/// word at the START of a sentence is not checked as a name: an ordinary word the meeting did not say as such
/// ("Skipping…", "Zdecydowano…") opens many good lines, so dropping every such line would cost more than the rare
/// invented person it removes; an invented person who opens a line passes, and the quality gate counts such
/// sentences by hand. A capitalised word after a colon or a semicolon is checked as a name, and so is the owner
/// field; a capitalised ordinary word there is a known false removal, because a model capitalises after a colon
/// where Polish style does not ("Ryzyko: Opóźnienie …"). A clock time is checked by its hour against the spoken
/// numbers and hours, and by its minutes: every field after the hour must be said too or be zero, or come from a
/// clock phrase the meeting said ("half past ten", "wpół do jedenastej", "za kwadrans czwarta"), so an invented
/// "22:45" goes while "22:00" and "10:30" after "half past ten" stand. A decimal must have been said as that
/// decimal (Polish "półtora" is "1.5", never "15"), a number with a magnitude ("15 tys.", "2,5 mln") with that
/// magnitude or on its own in a meeting that says it, and a numeric date ("15.03") stands when its day and month were said. The other ways people say a
/// number are in `NotesSaidFigures`; a weekday or a month said in English backs the Polish one and the reverse.
struct NotesFactGuard: Sendable {
    enum Rule: String, Sendable, CaseIterable { case numbers, dates, names, shape }

    struct Report: Equatable, Sendable {
        /// Lines (and summary sentences) removed because the recording does not back them
        /// (`notes_dropped_count`).
        var dropped = 0
        var droppedByRule: [Rule: Int] = [:]
        var personReset = 0
        var dueRemoved = 0
        var timesOmitted = 0
        /// Lines in which a link, image, tag or control character was removed but the line stayed.
        var shapeStripped = 0
        /// Lines and items cut because of a limit (not counted as dropped).
        var cutToLimit = 0
        /// Topics whose name the guard refused; their points moved to "Other". Not counted in `dropped`.
        var topicNameRefused = 0
    }

    static let maxOpen = NotesLayout.maxOpenQuestions
    static let maxPointsPerTopic = NotesLayout.maxPointsPerTopic
    static let maxLineWords = 25
    static let maxSummarySentences = NotesLayout.maxIntroSentences
    static let maxSummaryWords = NotesLayout.maxIntroWords

    private let material: Material
    private let durationMs: Int
    private let limits: NotesListLimits
    /// The words of the names of the Mac's owner.
    private let ownerWords: [String]

    /// The most topics the notes of this meeting show (`NotesLayout.maxTopics`); the closing "Other" is extra.
    var maxTopics: Int { NotesLayout.maxTopics(durationMs: durationMs) }

    /// `durationMs` is the length of the meeting; without it the last utterance plus one minute. `limits` without a
    /// value are those of this conversation; `owner` are the names of the Mac's owner (`NotesUtterance.ownerNames`).
    init(utterances: [NotesUtterance], durationMs: Int? = nil, limits: NotesListLimits? = nil, owner: [String] = []) {
        material = Material(utterances: utterances)
        self.durationMs = durationMs ?? ((utterances.map(\.startMs).max() ?? 0) + 60_000)
        self.limits = limits ?? .forConversation(utterances)
        ownerWords = owner.flatMap { NotesText.words($0) }
    }

    func check(_ draft: NotesDraft) -> (draft: NotesDraft, report: Report) {
        var report = Report()
        var result = NotesDraft()

        if let title = draft.title, let kept = vet(title, lenientNames: true, cap: false, &report) {
            result.title = NotesText.truncated(kept, limit: 120)
        }
        if let summary = draft.summary { result.summary = vetSummary(summary, &report) }

        for item in draft.decisions {
            guard let text = vet(item.text, &report) else { continue }
            result.decisions.append(.init(timeMs: time(item.timeMs, &report), text: text))
        }
        var isOwners: [Bool] = []
        for task in draft.tasks {
            guard let text = vet(task.text, &report) else { continue }
            var person = task.person.map { clean($0).text }.flatMap { $0.isEmpty ? nil : $0 }
            // Asked before the reset below: the default own label is no person, and still says whose task it is.
            isOwners.append(person.map(isOwner) ?? false)
            if let name = person, !material.knowsPerson(name) {
                person = nil
                report.personReset += 1
            }
            var due = task.due.map { clean($0).text }.flatMap { $0.isEmpty ? nil : $0 }
            if let words = due, !material.saidDue(words) {
                due = nil
                report.dueRemoved += 1
            }
            result.tasks.append(.init(timeMs: time(task.timeMs, &report), person: person, due: due, text: text))
        }
        var refusedPoints: [String] = []
        for topic in draft.topics {
            var name = topic.name
            var refused = false
            if let given = name {
                // A refused name is not a dropped line: its points are kept under "Other".
                var scratch = Report()
                name = vet(given, cap: false, &scratch)
                if name == nil {
                    refused = true
                    report.topicNameRefused += 1
                } else {
                    report.shapeStripped += scratch.shapeStripped
                }
            }
            var points: [String] = []
            for point in topic.points {
                if let kept = vet(point, &report) { points.append(kept) }
            }
            guard !points.isEmpty else { continue }
            if refused {
                refusedPoints.append(contentsOf: points)
            } else {
                result.topics.append(.init(name: name, points: points, isOther: topic.isOther))
            }
        }
        for text in draft.open {
            if let kept = vet(text, &report) { result.open.append(kept) }
        }

        // The limits, shown in the order of the answer; nothing is put back.
        func limited<T>(_ items: [T], _ limit: Int) -> [T] {
            if items.count > limit { report.cutToLimit += items.count - limit }
            return Array(items.prefix(limit))
        }
        result.decisions = limited(result.decisions, limits.decisions)
        report.cutToLimit += max(0, result.tasks.count - limits.tasks)
        result.tasks = Self.chosen(result.tasks, isOwners: isOwners, limit: limits.tasks)
        result.open = limited(result.open, Self.maxOpen)
        result.topics = limited(result.topics, maxTopics).map { topic in
            var topic = topic
            topic.points = limited(topic.points, Self.maxPointsPerTopic)
            return topic
        }
        if !refusedPoints.isEmpty {
            result.topics.append(
                .init(name: nil, points: limited(refusedPoints, Self.maxPointsPerTopic), isOther: true))
        }
        return (result, report)
    }

    /// The tasks that stay when there are more than `limit`: the first `NotesListLimits.short.tasks` (the actions are
    /// given those, `ActionTaskLines.offered`), then the owner's, then those with a date, then the rest. They keep the
    /// order of the answer.
    private static func chosen(_ tasks: [NotesDraft.Task], isOwners: [Bool], limit: Int) -> [NotesDraft.Task] {
        guard tasks.count > limit else { return tasks }
        func rank(_ index: Int) -> Int {
            if index < NotesListLimits.short.tasks { return 0 }
            if isOwners[index] { return 1 }
            return tasks[index].due == nil ? 3 : 2
        }
        return tasks.indices.sorted { (rank($0), $0) < (rank($1), $1) }.prefix(limit).sorted().map { tasks[$0] }
    }

    private func isOwner(_ person: String) -> Bool {
        if person == SpeakerLabels.me { return true }
        let words = NotesText.words(person).filter { $0.count >= 2 }
        return !words.isEmpty && words.allSatisfy { word in ownerWords.contains { NotesText.namesMatch(word, $0) } }
    }

    // MARK: Lines

    /// The text of one line when it passes: shape cleaned, facts checked, cut to the word limit.
    private func vet(_ raw: String, lenientNames: Bool = false, cap: Bool = true, _ report: inout Report) -> String? {
        let cleaned = clean(raw)
        guard !cleaned.text.isEmpty else {
            drop(.shape, &report)
            return nil
        }
        if let rule = problem(in: cleaned.text, lenientNames: lenientNames) {
            drop(rule, &report)
            return nil
        }
        if cleaned.changed { report.shapeStripped += 1 }
        guard cap else { return cleaned.text }
        let words = cleaned.text.split(whereSeparator: \.isWhitespace)
        guard words.count > Self.maxLineWords else { return cleaned.text }
        report.cutToLimit += 1
        return words.prefix(Self.maxLineWords).joined(separator: " ")
    }

    private func drop(_ rule: Rule, _ report: inout Report) {
        report.dropped += 1
        report.droppedByRule[rule, default: 0] += 1
    }

    private func time(_ ms: Int?, _ report: inout Report) -> Int? {
        guard let ms else { return nil }
        if ms > durationMs {
            report.timesOmitted += 1
            return nil
        }
        return ms
    }

    private func vetSummary(_ raw: String, _ report: inout Report) -> String? {
        let flat = clean(raw)
        var kept: [String] = []
        for sentence in Self.sentences(of: flat.text) {
            if let rule = problem(in: sentence, lenientNames: false) {
                drop(rule, &report)
            } else {
                kept.append(sentence)
            }
        }
        if flat.changed, !kept.isEmpty { report.shapeStripped += 1 }
        // At most three sentences and 70 words: a prefix of whole sentences that fits the limits.
        var shown: [String] = []
        var words = 0
        for sentence in kept {
            let count = sentence.split(whereSeparator: \.isWhitespace).count
            // The intro is a prefix of whole sentences: the first one that does not fit ends it, so a later sentence
            // never follows a skipped one without the sentence it refers to (and nothing is cut in the middle).
            if shown.count >= Self.maxSummarySentences || count > Self.maxSummaryWords
                || words + count > Self.maxSummaryWords
            {
                report.cutToLimit += 1
                break
            }
            shown.append(sentence)
            words += count
        }
        let text = shown.joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    static func sentences(of text: String) -> [String] {
        let characters = Array(text)
        var cuts = [0]
        for token in NotesText.tokens(text) where token.sentenceEnd != nil && token.start > 0 {
            cuts.append(token.start)
        }
        cuts.append(characters.count)
        var result: [String] = []
        for index in 0..<(cuts.count - 1) where cuts[index] < cuts[index + 1] {
            let piece = String(characters[cuts[index]..<cuts[index + 1]]).trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { result.append(piece) }
        }
        return result
    }

    // MARK: Shape

    private func clean(_ raw: String) -> (text: String, changed: Bool) {
        var text = MarkdownText.cleaned(raw, keepNewlines: false)
        text = text.replacing(/!\[[^\]]*\]\([^)]*\)/, with: "")
        text = text.replacing(/\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }
        text = text.replacing(/<[^<>]*>/, with: "")
        text = text.replacing(/(?i)\b(?:https?|ftp|file|mailto):\S*/, with: "")
        text = text.replacing(/(?i)\bwww\.\S+/, with: "")
        for unit in NotesText.linkUnits(text) where !material.links.contains(unit) && !Self.isMeasure(unit) {
            text = text.replacing(unit, with: "", maxReplacements: 20)
        }
        text = text.replacing(/\ {2,}/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let original = MarkdownText.cleaned(raw, keepNewlines: false).trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, text != original)
    }

    /// "2.6-metre" and "1.2-litre" look like addresses to `linkUnits` and are measures: digits up to the last dot
    /// and a digit after it, where no domain ends.
    private static func isMeasure(_ unit: String) -> Bool {
        unit.wholeMatch(of: /(?:\d[\d\-]*\.)+\d[\p{L}\p{N}_\-]*/) != nil
    }

    // MARK: Facts

    private func problem(in text: String, lenientNames: Bool) -> Rule? {
        if !material.numbersAreBacked(in: text) { return .numbers }
        if !material.datesAreBacked(in: text) { return .dates }
        if !(lenientNames && Self.looksTitleCased(text)), !material.namesAreSaid(in: text) { return .names }
        return nil
    }

    private static func looksTitleCased(_ text: String) -> Bool {
        let tokens = NotesText.tokens(text).filter { $0.word.count > 2 }
        return tokens.count >= 3 && Double(tokens.filter(\.capitalised).count) / Double(tokens.count) >= 0.7
    }
}

// MARK: Material

extension NotesFactGuard {
    /// What was said: every word of the cleaned transcript and the speaker labels, in the forms the rules compare.
    fileprivate struct Material: Sendable {
        let words: Set<String>
        let byInitial: [Character: [String]]
        let values: Set<Int>
        /// `values` without the tenths of "półtora", which are no whole number.
        let wholeValues: Set<Int>
        /// The numbers in the other ways people say them.
        let said: NotesSaidFigures
        let units: Set<String>
        let hours: Set<Int>
        let temporal: Set<String>
        let relative: Set<Int>
        let links: Set<String>
        /// The clock times the meeting said as a phrase ("half past ten", "wpół do jedenastej", "kwadrans po
        /// trzeciej"), as minutes on a 12-hour clock: a model writes them down as digits ("10:30").
        let phraseTimes: Set<Int>
        /// The words a line may use for a number that are mostly a pronoun in the meeting's language: "ten" and
        /// "one" are the numbers 10 and 1 only in an English meeting.
        let ambiguous: Set<String>

        init(utterances: [NotesUtterance]) {
            var all: [String] = []
            var units: Set<String> = []
            var links: Set<String> = []
            var phraseTimes: Set<Int> = []
            for utterance in utterances {
                let text = utterance.text
                all.append(contentsOf: NotesText.words(text))
                all.append(contentsOf: NotesText.words(utterance.speaker))
                units.formUnion(NotesText.numberUnits(text))
                links.formUnion(NotesText.linkUnits(text))
                phraseTimes.formUnion(Self.clockPhraseTimes(in: text))
            }
            var set = Set(all)
            // A name the recognition split in two ("szybko pak") is still said as one.
            for index in all.indices.dropLast() { set.insert(all[index] + all[index + 1]) }
            words = set
            byInitial = Dictionary(grouping: set, by: { $0.first ?? " " })
            let language = NotesLanguage.dominant(in: utterances.map(\.text).joined(separator: " "))
            // Outside an English meeting "ten" is the Polish pronoun (this) and "one" the Polish "they", never
            // the numbers 10 and 1: both are left out of the spoken numbers.
            let numbers = language == .english ? all : all.map { ["ten", "one"].contains($0) ? "_" : $0 }
            values = NotesNumberForms.spokenValues(numbers)
            let fractions: Set = ["poltora", "poltorej"]
            wholeValues = NotesNumberForms.spokenValues(numbers.map { fractions.contains($0) ? "_" : $0 })
            said = NotesSaidFigures(texts: utterances.map(\.text), language: language)
            ambiguous = language == .english ? ["second", "sto", "stu"] : ["second", "sto", "stu", "ten", "one"]
            self.units = units
            hours = NotesNumberForms.spokenHours(all)
            temporal = Set(all.compactMap { Temporal.group(of: $0) })
            relative = Set(all.compactMap { Self.relativeGroup(of: $0) })
            self.links = links
            self.phraseTimes = phraseTimes
        }

        /// The clock times a text names as phrases, in minutes on a 12-hour clock: "half past ten" and "wpół do
        /// jedenastej" are both 10:30, "quarter to four" and "za kwadrans czwarta" both 3:45.
        static func clockPhraseTimes(in text: String) -> Set<Int> {
            let characters = Array(text)
            let tokens = NotesText.tokens(text)
            let words = tokens.map(\.word)
            var times: Set<Int> = []
            func add(hour: Int, minute: Int) {
                // A 12-hour clock, where 0 is twelve: "quarter to one" names the 45 of 12:45.
                guard (0...23).contains(hour) else { return }
                times.insert((((hour % 12) + 12) % 12) * 60 + minute)
            }
            /// Only white space lies between the word and the next one: a full stop or a comma ends the hour.
            func runsOn(after index: Int) -> Bool {
                guard index + 1 < tokens.count else { return false }
                let gap = tokens[index].end..<max(tokens[index].end, tokens[index + 1].start)
                return characters[gap].allSatisfy(\.isWhitespace)
            }
            func hour(at index: Int) -> Int? {
                guard index < words.count else { return nil }
                // A compound hour is two words ("dwudziestej pierwszej" is 21), preferred over its first word.
                let pair = Array(words[index...].prefix(runsOn(after: index) ? 2 : 1))
                return NotesNumberForms.spokenHours(pair).first { $0 > 20 } ?? phraseHour(words[index])
            }
            for (index, word) in words.enumerated() {
                switch word {
                case "half", "quarter":
                    // "half past ten", "quarter past ten", "quarter to ten".
                    guard let next = index + 1 < words.count ? words[index + 1] : nil, let named = hour(at: index + 2)
                    else { continue }
                    let past = word == "half" ? 30 : 15
                    if next == "past" { add(hour: named, minute: past) }
                    if next == "to" { add(hour: named - 1, minute: 60 - past) }
                case "wpol", "pol":
                    // "wpół do jedenastej" ("w pół do" is the same phrase).
                    // Its hour is an ordinal or digits: a count ("pół do dwóch tygodni") names no hour.
                    guard index + 2 < words.count, words[index + 1] == "do",
                        Int(words[index + 2]) != nil || !NotesNumberForms.spokenHours([words[index + 2]]).isEmpty,
                        let named = hour(at: index + 2)
                    else { continue }
                    add(hour: named - 1, minute: 30)
                case "kwadrans":
                    if index > 0, words[index - 1] == "za" {
                        // "za kwadrans czwarta".
                        guard let named = hour(at: index + 1) else { continue }
                        add(hour: named - 1, minute: 45)
                        continue
                    }
                    guard index + 1 < words.count, let named = hour(at: index + 2) else { continue }
                    if words[index + 1] == "po" { add(hour: named, minute: 15) }
                    if words[index + 1] == "do" { add(hour: named - 1, minute: 45) }
                default:
                    break
                }
            }
            return times
        }

        /// The hour a clock phrase names: a Polish ordinal ("jedenastej" is 11) or an English number word
        /// ("ten" is 10). A magnitude word names no hour; `add` refuses what is not an hour of the day.
        private static func phraseHour(_ word: String) -> Int? {
            NotesNumberForms.spokenHours([word]).first ?? NotesNumberForms.spokenValues([word]).first
        }

        /// The numbers of a line of the notes. A number passes when it was said as it is written, or in one of the
        /// ways of `NotesSaidFigures`; a magnitude behind it was said with it.
        func numbersAreBacked(in text: String) -> Bool {
            said.lineNumbers(in: text).allSatisfy(isBacked) && wordNumbersAreSaid(in: text)
        }

        private func isBacked(_ number: NotesSaidFigures.LineNumber) -> Bool {
            if let joined = number.withSuffix, units.contains(joined) { return true }
            let asWritten = isSaid(number.written, among: wholeValues, tenths: false)
            if let magnitude = number.magnitude {
                // "15 mln" is not said by "15 tysięcy", nor by fifteen of anything.
                return number.written.split(separator: "-").allSatisfy { part in
                    guard let value = NotesSaidFigures.hundredths(String(part)),
                        let scaled = NotesSaidFigures.bounded(value, times: magnitude)
                    else { return false }
                    return said.said(value, with: magnitude) || said.backs(scaled, unit: number.unit)
                }
            }
            if asWritten { return true }
            if let value = NotesSaidFigures.hundredths(number.written) {
                return said.backs(value, unit: number.unit)
                    || (said.clockHours.contains(value) && number.closesTime
                        && number.previousWord.map(NotesSaidFigures.timeWords.contains) == true)
            }
            // A range ("25-27"): each end on its own.
            let parts = number.written.split(separator: "-").map(String.init)
            return parts.count > 1
                && parts.allSatisfy { part in
                    isSaid(part, among: wholeValues, tenths: false)
                        || NotesSaidFigures.hundredths(part).map { said.backs($0, unit: number.unit) } == true
                }
        }

        /// The numbers of a due date, read the plain way only.
        func numbersAreSaid(in text: String) -> Bool {
            NotesText.numberUnits(text).allSatisfy { isSaid($0, among: values, tenths: true) }
                && wordNumbersAreSaid(in: text)
        }

        /// One number written with digits, against the words of the meeting. `tenths` lets "1.4" stand for a
        /// meeting that said "fourteen", which only a due date still does.
        private func isSaid(_ unit: String, among values: Set<Int>, tenths: Bool) -> Bool {
            if units.contains(unit) { return true }
            if unit.contains(":") {
                let pieces = unit.split(separator: ":")
                let fields = pieces.compactMap { Int($0.prefix { $0.isNumber }) }
                // A field that does not fit in an `Int` is refused, never skipped over.
                guard fields.count == pieces.count, let hour = fields.first else { return false }
                let minute = fields.count > 1 ? fields[1] : 0
                // A clock phrase the meeting said ("half past ten") backs the hour it names and the minutes
                // written for it, which the bare numbers of the phrase do not ("30" was never said).
                // Only a minute of the clock is summed: a huge one would overflow and trap (R7).
                let isMinute = (0...59).contains(minute)
                let byPhrase = fields.count <= 2 && isMinute && phraseTimes.contains((hour % 12) * 60 + minute)
                if !byPhrase, !(values.contains(hour) || hours.contains(hour) || hours.contains(hour % 12)) {
                    return false
                }
                // The minutes (and seconds) too: "22:45" says nothing about 45 if only 22 was spoken.
                return fields.dropFirst().allSatisfy { field in
                    field == 0 || values.contains(field) || hours.contains(field) || (byPhrase && field == minute)
                }
            }
            // "4,200": a thousands separator, not a decimal.
            let pieces = unit.split(separator: ".", omittingEmptySubsequences: false)
            if pieces.count == 2, pieces[1].count == 3, pieces[1].allSatisfy(\.isNumber),
                let head = Int(pieces[0]), pieces[0].count <= 3, let tail = Int(pieces[1]),
                values.contains(head * 1000 + tail)
            {
                return true
            }
            if unit.contains(where: { ".,/-".contains($0) }) {
                let parts = unit.split { ".,/-".contains($0) }.compactMap { Int($0.prefix { $0.isNumber }) }
                if unit.contains("."), parts.count > 1, !unit.contains("/") {
                    // "1.5": a decimal; "15.03": a date. The halves said on their own ("jeden", "cztery") back no
                    // decimal. Both parts are bounded, so the sum cannot overflow: an unreadable part is missing
                    // from `parts`, which can put a huge number in the second place.
                    if tenths, parts.count == 2, pieces.count == 2, pieces[1].count == 1, parts[0] <= 1_000_000,
                        parts[1] <= 9, values.contains(parts[0] * 10 + parts[1])
                    {
                        return true
                    }
                    return Self.isSaidDate(parts, values: values, temporal: temporal)
                }
                if !parts.isEmpty, parts.allSatisfy({ values.contains($0) }) { return true }
                return Self.isSaidDate(parts, values: values, temporal: temporal)
            }
            return Int(unit.prefix { $0.isNumber }).map(values.contains) == true
        }

        private func wordNumbersAreSaid(in text: String) -> Bool {
            // Digits are checked on their own; a magnitude word right after one ("28 tysięcy") belongs to it.
            var masked: [String] = []
            for word in NotesText.words(text) {
                if Int(word) != nil {
                    masked.append("#")
                } else if masked.last == "#", NotesNumberForms.isMagnitude(word) {
                    continue
                } else if ambiguous.contains(word) {
                    masked.append("_")
                } else {
                    masked.append(word)
                }
            }
            return NotesNumberForms.spokenValues(masked, skipOne: true).isSubset(of: values)
        }

        /// A numeric date (`15.03`, `15/03/2026`) whose day was said as a number and whose month was said as a
        /// month name; with a year, the year must be said too.
        private static func isSaidDate(_ parts: [Int], values: Set<Int>, temporal: Set<String>) -> Bool {
            guard (2...3).contains(parts.count), (1...31).contains(parts[0]),
                let group = Temporal.monthGroup(parts[1]), values.contains(parts[0]), temporal.contains(group)
            else { return false }
            return parts.count == 2 || values.contains(parts[2])
        }

        func datesAreSaid(in text: String) -> Bool {
            NotesText.words(text).allSatisfy { word in
                guard let group = Temporal.group(of: word) else { return true }
                return temporal.contains(group)
            }
        }

        /// The weekdays and months of a line: said in the line's language, or in the other one of a mixed meeting.
        func datesAreBacked(in text: String) -> Bool {
            NotesText.words(text).allSatisfy { word in
                guard let group = Temporal.group(of: word) else { return true }
                return temporal.contains(group)
                    || Self.translations.contains { pair in
                        (pair.0 == group && temporal.contains(pair.1))
                            || (pair.1 == group && temporal.contains(pair.0))
                    }
            }
        }

        /// The same weekday or month in Polish and English. May and March are left out: "may" and "march" are verbs.
        private static let translations: [(String, String)] = [
            ("poniedzialek", "monday"), ("wtorek", "tuesday"), ("sroda", "wednesday"), ("czwartek", "thursday"),
            ("piatek", "friday"), ("sobota", "saturday"), ("niedziela", "sunday"), ("styczen", "january"),
            ("luty", "february"), ("kwiecien", "april"), ("czerwiec", "june"),
            ("lipiec", "july"), ("sierpien", "august"), ("wrzesien", "september"), ("pazdziernik", "october"),
            ("listopad", "november"), ("grudzien", "december"),
        ]

        func namesAreSaid(in text: String) -> Bool {
            for (position, token) in NotesText.tokens(text).enumerated() where token.capitalised {
                let word = token.word
                guard word.count >= 2, !word.contains(where: \.isNumber) else { continue }
                if Self.isCapitalisedForPlace(token, isFirst: position == 0) { continue }
                if !isKnown(word) { return false }
            }
            return true
        }

        /// A capital that only marks the start of the line is not a name: it passes unchecked, because an
        /// ordinary word the meeting did not say as such ("Skipping…", "Zdecydowano…") opens many lines. A capital
        /// after a colon or a semicolon (`Ustalenia: Zenon …`) is a name in both languages, so that one is checked.
        static func isCapitalisedForPlace(_ token: NotesText.WordToken, isFirst: Bool) -> Bool {
            guard token.startsSentence else { return false }
            // The first word of the line (a quotation mark or a bracket before it changes nothing), or the first
            // after a full stop, exclamation or question mark.
            return isFirst || token.sentenceEnd != nil
        }

        private func isKnown(_ word: String) -> Bool {
            if words.contains(word) { return true }
            guard let initial = word.first else { return true }
            for other in byInitial[initial] ?? [] where Self.isClose(word, other) { return true }
            // A garbled first letter ("prelzie" for "Brelsie") is close by edit distance only.
            for other in words where abs(other.count - word.count) <= 2 && Self.isNear(word, other) { return true }
            return false
        }

        static func isNear(_ first: String, _ second: String) -> Bool {
            guard min(first.count, second.count) >= 5 else { return false }
            return NotesText.editDistance(Array(first), Array(second), limit: 2) <= 2
        }

        static func isClose(_ first: String, _ second: String) -> Bool {
            if NotesText.wordsMatch(first, second) || NotesText.namesMatch(first, second) { return true }
            let shortest = min(first.count, second.count)
            if shortest >= 4 {
                // Spec: an edit distance up to 2, so a name the recognition garbled and the model corrected
                // ("brelzo" → "Brelsa") still stands. Two edits are allowed from five letters up.
                let limit = max(first.count, second.count) >= 5 ? 2 : 1
                if NotesText.editDistance(Array(first), Array(second), limit: limit) <= limit { return true }
                let a = Array(first)
                let b = Array(second)
                var shared = 0
                while shared < shortest, a[shared] == b[shared] { shared += 1 }
                if shared >= 4, Double(shared) >= 0.7 * Double(shortest) { return true }
            }
            return false
        }

        /// An owner: a real name that was said, in an utterance or as a label. A generic label names nobody.
        func knowsPerson(_ person: String) -> Bool {
            if NotesGuard.isGenericLabel(person) { return false }
            let tokens = NotesText.words(person).filter { $0.count >= 2 }
            guard !tokens.isEmpty else { return false }
            return tokens.allSatisfy { token in
                if words.contains(token) { return true }
                return (byInitial[token.first ?? " "] ?? []).contains { NotesText.namesMatch(token, $0) }
            }
        }

        /// A due date: every word of three letters or more was said (allowing for the case ending), every number
        /// and weekday too.
        func saidDue(_ due: String) -> Bool {
            guard numbersAreSaid(in: due), datesAreSaid(in: due) else { return false }
            return NotesText.words(due).filter { $0.count >= 3 && Int($0) == nil }.allSatisfy { word in
                if words.contains(word) { return true }
                if let group = Self.relativeGroup(of: word), relative.contains(group) { return true }
                return (byInitial[word.first ?? " "] ?? []).contains { NotesText.wordsMatch(word, $0) }
            }
        }

        private static let relativeGroups: [[String]] = [
            ["jutr", "tomorrow"], ["dzis", "today", "tonight"], ["pojutrz"], ["wczoraj", "yesterday"],
            ["tydzien", "tygodn", "week"], ["miesiac", "miesie", "month"], ["kwartal", "quarter"],
            ["konc", "koni", "end"], ["przyszl", "nastepn", "next"],
        ]

        static func relativeGroup(of word: String) -> Int? {
            relativeGroups.firstIndex { $0.contains { word.hasPrefix($0) } }
        }
    }
}
