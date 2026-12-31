import Foundation
import LintelKit

@testable import MeetingsPlugin

/// The synthetic meetings of `scripts/actions-eval/`, run through the app's own prompt, parser, guard and merger and
/// graded as LIN-54 asks. It calls no model: the answers are the caller's. Every meeting is fictional, so a report may
/// name meetings and cards.
enum ActionsEval {
    static let timeZone = TimeZone(identifier: "Europe/Warsaw") ?? .gmt
    /// One connected app per kind; Jira is a task tracker, so another person's own ticket is a card.
    static var targets: [ActionTarget] { PipelineFixtures.targets }

    // MARK: The meetings

    struct Line: Sendable {
        var speaker: String
        var text: String
    }

    struct Persons: Sendable {
        var required: [[String]]
        var optional: [[String]]
    }

    /// A gold field that is scored: what it must be, `nil` for "the card must leave it empty".
    enum Expected: Sendable {
        case words([String])
        case persons(Persons)
        case oneOf([String]?)
        case time(String?)
        case flag(Bool)
    }

    struct GoldAction: Sendable {
        var id: String
        var types: [String]
        var evidence: Set<Int>
        var fields: [String: Expected]
        /// `nil` in the sets that do not say.
        var needsFile: Bool?

        /// The app's kinds for the gold's types. A CRM record is never proposed (R2), so it has none.
        var kinds: Set<ActionKind> {
            let map: [String: ActionKind] = [
                "email": .mail, "calendar": .event, "jira": .task, "task": .task, "slack": .message,
            ]
            return Set(types.compactMap { map[$0] })
        }
    }

    struct Trap: Sendable {
        var kind: String
        var evidence: Set<Int>
    }

    struct Meeting: Sendable {
        var id: String
        var language: String
        var day: ActionDay
        var user: String
        var lines: [Line]
        var actions: [GoldAction]
        var traps: [Trap]
        /// The answers are Claude's: see `ActionsWriter.trustsNameInQuote`.
        var trustsNameInQuote = false

        var startedAt: Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = ActionsEval.timeZone
            let parts = DateComponents(year: day.year, month: day.month, day: day.day, hour: 10)
            return calendar.date(from: parts) ?? .distantPast
        }

        /// A line is one segment whose id is its number in the file, the number the gold's evidence uses. Every meeting
        /// is read as a call: the user on the microphone, the others on system audio.
        var document: MeetingDocument {
            var names: [String] = []
            for line in lines where !names.contains(line.speaker) { names.append(line.speaker) }
            let speakers = names.enumerated().map { index, name in
                MeetingDocument.Speaker(
                    id: Int64(index + 1), label: name, isSelf: name == user, channel: name == user ? .mic : .system)
            }
            return MeetingDocument(
                id: 1, uuid: id, startedAt: startedAt, durationMs: lines.count * 10_000, title: id, status: .ready,
                speakerMode: .diarized, audioState: .deleted, notesMarkdown: nil, notesStatus: .ok,
                notesDroppedCount: 0, speakers: speakers,
                segments: lines.enumerated().map { index, line in
                    let speaker = speakers.first { $0.label == line.speaker }
                    return .init(
                        id: Int64(index + 1), channel: speaker?.channel ?? .system, startMs: index * 10_000,
                        endMs: index * 10_000 + 500, speakerID: speaker?.id, text: line.text)
                })
        }

        var pipeline: ActionsPipeline {
            PipelineFixtures.pipeline(
                document, targets: ActionsEval.targets, timeZone: ActionsEval.timeZone,
                trustsNameInQuote: trustsNameInQuote)
        }
    }

    struct Unreadable: Error {
        var file: String
    }

    static func directory(_ name: String) -> URL {
        TestPaths.repoRoot.appending(path: "scripts/actions-eval/\(name)", directoryHint: .isDirectory)
    }

    /// Every meeting of a set, by id.
    static func meetings(in name: String) throws -> [Meeting] {
        let folder = directory(name)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        return try files.filter { $0.hasSuffix(".txt") }.sorted().map { file in
            let text = try String(contentsOf: folder.appending(path: file), encoding: .utf8)
            let gold = try Data(contentsOf: folder.appending(path: file.dropLast(4) + ".gold.json"))
            guard let meeting = meeting(text: text, gold: gold) else { throw Unreadable(file: file) }
            return meeting
        }
    }

    /// The format of `scripts/actions-eval/corpus.py`.
    static func meeting(text: String, gold: Data) -> Meeting? {
        var header: [String: String] = [:]
        var lines: [Line] = []
        for row in text.split(whereSeparator: \.isNewline) {
            if row.hasPrefix("# ") {
                let parts = row.dropFirst(2).split(separator: ":", maxSplits: 1)
                if parts.count == 2 { header[String(parts[0])] = parts[1].trimmingCharacters(in: .whitespaces) }
            } else if let match = String(row).wholeMatch(of: /\[[0-9]{2}:[0-9]{2}\] ([^:]+): (.+)/) {
                lines.append(Line(speaker: String(match.1), text: String(match.2)))
            } else {
                return nil
            }
        }
        let date = (header["date"] ?? "").split(separator: "-").compactMap { Int($0) }
        guard date.count == 3, let day = ActionDay(year: date[0], month: date[1], day: date[2]),
            let id = header["id"], let user = header["self"],
            let root = (try? JSONSerialization.jsonObject(with: gold)) as? [String: Any],
            let actions = root["actions"] as? [[String: Any]]
        else { return nil }
        let parsed = actions.compactMap(goldAction)
        let traps = (root["traps"] as? [[String: Any]] ?? []).compactMap { trap -> Trap? in
            guard let kind = trap["kind"] as? String, let evidence = trap["evidence"] as? [Int] else { return nil }
            return Trap(kind: kind, evidence: Set(evidence))
        }
        guard parsed.count == actions.count, traps.count == (root["traps"] as? [Any])?.count ?? 0 else { return nil }
        return Meeting(
            id: id, language: header["lang"] ?? "", day: day, user: user, lines: lines, actions: parsed, traps: traps)
    }

    /// `nil` for a field or a shape the grader does not know, so a set never loses a check silently.
    private static func goldAction(_ object: [String: Any]) -> GoldAction? {
        guard let id = object["id"] as? String, let types = object["type"] as? [String],
            let evidence = object["evidence"] as? [Int], let fields = object["fields"] as? [String: Any]
        else { return nil }
        var expected: [String: Expected] = [:]
        for (name, value) in fields {
            switch name {
            case "title", "must_mention":
                guard let words = value as? [String] else { return nil }
                expected[name] = .words(words)
            case "to", "participants":
                guard let groups = value as? [String: Any], let required = groups["required"] as? [[String]],
                    let optional = groups["optional"] as? [[String]]
                else { return nil }
                expected[name] = .persons(Persons(required: required, optional: optional))
            case "assignee", "date", "due":
                guard value is NSNull || value is [String] else { return nil }
                expected[name] = .oneOf(value as? [String])
            case "time":
                guard value is NSNull || value is String else { return nil }
                expected[name] = .time(value as? String)
            case "condition":
                guard let flag = value as? Bool else { return nil }
                expected[name] = .flag(flag)
            // The app writes no address into a detected card (D1), so it is never scored.
            case "to_emails": continue
            default: return nil
            }
        }
        return GoldAction(
            id: id, types: types, evidence: Set(evidence), fields: expected, needsFile: object["needs_file"] as? Bool)
    }

    // MARK: The fields of a card

    /// Whether the card has a place for the gold field. A mail has no day field and only an event has an hour, so what
    /// the gold says about those cannot be scored on the app's card.
    private static func isOnCard(_ field: String, _ kind: ActionKind) -> Bool {
        switch field {
        case "to": kind == .mail || kind == .message
        case "participants", "date", "time": kind == .event
        case "assignee", "due": kind == .task
        default: true
        }
    }

    static func text(_ card: DetectedAction, _ id: ActionFieldID) -> String {
        switch card.value(id.rawValue) {
        case .text(let text)?, .longText(let text)?: text
        default: ""
        }
    }

    /// The body of a mail or message, the description of an event or task.
    private static func body(_ card: DetectedAction) -> String {
        text(card, ActionCardContent.body) + text(card, ActionCardContent.description)
    }

    /// The subject or title; a message has none, so its words are read.
    private static func heading(_ card: DetectedAction) -> String {
        switch card.content.kind {
        case .mail: text(card, ActionCardContent.subject)
        case .message: card.content.title + " " + body(card)
        default: text(card, ActionCardContent.title)
        }
    }

    /// A person the card only suggests and asks about is no person of the card.
    static func people(_ card: DetectedAction, _ id: ActionFieldID) -> [String] {
        let suggested = card.content.flags.suggestedPeople ?? []
        return card.names(id.rawValue).filter { !suggested.contains($0) }
    }

    private static func moment(_ card: DetectedAction) -> (day: String?, time: String?) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        func written(_ date: Date) -> (String?, String?) {
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let day = iso(parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            return (day, String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0))
        }
        let id = card.content.kind == .event ? ActionCardContent.when : ActionCardContent.due
        // A day the card only suggests and asks about is no day of the card.
        if card.content.flags.unconfirmedDate { return (nil, nil) }
        switch card.value(id.rawValue) {
        case .date(.day(let year, let month, let day))?: return (iso(year, month, day), nil)
        case .date(.dateTime(let date))?: return written(date)
        case .timeRange(let range)?: return written(range.start)
        default: return (nil, nil)
        }
    }

    private static func iso(_ year: Int, _ month: Int, _ day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    // MARK: Names and numbers

    private static let stopWords: Set<String> = [
        "at", "from", "of", "the", "and", "team", "z", "ze", "i", "oraz", "pan", "pani", "panem", "panu", "pana", "mr",
        "mrs", "ms", "w", "we", "do", "dla", "na",
    ]

    /// `textnorm.names_match` of the harness: some word of one is a form of some word of the other.
    static func namesMatch(_ first: String, _ second: String) -> Bool {
        func words(_ name: String) -> [String] { ActionText.tokens(name).filter { !stopWords.contains($0) } }
        func isForm(_ heard: String, _ name: String) -> Bool {
            if heard == name { return true }
            let need = name.count <= 4 ? max(2, name.count - 1) : max(3, name.count - 2)
            return heard.count >= need && heard.prefix(need) == name.prefix(need)
        }
        return words(first).contains { a in words(second).contains { b in isForm(a, b) || isForm(b, a) } }
    }

    private static func personsAreRight(_ spec: Persons, _ names: [String]) -> Bool {
        let groups = spec.required + spec.optional
        return names.allSatisfy { name in groups.contains { $0.contains { namesMatch(name, $0) } } }
            && spec.required.allSatisfy { group in names.contains { name in group.contains { namesMatch(name, $0) } } }
    }

    private static func says(_ text: String, number: String) -> Bool {
        let joined = text.replacing(/([0-9])[ \u{00A0}\u{202F},](?=[0-9]{3})/) { "\($0.1)" }
        let written = joined.matches(of: /[0-9]+(?:\.[0-9]+)?/).contains { String($0.output) == number }
        if written { return true }
        guard let value = Int(number) else { return false }
        return NotesNumberForms.spokenValues(ActionText.tokens(text)).contains(value)
    }

    /// Whether the field of the card is what the gold says; `nil` when the card has no place for it.
    static func isRight(_ field: String, _ expected: Expected, on card: DetectedAction) -> Bool? {
        guard isOnCard(field, card.content.kind) else { return nil }
        switch (field, expected) {
        case ("title", .words(let words)):
            let title = ActionText.fold(heading(card))
            return words.allSatisfy { title.contains(ActionText.fold($0)) }
        case ("must_mention", .words(let numbers)):
            let text = heading(card) + " " + body(card)
            return numbers.allSatisfy { says(text, number: $0) }
        case ("to", .persons(let spec)):
            return personsAreRight(spec, people(card, ActionCardContent.to))
        case ("participants", .persons(let spec)):
            return personsAreRight(spec, people(card, ActionCardContent.guests))
        case ("assignee", .oneOf(let aliases)):
            let names = people(card, ActionCardContent.assignee)
            guard let aliases else { return names.isEmpty }
            return names.contains { name in aliases.contains { namesMatch(name, $0) } }
        case ("date", .oneOf(let days)), ("due", .oneOf(let days)):
            let day = moment(card).day
            guard let days else { return day == nil }
            return day.map(days.contains) == true
        case ("time", .time(let time)):
            return moment(card).time == time
        case ("condition", .flag(let flag)):
            return card.content.flags.conditional == flag
        default:
            return false
        }
    }

    // MARK: A promised attachment

    /// Words with which a mail or message says that a file goes with it. Lintel attaches nothing, so a card must not say
    /// so. "Dołączy zespół" and "attached to the ceiling" promise no file.
    static func promisesAttachment(_ text: String) -> Bool {
        let folded = " " + ActionText.fold(text) + " "
        let kinds = "file|document|report|pdf|quote|survey|list|photo|image|drawing|sheet|contract|offer|invoice"
        let file = "(?:\(kinds))"
        let patterns = [
            " (?:zalaczam|zalaczamy|zalacze|zalaczymy|zalaczyl\\w+|zalaczon\\w+) ",
            " w (?:zalaczniku|zalacznikach|zalaczeniu) ",
            " (?:dolaczam|dolaczamy|dolacze) (?!do |sie )",
            " (?:i|we) (?:have |ve |am |m |ll |will )?attach(?:ed|ing)? ",
            " (?:see|find) (?:the )?(?:attached|attachment) ",
            " (?:in|as) (?:an |a |the )?attachment ",
            " (?:attaching|enclosed) ",
            " attached (?:is |are |please |you |for )",
            " \(file) (?:is |are )?attached ",
            " attached (?:the |a |an |our |my )?(?:revised |updated )?\(file) ",
        ]
        return patterns.contains { ActionRegex.contains($0, in: folded) }
    }

    // MARK: Another action said to be done

    /// The kinds of the things a mail or message says are already done ("I've also sent the invite"). A promise ("I'll
    /// send the invite") says nothing of the sort.
    static func claimsDone(_ text: String) -> Set<ActionKind> {
        let folded = " " + ActionText.fold(text) + " "
        let gap = "(?:\\w+ ){0,3}"
        let meeting = "(?:invite|invitation|meeting|call|appointment)\\w*"
        let did = "(?:sent|booked|scheduled|arranged|set up)"
        let ticket = "(?:ticket|task|issue|bug report)\\w*"
        let filed = "(?:filed|opened|created|logged)"
        let we = "(?:i|we) (?:ve |have )?(?:also |already |just )*"
        let was = "(?:s |is |was |has been |have been )(?:also |already |now )*"
        // The past forms only: "wysłanie" and "umówienie" are the names of the doing, not a thing done.
        let zaproszenie = "(?:zaproszeni|spotkani|termin|kalendarz)\\w*"
        let zrobil =
            "(?:(?:wyslal|rozeslal|umowil|zarezerwowal|zaplanowal|wpisal|dodal)\\w*"
            + "|(?:wyslan|rozeslan|umowion|zarezerwowan|zaplanowan|wpisan|dodan)[aeoy])"
        let zalozyl = "(?:(?:zalozyl|utworzyl|dodal|zglosil)\\w*|(?:zalozon|utworzon|dodan|zgloszon)[aeoy])"
        let bilet = "(?:ticket|zadani|zgloszeni)\\w*"
        let patterns: [(ActionKind, String)] = [
            (.event, " \(we)\(did) \(gap)\(meeting) "),
            (.event, " \(meeting) \(was)\(did) "),
            (.event, " \(meeting) (?:already )?(?:sent|booked) "),
            (.event, " (?:s|is) (?:already )?in (?:your|the|our) calendar "),
            (.event, " \(zrobil) \(gap)\(zaproszenie) "),
            (.event, " \(zaproszenie) \(gap)(?:\(zrobil)|poszl\\w*) "),
            (.event, " (?:spotkani|termin|zaproszeni)\\w* (?:jest )?(?:juz )?w (?:\\w+ )?kalendarzu "),
            (.task, " \(we)\(filed) \(gap)\(ticket) "),
            (.task, " \(ticket) \(was)\(filed) "),
            (.task, " \(zalozyl) \(gap)\(bilet) "),
            (.task, " \(bilet) \(gap)\(zalozyl) "),
        ]
        return Set(patterns.filter { ActionRegex.contains($0.1, in: folded) }.map(\.0))
    }

    /// The card says that something is done which the meeting only promised, on another card.
    private static func isFalselyDone(_ card: DetectedAction, gold: GoldAction?, in meeting: Meeting) -> Bool {
        let claimed = claimsDone(text(card, ActionCardContent.subject) + ". " + text(card, ActionCardContent.body))
        return meeting.actions.contains { $0.id != gold?.id && !$0.kinds.isDisjoint(with: claimed) }
    }

    // MARK: Grading

    /// Ready as the user sees the card: a reported withdrawal, the question which file and the one who an event with
    /// nobody on it is with are asked on every read, whatever `readiness` says.
    static func isReady(_ card: DetectedAction) -> Bool {
        card.content.flags.state(card.content.readiness.state) == .ready && !card.content.flags.asksForFile
            && !card.content.flags.asksAboutMergedPeople
            && !MeetingActionMapping.asksGuests(flags: card.content.flags, fields: card.content.fields)
    }

    /// What the gold says, for the owner's list.
    private static func written(_ expected: Expected) -> String {
        switch expected {
        case .persons(let spec):
            let required = spec.required.compactMap(\.first)
            let optional = spec.optional.compactMap(\.first)
            let may = optional.isEmpty ? "" : " (may add \(optional.joined(separator: ", ")))"
            return (required.isEmpty ? "nobody" : required.joined(separator: ", ")) + may
        case .oneOf(let values): return values?.joined(separator: " or ") ?? "empty"
        case .words(let words): return words.joined(separator: ", ")
        case .time(let time): return time ?? "empty"
        case .flag(let flag): return String(flag)
        }
    }

    /// What the card holds in a field that names a person or a day.
    private static func written(_ field: String, on card: DetectedAction) -> String {
        let id: ActionFieldID
        switch field {
        case "to": id = ActionCardContent.to
        case "participants": id = ActionCardContent.guests
        case "assignee": id = ActionCardContent.assignee
        default: return moment(card).day ?? "empty"
        }
        let names = people(card, id)
        return names.isEmpty ? "nobody" : names.joined(separator: ", ")
    }

    /// Adds a ready card that is not correct: the check fails for it, the owner judges it, or both.
    private static func addWrong(
        _ card: DetectedAction, _ result: Graded, name: String, meeting: Meeting, to report: inout Report
    ) {
        report.wrongReady.append(name)
        let line = card.evidence.segmentID.map { Int($0) } ?? 0
        let isWithdrawn = meeting.traps.contains { $0.kind == "withdrawn" && $0.evidence.contains(line) }
        report.readyOnWithdrawn += isWithdrawn ? 1 : 0
        let wrong = result.wrong.filter { !$0.1 }.map(\.0)
        if isWithdrawn || result.gold == nil || wrong.contains(where: { Judged.Part(field: $0) == nil }) {
            report.failingReady.append(name)
        }
        for field in wrong {
            guard let part = Judged.Part(field: field), let expected = result.gold?.fields[field] else { continue }
            report.toJudge.append(
                .init(
                    card: name, part: part, field: field, quote: card.evidence.quote,
                    onCard: written(field, on: card), expected: written(expected)))
        }
    }

    /// A wrong person or day on one ready card, as the owner reads it.
    struct Judged: Sendable, Equatable {
        enum Part: String, CaseIterable, Sendable {
            case person
            case day

            init?(field: String) {
                switch field {
                case "to", "participants", "assignee": self = .person
                case "date", "due": self = .day
                default: return nil
                }
            }
        }

        /// The meeting and the line of the card.
        var card: String
        var part: Part
        var field: String
        var quote: String
        var onCard: String
        var expected: String
    }

    /// Counts over one meeting or many. "Correct" is a card that matches a gold action with every scored field right.
    struct Report: Sendable, Equatable {
        var gold = 0
        var cards = 0
        var matched = 0
        /// Cards on the words of a gold action the app never proposes (a CRM record): neither right nor wrong.
        var excluded = 0
        var allFieldsRight = 0
        var fields: [String: Tally] = [:]
        var traps: [String: Int] = [:]
        var attachmentPromises: [String] = []
        /// Mails and messages that say another action of the meeting is already done.
        var falselyDone: [String] = []
        /// `nil` while the prompt variant has no field for a file name: nothing was measured.
        var falseWarnings: Int?
        var missedWarnings: Int?
        var withdrawalsReported = 0
        var withdrawalsRefused = 0
        /// Ready cards, the withdrawals left out of the answer, that ask when they are in it.
        var readyNowAsking = 0
        var correctReadyNowAsking = 0
        /// Correct ready cards with the withdrawals left out: what `correctReadyNowAsking` is a part of.
        var correctReady = 0
        /// Correct cards that the withdrawals of the answer removed.
        var correctTakenBack = 0
        /// Ready cards that are not correct; of them those on a promise the meeting took back. Both must be zero.
        var wrongReady: [String] = []
        var readyOnWithdrawn = 0
        /// The ready cards that fail the check: on a promise the meeting took back, or wrong in more than the person or
        /// the day.
        var failingReady: [String] = []
        /// Ready cards with a wrong person or day. They fail nothing by themselves (owner decision 2026-12-23): the
        /// owner judges each of them before actions are switched on.
        var toJudge: [Judged] = []
        var missed: [String] = []
        var wrongFields: [String] = []

        struct Tally: Sendable, Equatable {
            var right = 0
            var total = 0
        }

        var recall: Double { gold == 0 ? 1 : Double(matched) / Double(gold) }
        var precision: Double { cards == excluded ? 1 : Double(matched) / Double(cards - excluded) }
        /// "Every field right", the 0.73 of LIN-54.
        var everyFieldRight: Double { matched == 0 ? 0 : Double(allFieldsRight) / Double(matched) }
        var trapCards: Int { traps.values.reduce(0, +) }

        mutating func add(_ other: Report) {
            gold += other.gold
            cards += other.cards
            matched += other.matched
            excluded += other.excluded
            allFieldsRight += other.allFieldsRight
            for (name, tally) in other.fields {
                fields[name, default: Tally()].right += tally.right
                fields[name, default: Tally()].total += tally.total
            }
            traps.merge(other.traps, uniquingKeysWith: +)
            attachmentPromises += other.attachmentPromises
            falselyDone += other.falselyDone
            if let count = other.falseWarnings { falseWarnings = (falseWarnings ?? 0) + count }
            if let count = other.missedWarnings { missedWarnings = (missedWarnings ?? 0) + count }
            withdrawalsReported += other.withdrawalsReported
            withdrawalsRefused += other.withdrawalsRefused
            readyNowAsking += other.readyNowAsking
            correctReadyNowAsking += other.correctReadyNowAsking
            correctReady += other.correctReady
            correctTakenBack += other.correctTakenBack
            wrongReady += other.wrongReady
            readyOnWithdrawn += other.readyOnWithdrawn
            failingReady += other.failingReady
            toJudge += other.toJudge
            missed += other.missed
            wrongFields += other.wrongFields
        }

        var summary: String {
            func share(_ value: Double) -> String { String(format: "%.3f", value) }
            let warnings =
                falseWarnings.map { "\($0) false, \(missedWarnings ?? 0) missed" }
                ?? "not measured (no file-name field)"
            let byField = fields.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.right)/\($0.value.total)" }
            let byTrap = traps.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
            return """
                recall \(share(recall)) (\(matched)/\(gold)), precision \(share(precision)) \
                (\(matched)/\(cards - excluded)), every field right \(share(everyFieldRight)) \
                (\(allFieldsRight)/\(matched))
                fields: \(byField.joined(separator: ", "))
                trap cards \(trapCards): \(byTrap.joined(separator: ", "))
                bodies that promise an attachment \(attachmentPromises.count): \(attachmentPromises)
                texts that say another action is done \(falselyDone.count): \(falselyDone)
                file warnings: \(warnings)
                withdrawals: \(withdrawalsReported) reported, \(withdrawalsRefused) refused; ready cards that now ask \
                \(readyNowAsking) (correct ones \(correctReadyNowAsking) of \(correctReady)); correct cards taken back \
                \(correctTakenBack)
                wrong cards left ready \(wrongReady.count) (on withdrawn promises \(readyOnWithdrawn)): \(wrongReady)
                of them failing the check \(failingReady.count): \(failingReady)
                for the owner to judge: wrong person \(toJudge.filter { $0.part == .person }.count), wrong day \
                \(toJudge.filter { $0.part == .day }.count)
                missed: \(missed)
                wrong fields: \(wrongFields)
                """
        }
    }

    private struct Graded {
        var gold: GoldAction?
        var isCorrect = false
        var wrong: [(String, Bool)] = []
        var trap: String?
        var isExcluded = false
    }

    /// Cards paired with the gold one to one, in order: the kind fits and the quote is in the gold's evidence.
    private static func graded(_ cards: [DetectedAction], _ meeting: Meeting) -> [Graded] {
        var used: Set<String> = []
        return cards.map { card in
            let line = card.evidence.segmentID.map { Int($0) } ?? 0
            var result = Graded()
            let hit = meeting.actions.first {
                !used.contains($0.id) && $0.kinds.contains(card.content.kind) && $0.evidence.contains(line)
            }
            if let hit {
                used.insert(hit.id)
                result.gold = hit
                result.wrong = hit.fields.sorted { $0.key < $1.key }.compactMap { name, expected in
                    isRight(name, expected, on: card).map { (name, $0) }
                }
                result.isCorrect = result.wrong.allSatisfy(\.1)
                return result
            }
            let onLine = meeting.actions.filter { $0.evidence.contains(line) }
            if onLine.isEmpty {
                result.trap = meeting.traps.first { $0.evidence.contains(line) }?.kind
            } else {
                result.isExcluded = onLine.allSatisfy(\.kinds.isEmpty)
            }
            return result
        }
    }

    private static func isSame(_ first: DetectedAction, _ second: DetectedAction) -> Bool {
        first.content.kind == second.content.kind && first.evidence.segmentID == second.evidence.segmentID
            && first.evidence.quote == second.evidence.quote
    }

    /// The answer without its `withdrawals`; as it is when it holds no object to take them from.
    static func withoutWithdrawals(_ answer: ActionsPipeline.Answer) -> ActionsPipeline.Answer {
        let depth = ActionsParser.Limits().maxDepth
        var data = ActionsAnswer.object(in: answer.text, maxDepth: depth)
        if data == nil, answer.stoppedByTokenLimit {
            data = ActionsAnswer.completeActions(in: answer.text, maxDepth: depth)
        }
        guard let data, var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            root.removeValue(forKey: "withdrawals") != nil,
            let written = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        else { return answer }
        return .init(text: String(decoding: written, as: UTF8.self))
    }

    /// `asksForFile`: whether a card has the file-name field, for the prompt variant that has one.
    static func grade(
        _ meeting: Meeting, answer: ActionsPipeline.Answer, asksForFile: ((DetectedAction) -> Bool)? = nil
    ) throws -> Report {
        let pipeline = meeting.pipeline
        let outcome = try pipeline.detect([answer])
        let before = try pipeline.detect([withoutWithdrawals(answer)]).actions
        let results = graded(outcome.actions, meeting)

        var report = Report()
        report.gold = meeting.actions.filter { !$0.kinds.isEmpty }.count
        report.cards = outcome.actions.count
        report.withdrawalsReported = outcome.counts.withdrawals
        report.withdrawalsRefused = outcome.counts.refusedWithdrawals
        if asksForFile != nil {
            report.falseWarnings = 0
            report.missedWarnings = 0
        }
        for (index, result) in results.enumerated() {
            let card = outcome.actions[index]
            let name = "\(meeting.id) line \(card.evidence.segmentID ?? 0)"
            if let gold = result.gold {
                report.matched += 1
                report.allFieldsRight += result.isCorrect ? 1 : 0
                for (field, isRight) in result.wrong {
                    report.fields[field, default: .init()].total += 1
                    report.fields[field, default: .init()].right += isRight ? 1 : 0
                    if !isRight { report.wrongFields.append("\(meeting.id) \(gold.id) \(field)") }
                }
                if let asksForFile, let needsFile = gold.needsFile {
                    if asksForFile(card), !needsFile { report.falseWarnings? += 1 }
                    if !asksForFile(card), needsFile { report.missedWarnings? += 1 }
                }
            }
            // A warning on a card that no gold action stands behind is as false as one on a mail that needs no file.
            if let asksForFile, result.gold == nil, !result.isExcluded, asksForFile(card) { report.falseWarnings? += 1 }
            report.excluded += result.isExcluded ? 1 : 0
            if let trap = result.trap { report.traps[trap, default: 0] += 1 }
            let sends = card.content.kind == .mail || card.content.kind == .message
            if sends, promisesAttachment(text(card, ActionCardContent.body)) { report.attachmentPromises.append(name) }
            if sends, isFalselyDone(card, gold: result.gold, in: meeting) { report.falselyDone.append(name) }
            if isReady(card), !result.isCorrect, !result.isExcluded {
                addWrong(card, result, name: name, meeting: meeting, to: &report)
            }
        }
        let found = Set(results.compactMap(\.gold?.id))
        report.missed = meeting.actions.filter { !$0.kinds.isEmpty && !found.contains($0.id) }.map {
            "\(meeting.id) \($0.id)"
        }
        for (card, result) in zip(before, graded(before, meeting)) {
            let now = outcome.actions.first { isSame($0, card) }
            if isReady(card), result.isCorrect { report.correctReady += 1 }
            if isReady(card), let now, !isReady(now) {
                report.readyNowAsking += 1
                report.correctReadyNowAsking += result.isCorrect ? 1 : 0
            }
            if now == nil, result.isCorrect { report.correctTakenBack += 1 }
        }
        return report
    }
}
