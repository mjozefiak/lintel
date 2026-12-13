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
               "title": {"x": 1}, "text": 7, "to": "Marek", "due": ["2026-11-27"], "task": true}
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
        let wrappers = String(repeating: "<think></think>\n", count: 8_000) + "{\"actions\": [\(body)]}"
        let nested =
            String(repeating: "<trans", count: 4_000) + "<transcript>" + String(repeating: "cript>", count: 4_000)
        let tags = "{\"actions\": [\(action(type: "mail", target: "google", quote: nested))]}"
        let clock = ContinuousClock()
        let elapsed = try clock.measure {
            let first = try parse(wrappers).proposals.count
            let second = try parse(tags).proposals.count
            #expect(first == 1 && second == 1)
        }
        #expect(elapsed < .seconds(10), "\(elapsed)")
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
                }
            } catch {
                #expect(error == .malformed)
            }
        }
        // Some mutations stay readable, so the checks above ran on proposals and not only on refusals.
        #expect(read > 50, "\(read)")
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
