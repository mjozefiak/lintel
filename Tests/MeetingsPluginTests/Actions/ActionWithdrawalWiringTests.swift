import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// The second question inside a detection: behind its switch, Claude only, one result (LIN-54). Invented meeting.
@Suite struct ActionWithdrawalWiringTests {
    private static let document = PipelineFixtures.document([
        (PipelineFixtures.marta, "Wyślę Tomkowi ofertę na regały."),
        (PipelineFixtures.marta, "Zamówię farbę do magazynu."),
        (PipelineFixtures.marta, "Oferty na regały jednak nie wysyłam."),
    ])

    /// One card, and not of the offer: it asks only because it stands beside the taken back promise.
    private static var actions: [[String: Any]] {
        [
            PipelineFixtures.action(
                "task", "jira", "Zamówię farbę do magazynu", title: "Zamówić farbę", ["assignee": "Marta"])
        ]
    }

    private static var withdrawal: [String: Any] {
        PipelineFixtures.withdrawal("mail", "Oferta na regały", "Oferty na regały jednak nie wysyłam")
            .merging(["promise": ["Wyślę Tomkowi ofertę na regały"]]) { $1 }
    }

    private static let first = PipelineFixtures.answer(actions, withdrawals: [withdrawal]).text

    private static func second(_ verdict: String) -> String {
        #"{"promise": [{"line": 1, "words": "ofertę na regały"}], "cards": {"K1": "\#(verdict)"}}"#
    }

    private static func process(first: String = first, second: String = second("other"), failing: Bool = false)
        -> CountingProviderProcess
    {
        CountingProviderProcess { call, _ in
            ProviderFixtures.output(answer: call == 1 ? first : second, isError: call > 1 && failing)
        }
    }

    private static func detector(_ process: CountingProviderProcess, asks: Bool) -> ActionsDetector {
        var dependencies = ActionsDetector.Dependencies(
            targets: { PipelineFixtures.targets },
            runner: ProviderFixtures.runner(process, gate: ProviderGate()), modelFile: { _ in nil })
        dependencies.timeZone = { PipelineFixtures.warsaw }
        dependencies.asksAboutWithdrawals = asks
        return ActionsDetector(dependencies)
    }

    private static var authorization: ActionsAuthorization {
        let writer = ActionsWriter.provider(ActionsFixtureSet.selection)
        return ActionsAuthorization(
            writer: writer, isOn: { true }, currentWriter: { writer }, isMeetingLive: { true })
    }

    private static func detect(_ process: CountingProviderProcess, asks: Bool = true) async throws -> ActionsDetection {
        try await detector(process, asks: asks).detect(
            ActionsMaterial(document: document, selfName: nil), authorization: authorization)
    }

    private static func card(_ detection: ActionsDetection) throws -> DetectedAction {
        #expect(detection.actions.count == 1)
        return try #require(detection.actions.first)
    }

    private static let promises = [
        "Wyślę Tomkowi ofertę na regały", "Zamówię drabinę do magazynu", "Przygotuję grafik dyżurów na maj",
        "Napiszę notatkę o reklamacji", "Zadzwonię do firmy sprzątającej",
    ]
    private static let takenBack = [
        "Oferty na regały jednak nie wysyłam", "Drabiny jednak nie zamawiam", "Grafiku dyżurów jednak nie robię",
        "Notatki o reklamacji jednak nie piszę", "Do firmy sprzątającej jednak nie dzwonię",
    ]

    /// Five promises, one more that stands, and `count` of the five taken back: the detection, whose second requests
    /// all fail.
    private static func detectTakenBack(_ count: Int) async throws -> (CountingProviderProcess, DetectedAction) {
        let lines = promises + ["Zamówię farbę do kuchni"] + takenBack.prefix(count)
        let titles = ["Oferta", "Drabina", "Grafik dyżurów", "Notatka o reklamacji", "Firma sprzątająca"]
        let withdrawals = (0..<count).map { index in
            PipelineFixtures.withdrawal("task", titles[index], takenBack[index])
                .merging(["promise": [promises[index]]]) { $1 }
        }
        let answer = PipelineFixtures.answer(
            [PipelineFixtures.action("task", "jira", lines[5], title: "Kupić farbę", ["assignee": "Marta"])],
            withdrawals: withdrawals
        ).text
        let process = process(first: answer, failing: true)
        let document = PipelineFixtures.document(lines.map { (PipelineFixtures.marta, $0 + ".") })
        let detection = try await detector(process, asks: true).detect(
            ActionsMaterial(document: document, selfName: nil), authorization: authorization)
        return (process, try card(detection))
    }

    /// Four withdrawals are four more requests, none sent again after it failed; with five nothing more leaves. The
    /// card asks either way.
    @Test(arguments: [(4, 5), (5, 1)])
    func pastFourWithdrawalsNoRequestLeaves(withdrawals: Int, requests: Int) async throws {
        let (process, card) = try await Self.detectTakenBack(withdrawals)
        #expect(process.contentRuns == requests)
        #expect(card.content.flags.withdrawalReported)
        #expect(card.content.readiness == .needsYou)
    }

    @Test func aCertainSecondAnswerTakesTheQuestionOff() async throws {
        let process = Self.process()
        let card = try Self.card(try await Self.detect(process))
        #expect(process.contentRuns == 2)
        #expect(!card.content.flags.withdrawalReported)
        #expect(card.content.readiness == .ready)
    }

    /// Off, as the app has it, the card asks as before and not one more request is sent.
    @Test func switchedOffItAsksNothing() async throws {
        #expect(!ActionWithdrawalAsk.isEnabled)
        let process = Self.process()
        var dependencies = ActionsDetector.Dependencies(
            targets: { PipelineFixtures.targets },
            runner: ProviderFixtures.runner(process, gate: ProviderGate()), modelFile: { _ in nil })
        dependencies.timeZone = { PipelineFixtures.warsaw }
        let detection = try await ActionsDetector(dependencies).detect(
            ActionsMaterial(document: Self.document, selfName: nil), authorization: Self.authorization)
        let card = try Self.card(detection)
        #expect(process.contentRuns == 1)
        #expect(card.content.flags.withdrawalReported)
        #expect(card.content.readiness == .needsYou)
    }

    /// The way in for a measurement on saved answers: the judge's meeting as the detection builds it, without a request.
    @Test func theJudgesMeetingComesFromASavedAnswer() throws {
        let pipeline = PipelineFixtures.pipeline(Self.document)
        let meeting = try #require(try pipeline.withdrawalMeeting([ActionsPipeline.Answer(text: Self.first)]))
        #expect(meeting.lines.map(\.text).count == 3)
        #expect(meeting.lines.allSatisfy { $0.speaker == String(PipelineFixtures.marta) })
        #expect(meeting.withdrawals.map(\.lines) == [[3]])
        #expect(meeting.withdrawals.map(\.promised) == [[1]])
        #expect(meeting.cards.map(\.lines) == [[2]])
        #expect(meeting.cards.map(\.asks) == [true])
        #expect(meeting.cards.first?.people == [String(PipelineFixtures.marta)])
        #expect(meeting.isListComplete)
        #expect(meeting == (try pipeline.detect([ActionsPipeline.Answer(text: Self.first)])).second?.meeting)
        let quiet = PipelineFixtures.answer(Self.actions)
        #expect(try pipeline.withdrawalMeeting([quiet]) == nil)
        let cut = ActionsPipeline.Answer(text: Self.first, stoppedByTokenLimit: true)
        #expect(try pipeline.withdrawalMeeting([cut])?.isListComplete == false)
    }

    /// On or off, only the question differs.
    @Test func onlyTheQuestionIsTakenOff() async throws {
        let asked = try Self.card(try await Self.detect(Self.process()))
        var expected = try Self.card(try await Self.detect(Self.process(), asks: false))
        expected.content.flags.withdrawalReported = false
        expected.content.flags.asksBesides = false
        // With the question go the words it was about.
        #expect(expected.content.flags.said != nil)
        expected.content.flags.said = nil
        expected.content.readiness = .ready
        #expect(asked == expected)
    }

    /// Whatever is cleared, only the rule's own question goes: no card gets one, and a card that did not ask stays as
    /// it was.
    @Test func theSecondQuestionNeverAddsAQuestion() throws {
        let filler = (0..<5).map { (PipelineFixtures.tomek as Int64?, "Punkt \($0) bez zmian.") }
        let lines: [(Int64?, String)] =
            [
                (PipelineFixtures.marta, "Wyślę Tomkowi ofertę na regały."),
                (PipelineFixtures.marta, "Zamówię farbę do magazynu."),
                (PipelineFixtures.marta, "Oferty na regały jednak nie wysyłam."),
            ] + filler + [(PipelineFixtures.marta, "Przygotuję plan urlopów.")]
        let actions =
            Self.actions + [
                PipelineFixtures.action(
                    "task", "jira", "Przygotuję plan urlopów", title: "Plan urlopów", ["assignee": "Marta"])
            ]
        let before = try PipelineFixtures.pipeline(lines).detect([
            PipelineFixtures.answer(actions, withdrawals: [Self.withdrawal])
        ])
        #expect(before.actions.map(\.content.flags.withdrawalReported) == [true, false])
        var after = before
        after.takeOffQuestion(of: [0, 1, 7])
        #expect(after.actions.map(\.content.flags.withdrawalReported) == [false, false])
        #expect(after.actions.last == before.actions.last)
        #expect(after.questions.isEmpty)
    }

    /// Every card `other`, on the promised lines of the meeting itself: the surest second answer there can be.
    static func allCleared(_ outcome: ActionsPipeline.Outcome) -> ActionsPipeline.Outcome {
        var after = outcome
        guard let second = outcome.second else { return after }
        var answers: [Int: [ActionWithdrawalCheck.Answer]] = [:]
        for (place, withdrawal) in second.meeting.withdrawals.enumerated() {
            let promise = withdrawal.promised.sorted().map {
                "{\"line\": \($0), \"words\": \"\(second.meeting.lines[$0 - 1].text)\"}"
            }.joined(separator: ", ")
            let cards = second.meeting.cards.indices.map { "\"K\($0 + 1)\": \"other\"" }.joined(separator: ", ")
            answers[place] = [.init(text: "{\"promise\": [\(promise)], \"cards\": {\(cards)}}")]
        }
        after.takeOffQuestion(of: ActionWithdrawalCheck.cleared(second.meeting, answers: answers))
        return after
    }

    /// The task asks who does it for a reason of its own too: that stays.
    @Test func anotherReasonStays() throws {
        let task = PipelineFixtures.action(
            "task", "jira", "Zamówię farbę do magazynu", title: "Farba", ["assignee": 5])
        let before = try PipelineFixtures.pipeline(Self.document).detect([
            PipelineFixtures.answer([task], withdrawals: [Self.withdrawal])
        ])
        let card = try #require(Self.allCleared(before).actions.first)
        #expect(!card.content.flags.withdrawalReported)
        #expect(card.content.readiness == .needsYou)
    }

    /// The day and the hour of the first mention are not taken over while a withdrawal asks; without the question
    /// the card would be ready without them, so it keeps asking.
    @Test(arguments: [false, true])
    func aDayOfAnEarlierMentionKeepsTheQuestion(isRepeatedWithoutIt: Bool) throws {
        let first = "Zamówię farbę do magazynu w piątek"
        let again = "farbę do magazynu zamówię ja"
        let lines: [(Int64?, String)] =
            [(PipelineFixtures.marta, "Wyślę Tomkowi ofertę na regały."), (PipelineFixtures.marta, first + ".")]
            + (isRepeatedWithoutIt ? [(PipelineFixtures.marta, "Tak, " + again + ".")] : [])
            + [(PipelineFixtures.marta, "Oferty na regały jednak nie wysyłam.")]
        let said = PipelineFixtures.action(
            "task", "jira", first, title: "Zamówić farbę",
            ["assignee": "Marta", "due": "2026-12-11", "date_phrase": "w piątek"])
        let repeated = PipelineFixtures.action("task", "jira", again, title: "Zamówić farbę", ["assignee": "Marta"])
        let actions = [said] + (isRepeatedWithoutIt ? [repeated] : [])
        let pipeline = PipelineFixtures.pipeline(lines)
        let plain = try pipeline.detect([PipelineFixtures.answer(actions)])
        let after = Self.allCleared(
            try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: [Self.withdrawal])]))
        let card = try #require(after.actions.first)
        #expect(card.content.flags.withdrawalReported == isRepeatedWithoutIt)
        if !isRepeatedWithoutIt { #expect(card.content.fields == plain.actions.first?.content.fields) }
    }

    /// A day the transcript does not bear out is not suggested again while a withdrawal asks: without the question the
    /// card would go without the suggestion, or without the doubt itself, so it keeps asking.
    @Test(arguments: [false, true])
    func aSuggestedDayTheWithdrawalDropsKeepsTheQuestion(isRepeatedWithoutIt: Bool) throws {
        let first = "Zamówię farbę do magazynu"
        let again = "farbę do magazynu zamówię ja"
        let lines: [(Int64?, String)] =
            [(PipelineFixtures.marta, "Wyślę Tomkowi ofertę na regały."), (PipelineFixtures.marta, first + ".")]
            + (isRepeatedWithoutIt ? [(PipelineFixtures.marta, "Tak, " + again + ".")] : [])
            + [(PipelineFixtures.marta, "Oferty na regały jednak nie wysyłam.")]
        // A day nobody said: it is only suggested.
        let said = PipelineFixtures.action(
            "task", "jira", first, title: "Zamówić farbę", ["assignee": "Marta", "due": "2026-12-11"])
        let repeated = PipelineFixtures.action("task", "jira", again, title: "Zamówić farbę", ["assignee": "Marta"])
        let actions = [said] + (isRepeatedWithoutIt ? [repeated] : [])
        let pipeline = PipelineFixtures.pipeline(lines)
        let plain = try #require(try pipeline.detect([PipelineFixtures.answer(actions)]).actions.first)
        #expect(plain.content.flags.unconfirmedDate && plain.content.flags.suggestedDate)
        let after = Self.allCleared(
            try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: [Self.withdrawal])]))
        let card = try #require(after.actions.first)
        #expect(card.content.flags.withdrawalReported)
        #expect(card.content.readiness == .needsYou)
    }

    /// A card of a conditional promise asks whatever the second answer says, so it is not asked about.
    @Test(arguments: [false, true])
    func theSecondQuestionNeverTakesOffTheConditionsQuestion(isOfAnEarlierMention: Bool) throws {
        let rota = "Przygotuję grafik dyżurów"
        let earlier = "Jeśli budżet przejdzie, przygotuję grafik dyżurów"
        let spoken =
            isOfAnEarlierMention
            ? [earlier, "Dobrze", rota] : ["Jeśli budżet przejdzie", rota]
        let lines: [(Int64?, String)] =
            [(PipelineFixtures.marta, "Wyślę Tomkowi ofertę na regały."), (PipelineFixtures.marta, "Zamówię farbę.")]
            + spoken.map { (PipelineFixtures.marta, $0 + ".") }
            + [(PipelineFixtures.marta, "Oferty na regały jednak nie wysyłam.")]
        func task(_ quote: String, _ title: String, condition: String? = nil) -> [String: Any] {
            var more: [String: Any] = ["assignee": "Marta"]
            more["condition"] = condition
            return PipelineFixtures.action("task", "jira", quote, title: title, more)
        }
        let actions =
            [task("Zamówię farbę", "Farba")]
            + (isOfAnEarlierMention
                ? [task(earlier, "Grafik", condition: "Jeśli budżet przejdzie"), task(rota, "Grafik")]
                : [task(rota, "Grafik", condition: "Jeśli budżet przejdzie")])
        let before = try PipelineFixtures.pipeline(lines).detect([
            PipelineFixtures.answer(actions, withdrawals: [Self.withdrawal])
        ])
        let after = Self.allCleared(before)
        try #require(after.actions.count == 2)
        // The plain promise beside it is freed, so the answers did say something.
        #expect(!after.actions[0].content.flags.withdrawalReported)
        #expect(before.second?.meeting.cards.map(\.asks) == [true, false])
        #expect(after.actions[1] == before.actions[1])
        #expect(after.actions[1].content.flags.withdrawalReported)
        #expect(after.actions[1].content.readiness == .needsYou)
        // With no other card to free, nothing is asked at all.
        let alone = try PipelineFixtures.pipeline(lines).detect([
            PipelineFixtures.answer(Array(actions.dropFirst()), withdrawals: [Self.withdrawal])
        ])
        #expect(alone.second == nil && alone.actions.count == 1)
    }

    /// Over random meetings with promises said twice: clearing changes the question and the readiness only, and a
    /// card it makes ready has the fields of the same answer without withdrawals.
    @Test func aCardMadeReadyHasWhatItWouldHaveWithoutTheWithdrawal() throws {
        var random = RandomMeeting.Numbers(seed: 54)
        let marta = PipelineFixtures.marta as Int64?
        let things = [
            ("farbę do magazynu", "Farba"), ("grafik dyżurów", "Grafik"), ("umowę z drukarnią", "Umowa"),
            ("ofertę na regały", "Oferta"),
        ]
        var freed = 0
        for _ in 0..<600 {
            var lines: [(Int64?, String)] = []
            var actions: [[String: Any]] = []
            var spoken: [(thing: Int, quote: String)] = []
            for step in 0..<random.one(of: [2, 3, 4, 5]) {
                let thing = random.one(of: [0, 1, 2, 3])
                let speaker = random.isTrue(75) ? marta : PipelineFixtures.tomek
                let name = speaker == marta ? "Marta" : "Tomek"
                let kind = random.one(of: ["task", "mail"])
                let day = random.isTrue(40)
                let lead = ["No to", "Dobrze,", "Potem", "Jeszcze", "Okej,"][step]
                let tail = (kind == "mail" ? " dla Oli" : "") + (day ? " w piątek" : "")
                let quote = "\(lead) zrobię \(things[thing].0)\(tail)"
                var more: [String: Any] = kind == "task" ? ["assignee": name] : ["to": ["Ola"], "text": "Cześć"]
                if day { more.merge(["due": "2026-12-11", "date_phrase": "w piątek"]) { $1 } }
                lines.append((speaker, quote + "."))
                actions.append(
                    PipelineFixtures.action(
                        kind, kind == "task" ? "jira" : "google", quote, speaker: name, title: things[thing].1, more))
                spoken.append((thing, quote))
                if random.isTrue(30) { lines.append((PipelineFixtures.ola, "Punkt \(step) bez zmian.")) }
            }
            var withdrawals: [[String: Any]] = []
            for _ in 0..<random.one(of: [1, 1, 2]) {
                let back = random.one(of: spoken)
                let words = random.isTrue(75) ? "\(things[back.thing].0) jednak nie zrobię" : "to jednak nie zrobię"
                lines.append((random.isTrue(80) ? marta : PipelineFixtures.tomek, words + "."))
                withdrawals.append(
                    PipelineFixtures.withdrawal("task", random.isTrue(70) ? things[back.thing].1 : "Coś", words)
                        .merging(["promise": [back.quote]]) { $1 })
            }
            let pipeline = PipelineFixtures.pipeline(lines)
            let plain = try pipeline.detect([PipelineFixtures.answer(actions)])
            let before = try pipeline.detect([PipelineFixtures.answer(actions, withdrawals: withdrawals)])
            let after = Self.allCleared(before)
            for (old, new) in zip(before.actions, after.actions) where old != new {
                freed += 1
                #expect(old.content.fields == new.content.fields && old.evidence == new.evidence)
                guard new.content.readiness == .ready,
                    let same = plain.actions.first(where: { $0.evidence.quote == new.evidence.quote })
                else { continue }
                #expect(same.content.fields == new.content.fields, "\(lines.map(\.1))")
            }
        }
        #expect(freed > 20)
    }

    /// A voice nobody is sure of and a promise the transcript does not have are not guessed: not even a sure second
    /// answer takes a question off.
    @Test func doubtAboutTheVoiceOrThePromiseClearsNothing() throws {
        let answer = ActionsPipeline.Answer(text: Self.first)
        let room = PipelineFixtures.document(
            Self.document.segments.map { ($0.speakerID, $0.text) },
            speakers: PipelineFixtures.speakers.map {
                var speaker = $0
                speaker.isSelf = false
                return speaker
            })
        #expect(try PipelineFixtures.pipeline(room).detect([answer]).second == nil)
        let inRoom = try #require(try PipelineFixtures.pipeline(room).detect([answer]).withdrawalMeeting)
        #expect(inRoom.lines.allSatisfy { $0.speaker == nil })
        #expect(inRoom.cards.allSatisfy { $0.people == nil })
        let sure = [0: [ActionWithdrawalCheck.Answer(text: Self.second("other"))]]
        #expect(ActionWithdrawalCheck.cleared(inRoom, answers: sure).isEmpty)
        let marked = try #require(try PipelineFixtures.pipeline(Self.document).withdrawalMeeting([answer]))
        #expect(ActionWithdrawalCheck.cleared(marked, answers: sure) == [0])

        let unheard = Self.withdrawal.merging([
            "promise": ["Wyślę Tomkowi ofertę na regały", "słowa, których nikt nie powiedział"]
        ]) { $1 }
        let outcome = try PipelineFixtures.pipeline(Self.document).detect([
            PipelineFixtures.answer(Self.actions, withdrawals: [unheard])
        ])
        #expect(outcome.withdrawalMeeting?.withdrawals.map(\.promised) == [[]])
        #expect(outcome.second == nil)
    }

    @Test(arguments: ["same", "unsure", "not json"])
    func anyDoubtKeepsTheQuestion(verdict: String) async throws {
        let second = verdict == "not json" ? verdict : Self.second(verdict)
        let card = try Self.card(try await Self.detect(Self.process(second: second)))
        #expect(card.content.flags.withdrawalReported)
        #expect(card.content.readiness == .needsYou)
    }

    @Test func aFailedSecondRequestKeepsTheQuestion() async throws {
        let process = Self.process(failing: true)
        let card = try Self.card(try await Self.detect(process))
        #expect(process.contentRuns == 2)
        #expect(card.content.flags.withdrawalReported)
    }

    /// An entry of the list nobody can read may be a withdrawal of anything.
    @Test func anUnreadableEntryAsksNothing() async throws {
        let first = PipelineFixtures.answer(Self.actions, withdrawals: [Self.withdrawal, ["type": "mail"]]).text
        let process = Self.process(first: first)
        let detection = try await Self.detect(process)
        #expect(process.contentRuns == 1)
        #expect(detection.actions.allSatisfy { $0.content.flags.withdrawalReported })
    }

    /// Zero second requests when the judge could take nothing off: a room where nobody is marked as the user, and a
    /// promise the transcript does not have.
    @Test(arguments: [true, false])
    func nothingMoreIsSentWhenNoAnswerCouldClear(isRoom: Bool) async throws {
        let speakers = PipelineFixtures.speakers.map {
            var speaker = $0
            speaker.isSelf = speaker.isSelf && !isRoom
            return speaker
        }
        let document = PipelineFixtures.document(
            Self.document.segments.map { ($0.speakerID, $0.text) }, speakers: speakers)
        let withdrawal =
            isRoom
            ? Self.withdrawal
            : Self.withdrawal.merging(["promise": ["słowa, których nikt nie powiedział"]]) { $1 }
        let process = Self.process(
            first: PipelineFixtures.answer(Self.actions, withdrawals: [withdrawal]).text)
        let detection = try await Self.detector(process, asks: true).detect(
            ActionsMaterial(document: document, selfName: nil), authorization: Self.authorization)
        #expect(process.contentRuns == 1)
        #expect(detection.actions.allSatisfy { $0.content.flags.withdrawalReported })
        #expect(!detection.actions.isEmpty)
    }

    @Test func aMeetingWithoutAWithdrawalAsksOnce() async throws {
        let process = Self.process(first: PipelineFixtures.answer(Self.actions).text)
        _ = try await Self.detect(process)
        #expect(process.contentRuns == 1)
    }

    @Test func cancellingDuringTheSecondQuestionEndsTheDetection() async throws {
        let started = CountLatch()
        let release = LintelTestSupport.Latch()
        let first = Self.first
        let process = CountingProviderProcess { call, _ in
            if call > 1 {
                started.increment()
                guard await release.wait() else { throw CancellationError() }
            }
            return ProviderFixtures.output(answer: first)
        }
        let detector = Self.detector(process, asks: true)
        let authorization = Self.authorization
        let material = ActionsMaterial(document: Self.document, selfName: nil)
        let task = Task<ActionsDetectionFailure?, Never> {
            do throws(ActionsDetectionFailure) {
                _ = try await detector.detect(material, authorization: authorization)
                return nil
            } catch {
                return error
            }
        }
        await started.wait(atLeast: 1)
        task.cancel()
        #expect(await task.value == .cancelled)
    }
}
