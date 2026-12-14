import Foundation
import LintelKit
import Testing

@testable import MeetingsPlugin

@Suite struct ActionsParserTests {
    private func parse(_ raw: String, limits: ActionsParser.Limits = .init()) throws -> ActionsParser.Parsed {
        try ActionsParser.parse(raw, targets: ActionsFixtures.targets, limits: limits)
    }

    @Test func theAnswerOfEveryOfferedKindParses() throws {
        let parsed = try parse(ActionsFixtures.validAnswer)
        #expect(parsed.rejected == 0)
        #expect(parsed.proposals.count == 4)
        let mail = parsed.proposals[0]
        #expect(mail.kind == .mail)
        #expect(mail.target == ConnectorID(rawValue: "google"))
        #expect(mail.quote == "Tak, wyślę ofertę do piątku")
        #expect(mail.speaker == "Ja")
        #expect(mail.title == "Oferta dla klienta")
        #expect(mail.text == "Wysyłam ofertę do piątku.")
        #expect(mail.to == ["Marek"])
        #expect(mail.due == "2026-11-27")
        #expect(mail.datePhrase == "do piątku")
        #expect(mail.timePhrase == nil)
        #expect(mail.peoplePhrase == "Marek")
        #expect(mail.condition == nil)
        #expect(mail.task == 1)
        let event = parsed.proposals[1]
        #expect(event.kind == .event)
        #expect(event.participants == ["Marek", "Ewa"])
        #expect(event.date == "2026-11-27")
        #expect(event.time == "10:00")
        #expect(event.durationMinutes == 60)
        #expect(event.condition == "jeśli budżet przejdzie")
        let task = parsed.proposals[2]
        #expect(task.kind == .task)
        #expect(task.assignee == "Ewa")
        #expect(task.due == nil)
        let message = parsed.proposals[3]
        #expect(message.kind == .message)
        #expect(message.to == ["#sales"])
        #expect(message.title == "")
    }

    @Test func anUnknownTypeIsRejectedAndTheOthersAreKept() throws {
        let answer = """
            {"actions": [
              \(action(type: "record", target: "hubspot", quote: "q")),
              \(action(type: "email", target: "google", quote: "q")),
              \(action(type: "tool", target: "google", quote: "q")),
              \(action(type: "mail", target: "google", quote: "Zamknę to dziś"))
            ]}
            """
        let parsed = try parse(answer)
        #expect(parsed.rejected == 3)
        #expect(parsed.proposals.count == 1)
        #expect(parsed.proposals[0].quote == "Zamknę to dziś")
    }

    @Test func aTargetThePromptDidNotOfferIsRejected() throws {
        for (type, target) in [("mail", "jira"), ("event", "slack"), ("task", "google"), ("record", "hubspot")] {
            let parsed = try parse(
                "{\"actions\": [\(action(type: type, target: target, quote: "q"))]}")
            #expect(parsed.proposals.isEmpty)
            #expect(parsed.rejected == 1)
        }
        // A record target is never offered, even when the connector list holds one (R2).
        let allowed = ActionsPrompt.allowedTargets(ActionsFixtures.targets)
        #expect(allowed[ConnectorID(rawValue: "hubspot")] == [.task])
    }

    @Test func anActionWithoutItsQuoteOrSpeakerIsRejected() throws {
        for missing in ["quote", "speaker"] {
            let fields = [
                "type": "\"mail\"", "target": "\"google\"", "quote": "\"q\"", "speaker": "\"Ja\"",
            ].filter { $0.key != missing }
            let object = fields.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ", ")
            let parsed = try parse("{\"actions\": [{\(object)}]}")
            #expect(parsed.proposals.isEmpty, "an action without \(missing)")
            #expect(parsed.rejected == 1, "an action without \(missing)")
        }
    }

    @Test func aWrongTypedValueLeavesItsFieldEmpty() throws {
        let answer = """
            {"actions": [
              {"type": "mail", "target": "google", "quote": "q", "speaker": "Ja",
               "title": {"x": 1}, "text": 7, "to": {"name": "Marek"}, "due": ["2026-11-27"], "task": true}
            ]}
            """
        let parsed = try parse(answer)
        #expect(parsed.proposals.count == 1)
        let proposal = parsed.proposals[0]
        #expect(proposal.title == "")
        #expect(proposal.text == nil)
        #expect(proposal.to.isEmpty)
        #expect(proposal.due == nil)
        #expect(proposal.task == nil)
        #expect(proposal.unreadable == [.to, .date])
    }

    /// One name is a list of one; any other shape was given and says that an older value no longer holds.
    @Test func peopleAndALengthInAnotherShapeAreMarked() throws {
        func read(_ type: String, _ target: String, _ field: String) throws -> ActionsParser.Proposal {
            let parsed = try parse(
                """
                {"actions": [{"type": "\(type)", "target": "\(target)", "quote": "q", "speaker": "Ja", \(field)}]}
                """)
            return try #require(parsed.proposals.first)
        }
        for (type, target, key, marked) in [
            ("mail", "google", "to", ActionGuard.Field.to), ("message", "slack", "to", .to),
            ("event", "google", "participants", .participants),
        ] {
            func names(_ value: String) throws -> ([String], Set<ActionGuard.Field>) {
                let proposal = try read(type, target, "\"\(key)\": \(value)")
                return (type == "event" ? proposal.participants : proposal.to, proposal.unreadable)
            }
            for value in ["\" Ola \"", "[\"Ola\"]", "[\"Ola\", null, \"\"]"] {
                #expect(try names(value) == (["Ola"], []), "\(type) \(value)")
            }
            for value in ["null", "[]", "\"\"", "false", "[null]"] {
                #expect(try names(value) == ([], []), "\(type) \(value)")
            }
            for value in ["{\"name\": \"Ola\"}", "5", "[{\"name\": \"Ola\"}]", "[[\"Ola\"]]"] {
                #expect(try names(value) == ([], [marked]), "\(type) \(value)")
            }
            #expect(try names("[\"Ola\", 5]") == (["Ola"], [marked]), "\(type)")
        }
        for (value, isMarked) in [("[\"Ola\"]", true), ("{}", true), ("5", true), ("null", false), ("\"\"", false)] {
            let proposal = try read("task", "jira", "\"assignee\": \(value)")
            #expect(proposal.assignee == nil && proposal.unreadable == (isMarked ? [.assignee] : []), "\(value)")
        }
        for value in ["\"30\"", "0.5", "-30", "99999", "[30]", "{}"] {
            #expect(try read("event", "google", "\"duration_min\": \(value)").unreadable == [.duration], "\(value)")
        }
        for value in ["null", "30", "\"\"", "false"] {
            #expect(try read("event", "google", "\"duration_min\": \(value)").unreadable == [], "\(value)")
        }
    }

    @Test func everyStringIsCutToItsCapAndEveryListToItsCount() throws {
        let long = String(repeating: "a", count: 4_000)
        let names = (1...30).map { "\"Osoba \($0)\"" }.joined(separator: ", ")
        let answer = """
            {"actions": [
              {"type": "event", "target": "google", "quote": "\(long)", "speaker": "\(long)",
               "title": "\(long)", "text": "\(long)", "participants": [\(names)],
               "date": "\(long)", "time": "\(long)", "duration_min": 99999,
               "date_phrase": "\(long)", "time_phrase": "\(long)", "people_phrase": "\(long)",
               "condition": "\(long)", "task": 21}
            ]}
            """
        let limits = ActionsParser.Limits()
        let parsed = try parse(answer, limits: limits)
        let proposal = try #require(parsed.proposals.first)
        #expect(proposal.quote.count <= limits.maxQuoteLength)
        #expect(proposal.speaker.count <= limits.maxNameLength)
        #expect(proposal.title.count <= limits.maxTitleLength)
        #expect(proposal.text?.count ?? 0 <= limits.maxTextLength)
        #expect(proposal.participants.count == limits.maxNames)
        #expect(proposal.date?.count ?? 0 <= limits.maxPhraseLength)
        #expect(proposal.time?.count ?? 0 <= limits.maxPhraseLength)
        #expect(proposal.datePhrase?.count ?? 0 <= limits.maxPhraseLength)
        #expect(proposal.timePhrase?.count ?? 0 <= limits.maxPhraseLength)
        #expect(proposal.peoplePhrase?.count ?? 0 <= limits.maxPhraseLength)
        #expect(proposal.condition?.count ?? 0 <= limits.maxConditionLength)
        #expect(proposal.durationMinutes == nil)
        #expect(proposal.task == nil)
        #expect(proposal.participants.first == "Osoba 1")
    }

    /// At the cap a value stays whole, one over it loses exactly what is over, one under it loses nothing.
    @Test(arguments: [-1, 0, 1])
    func quoteTitleAndTextAreCutExactlyAtTheirCaps(overCap: Int) throws {
        func value(_ cap: Int) -> String { String(repeating: "a", count: cap + overCap) }
        let answer = """
            {"actions": [{"type": "mail", "target": "google", "speaker": "Ja",
             "quote": "\(value(500))", "title": "\(value(200))", "text": "\(value(2_000))"}]}
            """
        let proposal = try #require(try parse(answer).proposals.first)
        #expect(proposal.quote.count == min(500, 500 + overCap))
        #expect(proposal.title.count == min(200, 200 + overCap))
        #expect(proposal.text?.count == min(2_000, 2_000 + overCap))
    }

    @Test func theTextKeepsItsLinesAndTheTitleAndQuoteStayOneLine() throws {
        let written =
            #"\n \nCześć   Ewa,\r\n\r\n\n\n  wysyłam\tofertę. \u2028Cennik w załączniku.\u202E\n \n\n"#
            + #"Pozdrawiam\n\n"#
        let answer = """
            {"actions": [{"type": "mail", "target": "google", "speaker": "Ja", "quote": "\(written)",
             "title": "\(written)", "text": "\(written)"}]}
            """
        let proposal = try #require(try parse(answer).proposals.first)
        #expect(proposal.text == "Cześć Ewa,\n\nwysyłam ofertę.\nCennik w załączniku.\n\nPozdrawiam")
        let oneLine = "Cześć Ewa, wysyłam ofertę. Cennik w załączniku. Pozdrawiam"
        #expect(proposal.title == oneLine)
        #expect(proposal.quote == oneLine)
    }

    /// The cap counts line breaks, and a cut at one leaves none hanging.
    @Test func aTextCutAtALineBreakEndsWithItsLastWord() throws {
        let body = "a\\n\\n" + String(repeating: "b", count: 2_100)
        let answer = """
            {"actions": [{"type": "mail", "target": "google", "speaker": "Ja", "quote": "q", "text": "\(body)"}]}
            """
        #expect(try parse(answer).proposals.first?.text == "a")
    }

    // MARK: An answer cut by the token limit

    private func parseCut(_ raw: String) throws -> ActionsParser.Parsed {
        try ActionsParser.parse(raw, targets: ActionsFixtures.targets, stoppedByTokenLimit: true)
    }

    private func expectMalformedCut(_ answer: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: ActionsParser.Failure.malformed, "\(answer)", sourceLocation: sourceLocation) {
            try parseCut(answer)
        }
    }

    @Test(arguments: [
        "", " ", ",", ",\n  ", ",{", ",{\"type\":\"mail\",\"tar",
        ",{\"type\":\"mail\",\"target\":\"google\",\"quote\":\"third\",\"speaker\":\"Ja\",\"to\":[\"Ewa\"]",
        ",{\"quote\":\"a } ] \\\" b", "]", "]\n", "], \"note\": \"unfin",
    ])
    func aCutAnswerKeepsItsCompleteActionsInOrder(tail: String) throws {
        let first = action(type: "mail", target: "google", quote: "first")
        let second = action(type: "mail", target: "google", quote: "second")
        for start in [
            "{\"actions\":[", "```json\n{\n  \"actions\" : [\n", "<think>{\"actions\":[</think>\n\n{\"actions\": [",
            "I could say {\"actions\":[</think>\n```\n{\"actions\": [",
        ] {
            let parsed = try parseCut(start + first + ", " + second + tail)
            #expect(parsed.proposals.map(\.quote) == ["first", "second"], "\(start)")
            #expect(parsed.answerWasCut, "\(start)")
            #expect(parsed.rejected == 0)
        }
    }

    @Test func anUnfinishedAnswerWithoutTheTokenLimitIsStillMalformed() {
        let body = "{\"actions\":[" + action(type: "mail", target: "google", quote: "q")
        for tail in ["", ",{\"type\":\"mail\",\"tar", "]"] {
            expectMalformed(body + tail)
        }
    }

    /// A limit that was reached after the object closed lost no action.
    @Test func aWholeObjectIsNotMarkedAsCut() throws {
        let body = "{\"actions\":[\(action(type: "mail", target: "google", quote: "q"))]}"
        for answer in [body, body + "\nThat is al"] {
            let parsed = try parseCut(answer)
            #expect(parsed.proposals.count == 1)
            #expect(!parsed.answerWasCut)
        }
        #expect(!(try parse(body).answerWasCut))
    }

    @Test func aCutAnswerWithNoCompleteActionIsMalformed() {
        for answer in [
            "", "{", "{\"actions\"", "{\"actions\":[", "{\"actions\":[]", "<think>{\"actions\":[",
            "{\"actions\":[{\"type\":\"mail\"", "{\"actions\":[{\"type\":\"mail\",\"to\":[\"a\"]",
            "{\"actions\":[ {\"quote\":\"}",
        ] {
            expectMalformedCut(answer)
        }
    }

    /// Text that only looks like the answer: in a string, in reasoning, after other words or in another shape.
    @Test func aCutAnswerNeverTakesAnActionFromAStringOrAReasoningBlock() {
        let draft = action(type: "mail", target: "google", quote: "draft")
        let answer = "{\"actions\":[\(draft),"
        let escaped = answer.replacingOccurrences(of: "\"", with: "\\\"")
        for text in [
            // Reasoning that never ends, with and without its opening tag.
            "<think>" + answer, "<think>\n\(answer)", "<THINK>\(draft)</THINK><think>\(answer)",
            "A draft: " + answer,
            "Here it is:\n```json\n" + answer,
            // The draft is the start of the answer, and its reasoning ends or opens later.
            answer + "</think>\n", answer + "{\"quote\":\"x </think> y", answer + "<think>",
            answer + "{\"quote\":\"x <think> y", "{\"actions\":[\(draft)]\n<think>",
            // Inside a string.
            "\"" + escaped, "{\"note\":\"\(escaped)", "{\"actions\":\"\(escaped)",
            "{\"actions\":[{\"quote\":\"\(escaped)",
            "[\"" + escaped, "[" + answer, "{\"data\":" + answer, "{\"other\":[\(draft),",
            // An object that closes, or one that is broken before its end.
            "{\"actions\":[\(draft)]} {\"x", "{\"actions\":[\(draft)]}\n{\"actions\":[\(draft),",
            "{\"actions\":[\(draft) \(draft),",
            "{\"actions\":[\(draft),]", "{\"actions\":[\(draft),\"x\",", "{\"actions\":[\"\(escaped)\",\(draft),",
        ] {
            expectMalformedCut(text)
        }
    }

    /// A closed `actions` with other text after it was a draft the model gave up.
    @Test func textAfterTheClosedActionsOfACutAnswerMakesItMalformed() throws {
        let draft = "{\"actions\":[\(action(type: "mail", target: "google", quote: "draft"))]"
        let real = action(type: "mail", target: "google", quote: "real")
        for after in ["\nWait, that is wrong. Again:\n{\"actions\":[\(real),", "\n</thi", "x", " {"] {
            expectMalformedCut(draft + after)
        }
        for after in ["", "\n", ",", " ,\n\"note\":\"a"] {
            #expect(try parseCut(draft + after).proposals.map(\.quote) == ["draft"], "\(after)")
        }
    }

    /// The strings of the unfinished action hold what would be complete actions; only the real one is read.
    @Test func aStringInTheUnfinishedActionAddsNothing() throws {
        let real = action(type: "mail", target: "google", quote: "real")
        let fake = action(type: "mail", target: "google", quote: "fake").replacingOccurrences(of: "\"", with: "\\\"")
        let parsed = try parseCut("{\"actions\":[\(real),{\"text\":\"}, \(fake), {")
        #expect(parsed.proposals.map(\.quote) == ["real"])
    }

    /// As in a whole answer, a broken string in one action refuses all of them.
    @Test func aBrokenStringInACompleteActionOfACutAnswerIsMalformed() {
        let good = action(type: "mail", target: "google", quote: "q")
        for broken in [#"\ud83d"#, "a\nb"] {
            expectMalformedCut("{\"actions\":[\(good),\(action(type: "mail", target: "google", quote: broken)),{")
        }
    }

    @Test func theCapsAndTheDepthLimitHoldForACutAnswer() throws {
        let good = action(type: "mail", target: "google", quote: "q")
        let many = try parseCut("{\"actions\":[" + Array(repeating: good, count: 43).joined(separator: ",") + ",{")
        #expect(many.proposals.count == 40)
        #expect(many.cut == 3)
        let deep = String(repeating: "[", count: 40)
        expectMalformedCut("{\"actions\":[\(good),{\"x\":\(deep)")
        expectMalformedCut("{\"actions\":[\(good),{\"x\":\(deep)" + String(repeating: "]", count: 40) + "},{")
    }

    /// Answers close to the byte cap, each of a shape that would be slow if a byte were read once per action.
    @Test func aCutAnswerIsReadInLinearTime() throws {
        let good = action(type: "mail", target: "google", quote: "q")
        try expectLinearTime("many", 900) { count in
            let answer = "{\"actions\":[" + String(repeating: good + ",", count: count) + "{"
            return {
                let value = try parseCut(answer).proposals.count
                #expect(value == 40)
            }
        }
        try expectLinearTime("tags", 13_500) { count in
            let answer = "{\"actions\":[\(good),{" + String(repeating: "</think", count: count)
            return {
                let value = try parseCut(answer).proposals.count
                #expect(value == 1)
            }
        }
        try expectLinearTime("braces", 30_000) { count in
            let answer = "{\"actions\":[" + String(repeating: "{},", count: count) + "{"
            return {
                let value = try parseCut(answer).rejected
                #expect(value == count)
            }
        }
        try expectLinearTime("tail", 95_000) { count in
            let answer = "{\"actions\":[\(good),{\"x\":\"" + String(repeating: "{", count: count)
            return {
                let value = try parseCut(answer).proposals.count
                #expect(value == 1)
            }
        }
    }

    /// The owner's numbers (spec, step 1.4).
    @Test func theCapsAreTheOwnersNumbers() {
        let limits = ActionsParser.Limits()
        #expect(limits.maxQuoteLength == 500)
        #expect(limits.maxTitleLength == 200)
        #expect(limits.maxTextLength == 2_000)
        #expect(limits.maxActions == 40)
        #expect(limits.maxTaskNumber == 20)
        #expect(ActionsPrompt.maxTasks == 20)
    }

    @Test func theActionsPastTheFortiethAreCountedAndNotRead() throws {
        let good = action(type: "mail", target: "google", quote: "q")
        let bad = action(type: "record", target: "hubspot", quote: "q")
        let answer = "{\"actions\": [\(([bad] + Array(repeating: good, count: 43)).joined(separator: ","))]}"
        let parsed = try parse(answer)
        #expect(parsed.proposals.count == 40)
        #expect(parsed.rejected == 1)
        #expect(parsed.cut == 3)
        let full = "{\"actions\": [\(Array(repeating: good, count: 40).joined(separator: ","))]}"
        #expect(try parse(full).cut == 0)
    }

    @Test(arguments: [
        ("2026-11-27 Friday", "2026-11-27"), ("2026-11-27 friday", "2026-11-27"),
        ("2026-11-27 Fri", "2026-11-27"), ("2026-11-27 Fri.", "2026-11-27"),
        ("2026-11-27, Friday", "2026-11-27"), ("2026-11-27 (Friday)", "2026-11-27"),
        ("2026-11-27(Fri)", "2026-11-27"), ("2026-11-27 (piątek)", "2026-11-27"),
        ("2026-11-27 Piątek", "2026-11-27"), ("2026-11-27 (pt.)", "2026-11-27"),
        ("2026-11-23 poniedziałek", "2026-11-23"), ("2026-11-23 pon.", "2026-11-23"),
        ("2026-11-24 wt", "2026-11-24"), ("2026-11-24 Tues", "2026-11-24"),
        ("2026-11-25 (środa)", "2026-11-25"), ("2026-11-25 śr.", "2026-11-25"),
        ("2026-11-26 czw.", "2026-11-26"), ("2026-11-26 Thu", "2026-11-26"),
        ("2026-11-28 sobota", "2026-11-28"), ("2026-11-29 niedz.", "2026-11-29"),
        ("2026-11-29 Sunday", "2026-11-29"),
    ])
    func aWeekdayThatAgreesWithTheDayIsCutOff(written: String, day: String) throws {
        #expect(try days(written) == [day, day, day])
    }

    /// Nothing is guessed: these stay as the model wrote them, like any other date the parser does not judge.
    @Test(arguments: [
        "2026-11-27 Monday", "2026-11-27 (czwartek)", "2026-02-30 Monday", "2026-13-01 Friday",
        "2026-11-27 morning", "2026-11-27 (Friday", "2026-11-27Friday", "2026-11-27 next Friday",
        "Friday 2026-11-27", "piątek",
    ])
    func anyOtherDayStaysAsWritten(written: String) throws {
        #expect(try days(written) == [written, written, written])
    }

    /// The `date` of an event and the `due` of a mail and of a task.
    private func days(_ written: String) throws -> [String] {
        let answer = """
            {"actions": [
              {"type": "event", "target": "google", "quote": "q", "speaker": "Ja", "date": "\(written)"},
              {"type": "mail", "target": "google", "quote": "q", "speaker": "Ja", "due": "\(written)"},
              {"type": "task", "target": "jira", "quote": "q", "speaker": "Ja", "due": "\(written)"}
            ]}
            """
        return try parse(answer).proposals.compactMap { $0.date ?? $0.due }
    }

    @Test func aRejectedActionDoesNotStopTheOnesAfterIt() throws {
        let good = action(type: "mail", target: "google", quote: "q")
        let bad = action(type: "record", target: "hubspot", quote: "q")
        let parsed = try parse("{\"actions\": [\([bad, good, bad, good].joined(separator: ","))]}")
        #expect(parsed.proposals.count == 2)
        #expect(parsed.rejected == 2)
    }

    @Test func aTaskNumberAndADurationMustBeExactWholeNumbers() throws {
        func read(_ literal: String) throws -> ActionsParser.Proposal {
            let answer = """
                {"actions": [{"type": "event", "target": "google", "quote": "q", "speaker": "Ja",
                 "duration_min": \(literal), "task": \(literal)}]}
                """
            return try #require(try parse(answer).proposals.first)
        }
        for literal in [
            "1.5", "1.0000000000000001", "0.99999999999999999", "1.00000000000000000001", "0", "-1", "-0",
            "100001", "1e30", "true", "\"5\"",
        ] {
            let proposal = try read(literal)
            #expect(proposal.durationMinutes == nil, "\(literal)")
            #expect(proposal.task == nil, "\(literal)")
        }
        #expect(try read("1440.0000000000001").durationMinutes == nil)
        #expect(try read("1439.9999999999999999").durationMinutes == nil)
        for (literal, value) in [("1", 1), ("20.0", 20), ("2e1", 20), ("21", 21), ("1e2", 100), ("1440", 1_440)] {
            let proposal = try read(literal)
            #expect(proposal.durationMinutes == value, "\(literal)")
            #expect(proposal.task == (value <= 20 ? value : nil), "\(literal)")
        }
    }

    /// `Decimal` keeps 38 significant digits, so a longer literal could lose its fraction on the way in: it is
    /// not a whole number, and the rest of the answer is read.
    @Test func aNumberWithMoreDigitsThanDecimalKeepsIsNotAWholeNumber() throws {
        func read(_ literal: String) throws -> ActionsParser.Proposal {
            let answer = """
                {"actions": [{"type": "event", "target": "google", "quote": "q", "speaker": "Ja",
                 "duration_min": \(literal), "task": \(literal)}]}
                """
            return try #require(try parse(answer).proposals.first)
        }
        let zeros = String(repeating: "0", count: 40)
        let nines = String(repeating: "9", count: 41)
        for literal in [
            "1.\(zeros)1", "0.\(nines)", "1440.\(zeros)1", "1.\(zeros)1e0", "1.\(zeros)1E+0",
            "1.\(String(repeating: "0", count: 38))", "1\(zeros)e-40",
        ] {
            let proposal = try read(literal)
            #expect(proposal.durationMinutes == nil, "\(literal)")
            #expect(proposal.task == nil, "\(literal)")
        }
        // 38 significant digits are kept exactly; zeros in front of them and an exponent are not counted.
        for literal in [
            "1.\(String(repeating: "0", count: 37))", "0.\(zeros)1e41", "1e000000000000000000000000000000000000000",
        ] {
            #expect(try read(literal).task == 1, "\(literal)")
        }
    }

    @Test(arguments: ["1e400", "-1e400", "1e200", "1E+128", "-1e128", "1e-400", "-1e-400", "12.5e999999999"])
    func aNumberDecimalCannotHoldLeavesOnlyItsFieldEmpty(literal: String) throws {
        let mail = action(type: "mail", target: "google", quote: "q")
        let event = """
            {"type": "event", "target": "google", "quote": "e", "speaker": "Ja", "title": "Demo",
             "duration_min": \(literal), "task": \(literal), "ignored": [\(literal)]}
            """
        let parsed = try parse("{\"actions\": [\(mail), \(event)]}")
        #expect(parsed.proposals.map(\.quote) == ["q", "e"])
        #expect(parsed.proposals.last?.title == "Demo")
        #expect(parsed.proposals.last?.durationMinutes == nil)
        #expect(parsed.proposals.last?.task == nil)
    }

    /// What is not a JSON number stays broken, out of range or not.
    @Test func aBrokenNumberOutOfRangeIsStillMalformed() {
        for literal in ["1e400.5", "01e400", "+1e400", "1e400e1", ".1e400"] {
            expectMalformed("{\"actions\": [], \"n\": \(literal)}")
        }
    }

    /// Past 38 significant digits, an exponent of ±80 or the 128 places `Decimal` reads, a literal is no number.
    @Test func aLiteralPastTheLimitsIsNotANumber() throws {
        let zeros = String(repeating: "0", count: 128)
        for literal in [
            "1e81", "1e-81", "1E+81", "1e127", "-1e81", "0e999", "0e-999", "1e99999999999999999999999",
            "1\(String(repeating: "0", count: 38))", "1.\(String(repeating: "0", count: 38))", "0.\(zeros)1",
            "0.0\(zeros)", "0.\(zeros)1e80", "0.\(zeros.dropLast(80))1e-80",
        ] {
            #expect(try numbers(literal) == .array([.other]), "\(literal)")
        }
    }

    /// Every literal within the limits is read as before: `Decimal` takes it, at each corner.
    @Test func aLiteralAtTheLimitsIsReadAsDecimal() throws {
        let nines = String(repeating: "9", count: 38)
        let zeros = String(repeating: "0", count: 128)
        for literal in [
            nines, "\(nines)e80", "\(nines)e-80", "-\(nines)E+80", "-\(nines)e-80", "0.\(nines)e-80", "1e80",
            "1e-80", "1e+0080", "1\(String(repeating: "0", count: 37))e80", "1.\(String(repeating: "0", count: 37))",
            "0.\(zeros.dropLast())1", "0.\(zeros)", "0.\(zeros.dropLast(38))\(nines)",
            "0.\(zeros.dropLast(81))1e-80", "0.\(zeros.dropLast())1e80", "-0", "-0.0e-80", "0e80", "0e-80",
        ] {
            let value = try #require(try JSONDecoder().decode([Decimal].self, from: Data("[\(literal)]".utf8)).first)
            #expect(try numbers(literal) == .array([.number(value)]), "\(literal)")
        }
    }

    private func numbers(_ literal: String) throws -> ActionsValue {
        try ActionsValue(json: Data("[\(literal)]".utf8))
    }

    @Test(arguments: ["1e5,", "1e81,", "1e400,"])
    func anAnswerFullOfExponentsIsReadInLinearTime(literal: String) throws {
        try expectLinearTime(literal, 95_000 / literal.utf8.count) { count in
            let answer = "{\"actions\": [], \"n\": [\(String(repeating: literal, count: count))0]}"
            return {
                let proposals = try parse(answer).proposals
                #expect(proposals.isEmpty)
            }
        }
    }

    @Test func longDigitRunsInsideStringsStayAsWritten() throws {
        let digits = String(repeating: "7", count: 50)
        let quote = "Numer \(digits), \\\"\(digits)\\\" i \\\\ \(digits)"
        let parsed = try parse("{\"actions\": [\(action(type: "mail", target: "google", quote: quote))]}")
        #expect(parsed.proposals.map(\.quote) == ["Numer \(digits), \"\(digits)\" i \\ \(digits)"])
    }

    /// A long number that is not JSON does not become JSON by being set aside.
    @Test func aBrokenLongNumberIsStillMalformed() {
        let zeros = String(repeating: "0", count: 40)
        for literal in ["0\(zeros)1", "1.\(zeros).1", "+1\(zeros)", "1\(zeros)e", "--1\(zeros)"] {
            expectMalformed("{\"actions\": [], \"n\": \(literal)}")
        }
    }

    @Test func aMalformedAnswerIsATypedFailure() {
        let malformed = [
            "", "nothing here", "{\"actions\": 3}", "{\"actions\": [}", "[1, 2, 3]", "{\"other\": []}",
            "```json\n{\"actions\": [\n```",
        ]
        for answer in malformed {
            #expect(throws: ActionsParser.Failure.malformed) {
                try ActionsParser.parse(answer, targets: ActionsFixtures.targets)
            }
        }
    }

    @Test func deepNestingAndAnOversizedAnswerAreRefusedBeforeParsing() {
        // Valid JSON, nested deeper than the cap, in a key the parser would ignore: the limit itself must refuse it.
        let deep =
            "{\"actions\": [], \"ignored\": " + String(repeating: "[", count: 64)
            + String(repeating: "]", count: 64) + "}"
        #expect(throws: ActionsParser.Failure.malformed) {
            try ActionsParser.parse(deep, targets: ActionsFixtures.targets)
        }
        // A valid, parseable answer over the byte cap: the cap itself must refuse it.
        let huge =
            "{\"actions\": [{\"type\": \"mail\", \"target\": \"google\", \"quote\": \""
            + String(repeating: "a", count: ActionsParser.Limits().maxAnswerLength) + "\", \"speaker\": \"Ja\"}]}"
        #expect(throws: ActionsParser.Failure.malformed) {
            try ActionsParser.parse(huge, targets: ActionsFixtures.targets)
        }
    }

    @Test func literalTagsInsideAStringAreKeptAsWritten() throws {
        let quote = "Poprawię <transcript> i </think> w <think>szablonie</think>"
        let parsed = try parse("{\"actions\": [\(action(type: "mail", target: "google", quote: quote))]}")
        #expect(parsed.proposals.map(\.quote) == [quote])
    }

    /// Each of these took one pass over the whole answer per tag, so the time grew with the square of the length.
    @Test func repeatedWrappersAndNestedTagsAreReadInLinearTime() throws {
        let body = action(type: "mail", target: "google", quote: "q")
        try expectLinearTime("wrappers", 5_500) { count in
            let answer = String(repeating: "<think></think>\n", count: count) + "{\"actions\": [\(body)]}"
            return {
                let value = try parse(answer).proposals.count
                #expect(value == 1)
            }
        }
        try expectLinearTime("nested tags", 7_500) { count in
            let nested =
                String(repeating: "<trans", count: count) + "<transcript>" + String(repeating: "cript>", count: count)
            let answer = "{\"actions\": [\(action(type: "mail", target: "google", quote: nested))]}"
            return {
                let value = try parse(answer).proposals.count
                #expect(value == 1)
            }
        }
    }

    /// Compares this thread's CPU time for a shape of `size` and of twice the size, so neither the speed nor the
    /// load of the machine sets the limit: linear work costs about 2 times as much, quadratic work about 4 times.
    /// The least of several runs counts, taken in turns, and no more are taken once the two are close enough.
    private func expectLinearTime(
        _ shape: String, _ size: Int, sourceLocation: SourceLocation = #_sourceLocation,
        work: (Int) -> () throws -> Void
    ) throws {
        let runs = [work(size), work(2 * size)]
        var least = [UInt64.max, UInt64.max]
        for round in 1...30 {
            for (index, run) in runs.enumerated() {
                let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                try run()
                least[index] = min(least[index], clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
            }
            if round >= 3, least[1] * 10 < 32 * least[0] { break }
        }
        let ratio = Double(least[1]) / Double(least[0])
        #expect(
            ratio < 3.2, "\(shape): twice the size took \(ratio) times the CPU time", sourceLocation: sourceLocation)
    }

    @Test func aQuotationMarkInTheProseDoesNotHideNestingInTheAnswer() {
        let deep = String(repeating: "[", count: 64) + String(repeating: "]", count: 64)
        expectMalformed("The offer is 5\" wide.\n{\"actions\": [], \"ignored\": \(deep)}")
    }

    @Test func bracketsAndBracesInTheProseDoNotCount() throws {
        let open = String(repeating: "[", count: 40) + String(repeating: "{", count: 40)
        let body = action(type: "mail", target: "google", quote: "q")
        let parsed = try parse("Braces { and \(open) in prose.\n{\"actions\": [\(body)]}\nDone {see above}.")
        #expect(parsed.proposals.count == 1)
    }

    @Test func bracketsAndEscapedQuotesInsideStringsAreNotNesting() throws {
        let quote = String(repeating: "[{", count: 40) + " \\\" } ] \\\\"
        let parsed = try parse("{\"actions\": [\(action(type: "mail", target: "google", quote: quote))]}")
        #expect(parsed.proposals.map(\.quote) == [String(repeating: "[{", count: 40) + " \" } ] \\"])
    }

    @Test func theRootMustBeTheOneObjectItself() {
        for answer in [
            "[{\"actions\": []}]", "[\n  {\"actions\": []}\n]", "```json\n[{\"actions\": []}]\n```",
            "[1, {\"actions\": []}]", "[[{\"actions\": []}]]", "{{\"actions\": []}}",
            "{\"data\": {\"actions\": []}}", "{\"actions\": []}\n{\"actions\": []}",
        ] {
            expectMalformed(answer)
        }
    }

    /// The bytes next to the object say nothing: it can sit in the middle of an array, or deep inside one.
    @Test func anObjectAnywhereInsideAnArrayIsNotTheRoot() {
        for answer in [
            #"[0,{"actions":[]},0]"#,
            #"[ "a ] b", {"actions": []}, "c" ]"#,
            #"[null, true, false, -1.5e+3, {"actions": []}, 2]"#,
            #"[[], {"actions": []}, []]"#,
            #"["a \" b", {"actions": []}, 1]"#,
            #"[0,[1,{"actions":[]},2],3]"#,
            #"[[1,2],[0,{"actions":[]},0]]"#,
            "```json\n[0,\n{\"actions\": []}\n,0]\n```",
            "Here it is: [0,{\"actions\":[]},0] Done.",
            "[0, <think>hm</think> {\"actions\": []}, 0]",
            #"[0,{"actions":[]},"#,
            #"[NaN, {"actions": []}]"#,
        ] {
            expectMalformed(answer)
        }
    }

    /// A reasoning tag inside a whole string of an array is its content: the array still is around the object.
    @Test func aReasoningTagInsideAStringOfAnArrayDoesNotEndTheArray() {
        for answer in [
            #"["</think>",{"actions":[]},0]"#,
            #"[0, "a </THINK> b", {"actions": []}, 0]"#,
            "[\"</think>\"\n,{\"actions\":[]},0]",
            #"[["</think>"], {"actions": []}, 0]"#,
            #"[{"a": 1}, "\" </think>", {"actions": []}, 0]"#,
        ] {
            expectMalformed(answer)
        }
    }

    @Test func aQuoteThatIsOnlyAReasoningTagIsKeptAsText() throws {
        for tag in ["</think>", "<think>"] {
            let parsed = try parse("{\"actions\": [\(action(type: "mail", target: "google", quote: tag))]}")
            #expect(parsed.proposals.map(\.quote) == [tag])
        }
    }

    /// Known limit: `["` in a sentence before the object, on the same line, reads as an array with a string that
    /// runs into the object. The whole answer is refused, so no proposal is lost without a sign.
    @Test func theProseBracketAndQuoteLimitationRefusesTheAnswer() {
        let body = "{\"actions\": [\(action(type: "mail", target: "google", quote: "q"))]}"
        expectMalformed("I ignored the literal [\" in the transcript. " + body)
    }

    /// Brackets and quotation marks of a sentence are not an array around the object.
    @Test func bracketsInTheProseAreNotAnArrayAroundTheObject() throws {
        let body = "{\"actions\": [\(action(type: "mail", target: "google", quote: "q"))]}"
        for prose in [
            "[1] ", "[1, 2] then ", "[] ", "[ ] ", "[note] ", "[00:05] ", "See [the list, ", "[\"a\" b, ",
            "[1 2, ", "[1,, ", "[[1, ], ", "[\"unfinished\n", "An open [ and a 5\" screen, ",
            "A draft [0,\n</think>\n", "A draft [{\"actions\": [\n</think>\n", "[\"x </think> ",
        ] {
            #expect(try parse(prose + body).proposals.count == 1, "\(prose)")
        }
    }

    /// A template that opens the reasoning block itself leaves only its end; what was drafted before it is not the
    /// answer, however unfinished the draft is.
    @Test func reasoningWithoutItsOpeningTagIsSkipped() throws {
        let draft = action(type: "mail", target: "google", quote: "draft")
        let body = "{\"actions\": [\(action(type: "mail", target: "google", quote: "final"))]}"
        for reasoning in [
            "I could say {\"actions\": [\(draft)]} here.</think>",
            "{\"actions\": [\(draft)]}\n</think>\n",
            "A draft: {\"actions\": [\n</think>\n",
            "A draft: {\"actions\": [{\"quote\": \"unfinished\n</think>\n",
            "A draft: {\"actions\": [ </think> ",
        ] {
            let parsed = try parse(reasoning + body)
            #expect(parsed.proposals.map(\.quote) == ["final"], "\(reasoning)")
        }
        // A block that is never closed holds the rest of the answer, so only what came before it counts.
        expectMalformed("<think>more\n" + body)
        #expect(throws: Never.self) { try parse(body + "\n<think>more {\"actions\": []}") }
    }

    @Test func theAnswerMayWearAReasoningBlockACodeFenceAndASentence() throws {
        let answer = """
            Let me think.
            <think>the user promised to send the offer</think>
            Here is the answer:
            ```json
            {"actions": [\(action(type: "mail", target: "google", quote: "Tak, wyślę ofertę do piątku"))]}
            ```
            Done.
            """
        let parsed = try parse(answer)
        #expect(parsed.proposals.count == 1)
        #expect(parsed.proposals[0].quote == "Tak, wyślę ofertę do piątku")
    }

    @Test func bidiAndControlCharactersNeverReachAProposal() throws {
        let answer = """
            {"actions": [{"type": "mail", "target": "google", "quote": "Tak\u{202E}, wyślę\u{200B}",
             "speaker": "Ja\u{202E}", "title": "Oferta\\u0007", "to": ["Marek\u{202E}"]}]}
            """
        let proposal = try #require(try parse(answer).proposals.first)
        #expect(!proposal.quote.contains("\u{202E}") && !proposal.quote.contains("\u{200B}"))
        #expect(!proposal.speaker.contains("\u{202E}"))
        #expect(!proposal.title.contains("\u{0007}"))
        #expect(!(proposal.to.first ?? "").contains("\u{202E}"))
    }

    /// Of a repeated key the first value counts.
    @Test func aRepeatedKeyKeepsItsFirstValue() throws {
        let parsed = try parse(
            """
            {"actions": [{"type": "mail", "target": "google", "quote": "first", "quote": "second",
             "speaker": "Ja"}], "actions": []}
            """)
        #expect(parsed.proposals.map(\.quote) == ["first"])
    }

    @Test func aBrokenEscapeIsMalformedAndAWholeSurrogatePairIsRead() throws {
        func quoted(_ quote: String) -> String {
            "{\"actions\": [\(action(type: "mail", target: "google", quote: quote))]}"
        }
        for broken in [#"\uZZZZ"#, #"\u12"#, #"\ud83d"#, #"\ude00"#, #"\ud83dx"#, #"\x"#, "a\nb", "a\tb"] {
            expectMalformed(quoted(broken))
        }
        #expect(try parse(quoted(#"😀 ą"#)).proposals.map(\.quote) == ["😀 ą"])
        #expect(try parse(quoted(#"\uD83D\uDE00 \u0105"#)).proposals.map(\.quote) == ["😀 ą"])
    }

    /// Well-formed answers with awkward strings in awkward wrappings, with a fixed seed: every one is read whole.
    @Test func generatedValidAnswersAreAllRead() throws {
        var rng = SeededGenerator(state: 0x395)
        let pieces = [
            "a", "ą", " ", "{", "}", "[", "]", "\"", "\\", ":", ",", "```", "<think>", "</think>", "<transcript>",
            "</tasks>", "😀",
        ]
        let wrappings = [
            ("", ""), ("```json\n", "\n```"), ("<think>{\"actions\": [</think>\n", ""),
            ("A draft {\"actions\": []}\n</think>\n\n", ""), ("Here is a \" and a [ and a {.\n", "\nDone } ] \"."),
        ]
        for round in 0..<200 {
            var quotes: [String] = []
            for _ in 0..<Int.random(in: 0...3, using: &rng) {
                var quote = "q"
                for _ in 0..<Int.random(in: 0...20, using: &rng) {
                    quote += pieces[Int.random(in: 0..<pieces.count, using: &rng)]
                }
                quotes.append(quote + "q")
            }
            let actions = quotes.map { ["type": "mail", "target": "google", "quote": $0, "speaker": "Ja"] }
            let data = try JSONSerialization.data(
                withJSONObject: ["actions": actions],
                options: round.isMultiple(of: 2) ? [.prettyPrinted] : [.withoutEscapingSlashes])
            let wrapping = wrappings[round % wrappings.count]
            let answer = wrapping.0 + String(decoding: data, as: UTF8.self) + wrapping.1
            let parsed = try parse(answer)
            let expected = quotes.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            #expect(parsed.proposals.map(\.quote) == expected, "\(answer)")
        }
    }

    /// Random and mutated answers, with a fixed seed: the parser either refuses the answer or returns proposals that
    /// obey every cap and every offered kind and target. It never traps and never takes longer than the caps allow.
    @Test func randomAndMutatedAnswersNeverCrashOrBreakACap() throws {
        var rng = SeededGenerator(state: 0xA14)
        let alphabet = Array("{}[]\",:\\/*-0123456789abcABC \n\u{202E}😀")
        var answers: [String] = []
        for _ in 0..<150 {
            var text = ""
            for _ in 0..<Int.random(in: 0...300, using: &rng) {
                text.append(alphabet[Int.random(in: 0..<alphabet.count, using: &rng)])
            }
            answers.append(text)
        }
        for _ in 0..<150 {
            var valid = Array(ActionsFixtures.validAnswer)
            for _ in 0..<Int.random(in: 1...8, using: &rng) where !valid.isEmpty {
                let index = Int.random(in: 0..<valid.count, using: &rng)
                switch Int.random(in: 0...2, using: &rng) {
                case 0: valid.remove(at: index)
                case 1: valid[index] = alphabet[Int.random(in: 0..<alphabet.count, using: &rng)]
                default: valid.insert(alphabet[Int.random(in: 0..<alphabet.count, using: &rng)], at: index)
                }
            }
            answers.append(String(valid))
        }

        let limits = ActionsParser.Limits()
        let allowed = ActionsPrompt.allowedTargets(ActionsFixtures.targets)
        var read = 0
        var withdrawals = 0
        for answer in answers {
            do {
                let parsed = try ActionsParser.parse(
                    answer, targets: ActionsFixtures.targets, limits: limits)
                read += parsed.proposals.count
                #expect(parsed.rejected >= 0)
                for proposal in parsed.proposals {
                    #expect(allowed[proposal.target]?.contains(proposal.kind) == true)
                    #expect(proposal.quote.count <= limits.maxQuoteLength)
                    #expect(proposal.title.count <= limits.maxTitleLength)
                    #expect(proposal.text?.count ?? 0 <= limits.maxTextLength)
                    #expect(proposal.to.count <= limits.maxNames)
                    #expect(proposal.participants.count <= limits.maxNames)
                    #expect(proposal.datePhrase?.count ?? 0 <= limits.maxPhraseLength)
                    #expect(proposal.task.map { (1...limits.maxTaskNumber).contains($0) } ?? true)
                    #expect(proposal.promisedBy?.count ?? 0 <= limits.maxNameLength)
                    #expect(proposal.unreadable.isSubset(of: [.date, .time]))
                }
                withdrawals += parsed.withdrawals.count
                #expect(parsed.withdrawals.count <= limits.maxWithdrawals)
                for withdrawal in parsed.withdrawals {
                    #expect(ActionsPrompt.offeredKinds.contains(withdrawal.kind))
                    #expect(!withdrawal.title.isEmpty && withdrawal.title.count <= limits.maxTitleLength)
                    #expect(!withdrawal.quote.isEmpty && withdrawal.quote.count <= limits.maxQuoteLength)
                }
            } catch {
                #expect(error == .malformed)
            }
        }
        // Some mutations stay readable, so the checks above ran on proposals and not only on refusals.
        #expect(read > 50, "\(read)")
        #expect(withdrawals > 25, "\(withdrawals)")
    }

    /// Every beginning of an answer, as a token limit would leave it: the actions read are the first ones, whole.
    @Test func everyCutOfAnAnswerGivesOnlyWholeActionsFromItsStart() throws {
        let whole = try parse(ActionsFixtures.validAnswer).proposals
        let allWithdrawals = try parse(ActionsFixtures.validAnswer).withdrawals
        var withdrawals: Set<Int> = []
        var sizes: Set<Int> = []
        for length in 0...ActionsFixtures.validAnswer.count {
            let answer = String(ActionsFixtures.validAnswer.prefix(length))
            guard let parsed = try? parseCut(answer) else { continue }
            #expect(parsed.proposals == Array(whole.prefix(parsed.proposals.count)), "\(answer)")
            #expect(parsed.rejected == 0)
            sizes.insert(parsed.proposals.count)
            #expect(parsed.withdrawals == Array(allWithdrawals.prefix(parsed.withdrawals.count)), "\(answer)")
            #expect(parsed.withdrawals.isEmpty || parsed.proposals.count == whole.count)
            withdrawals.insert(parsed.withdrawals.count)
        }
        #expect(sizes == [1, 2, 3, 4])
        #expect(withdrawals == [0, 1, 2])
    }

    // MARK: actions2

    private func withdrawal(_ quote: String, type: String = "mail", title: String = "Ankieta") -> String {
        "{\"quote\": \"\(quote)\", \"type\": \"\(type)\", \"title\": \"\(title)\"}"
    }

    @Test func theWithdrawalsAreReadBesideTheActions() throws {
        let parsed = try parse(ActionsFixtures.validAnswer)
        #expect(
            parsed.withdrawals == [
                .init(kind: .mail, title: "Ankieta", quote: "A jednak nie wyślę ankiety", to: ["Ola"]),
                .init(kind: .task, title: "Logo", quote: "Skreślam ten ticket"),
            ])
        #expect(parsed.rejectedWithdrawals == 0)
        #expect(parsed.proposals.map(\.promisedBy) == ["Ja", "Ja", "Ewa", "Ja"])
        #expect(parsed.proposals.allSatisfy { $0.unreadable.isEmpty })
    }

    /// An answer without them, as `actions1` wrote it, and one with something else in their place keep their actions.
    @Test func aWrongWithdrawalCostsOnlyItself() throws {
        let body = action(type: "mail", target: "google", quote: "q")
        for rest in ["", ", \"withdrawals\": null", ", \"withdrawals\": \"none\"", ", \"withdrawals\": {}"] {
            let parsed = try parse("{\"actions\": [\(body)]\(rest)}")
            #expect(parsed.proposals.count == 1)
            #expect(parsed.withdrawals.isEmpty && parsed.rejectedWithdrawals == 0)
        }
        let wrong = [
            "3", "null", "{}", withdrawal(""), withdrawal("q", title: " "), withdrawal("q", type: "record"),
            withdrawal("q", type: "Mail"), "{\"quote\": 5, \"type\": \"mail\", \"title\": \"T\"}",
        ]
        let parsed = try parse(
            "{\"actions\": [\(body)], \"withdrawals\": [\((wrong + [withdrawal("ok")]).joined(separator: ", "))]}")
        #expect(parsed.withdrawals.map(\.quote) == ["ok"])
        #expect(parsed.rejectedWithdrawals == wrong.count)
        #expect(parsed.proposals.count == 1 && parsed.rejected == 0)
    }

    @Test func aWithdrawalIsCappedAndCleanedLikeAnAction() throws {
        let long = String(repeating: "słowo ", count: 200)
        let many = Array(repeating: withdrawal("\(long)\u{202E}", title: "Anna\u{200B} \\n \(long)"), count: 45)
        let parsed = try parse("{\"actions\": [], \"withdrawals\": [\(many.joined(separator: ","))]}")
        #expect(parsed.withdrawals.count == 40)
        #expect(parsed.rejectedWithdrawals == 5)
        let first = try #require(parsed.withdrawals.first)
        #expect(first.quote.count <= 500 && first.quote.count > 450)
        #expect(first.title.count <= 200 && first.title.hasPrefix("Anna słowo"))
        #expect(!first.quote.contains("\u{202E}") && !first.title.contains("\u{200B}"))
    }

    /// "Given and unreadable" is not "not given": only the first stops the merger from using an older day.
    @Test func aDayOrHourThatIsNoTextIsMarked() throws {
        func unreadable(_ type: String, _ fields: String) throws -> Set<ActionGuard.Field> {
            let target = type == "task" ? "jira" : "google"
            let answer = """
                {"actions": [{"type": "\(type)", "target": "\(target)", "quote": "q", "speaker": "Ja", \(fields)}]}
                """
            return try #require(try parse(answer).proposals.first).unreadable
        }
        #expect(try unreadable("mail", "\"due\": 20261127") == [.date])
        #expect(try unreadable("task", "\"date_phrase\": [\"w piątek\"]") == [.date])
        #expect(try unreadable("event", "\"date\": {\"day\": 5}, \"time\": 1500") == [.date, .time])
        #expect(try unreadable("event", "\"time_phrase\": 15") == [.time])
        #expect(try unreadable("event", "\"date\": null, \"time\": false, \"time_phrase\": \"\"") == [])
        #expect(try unreadable("mail", "\"date\": 5") == [])
    }

    @Test func aLongListOfWithdrawalsIsReadInLinearTime() throws {
        for stopped in [false, true] {
            try expectLinearTime("withdrawals, cut: \(stopped)", 800) { count in
                let body = action(type: "mail", target: "google", quote: "q")
                let list = Array(repeating: withdrawal("jednak nie"), count: count).joined(separator: ",")
                let answer = "{\"actions\": [\(body)], \"withdrawals\": [\(list)\(stopped ? "" : "]}")"
                return {
                    let parsed = try ActionsParser.parse(
                        answer, targets: ActionsFixtures.targets, stoppedByTokenLimit: stopped)
                    #expect(parsed.withdrawals.count == 40 && parsed.answerWasCut == stopped)
                }
            }
        }
    }

    // MARK: Helpers

    private func expectMalformed(_ answer: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(throws: ActionsParser.Failure.malformed, "\(answer)", sourceLocation: sourceLocation) {
            try parse(answer)
        }
    }

    private func action(type: String, target: String, quote: String) -> String {
        """
        {"type": "\(type)", "target": "\(target)", "quote": "\(quote)", "speaker": "Ja", "title": "T"}
        """
    }
}

/// A small deterministic generator (SplitMix64), so the fuzz test fails the same way on every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
