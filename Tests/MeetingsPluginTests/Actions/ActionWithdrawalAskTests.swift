import Foundation
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// How the second question is sent: four at once, one common limit, and every stop of the first request (LIN-54).
struct ActionWithdrawalAskTests {
    private static let writer = ActionsWriter.provider(ActionsFixtureSet.selection)

    struct Switches: Sendable {
        var isOn = true
        var chosen: ActionsWriter? = ActionWithdrawalAskTests.writer
        var isLive = true
        var mayStart = true
    }

    /// What can happen to a job under way: the switch, the choice, the meeting and Quit.
    enum Stop: CaseIterable, Sendable {
        case switchedOff, anotherChoice, noChoice, meetingDeleted, quitting

        func apply(to switches: inout Switches) {
            switch self {
            case .switchedOff: switches.isOn = false
            case .anotherChoice: switches.chosen = .localModel(LLMModelCatalog.actionsModel)
            case .noChoice: switches.chosen = nil
            case .meetingDeleted: switches.isLive = false
            case .quitting: switches.mayStart = false
            }
        }
    }

    /// A process that answers "answer N" for the question "question N", at once or when `release` opens.
    private struct Fake {
        let process: CountingProviderProcess
        let started = CountLatch()
        let cancelled = CountLatch()
        let release = LintelTestSupport.Latch()
        let switches = Shared(Switches())

        init(atOnce: Set<Int> = [], failing: Set<Int> = []) {
            let started = started
            let cancelled = cancelled
            let release = release
            process = CountingProviderProcess { _, spec in
                let input = String(decoding: spec.stdin, as: UTF8.self)
                let number = input.firstMatch(of: /question (\d+)/).flatMap { Int($0.1) } ?? -1
                started.increment()
                if !atOnce.contains(number), await !release.wait() {
                    cancelled.increment()
                    throw CancellationError()
                }
                return ProviderFixtures.output(answer: "answer \(number)", isError: failing.contains(number))
            }
        }

        func ask(
            writer: ActionsWriter = ActionWithdrawalAskTests.writer,
            sleep: @escaping @Sendable (Duration) async throws -> Void = LintelTestSupport.TestClock().sleeper
        ) -> ActionWithdrawalAsk {
            let switches = switches
            var authorization = ActionsAuthorization(
                writer: writer, isOn: { switches.get().isOn }, currentWriter: { switches.get().chosen },
                isMeetingLive: { switches.get().isLive })
            authorization.mayStart = { switches.get().mayStart }
            return ActionWithdrawalAsk(
                runner: ProviderFixtures.runner(process, gate: ProviderGate()), authorization: authorization,
                sleep: sleep)
        }
    }

    private static func questions(_ count: Int) -> [Int: [ChatMessage]] {
        Dictionary(
            uniqueKeysWithValues: (0..<count).map {
                ($0, [ChatMessage(role: "system", content: "s"), ChatMessage(role: "user", content: "question \($0)")])
            })
    }

    private static func texts(_ answers: [Int: [ActionWithdrawalCheck.Answer]]) -> [Int: [String]] {
        answers.mapValues { $0.map(\.text) }
    }

    @Test func everyWithdrawalIsAskedAboutAndAtMostFourAtOnce() async {
        let fake = Fake()
        let ask = fake.ask()
        let task = Task { await ask.answers(Self.questions(6)) }
        await fake.started.wait(atLeast: 4)
        #expect(fake.process.contentRuns == 4)
        fake.release.open()
        let answers = await task.value
        #expect(Self.texts(answers) == Dictionary(uniqueKeysWithValues: (0..<6).map { ($0, ["answer \($0)"]) }))
        #expect(fake.process.contentRuns == 6)
    }

    @Test(arguments: Stop.allCases)
    func nothingIsSentAfterAStop(stop: Stop) async {
        let fake = Fake()
        fake.switches.update { stop.apply(to: &$0) }
        fake.release.open()
        #expect(await fake.ask().answers(Self.questions(2)).isEmpty)
        #expect(fake.process.contentRuns == 0)
    }

    /// The questions that wait for their turn are not sent once the stop came.
    @Test(arguments: Stop.allCases)
    func aStopWhileQuestionsWaitSendsNoMore(stop: Stop) async {
        let fake = Fake()
        let ask = fake.ask()
        let task = Task { await ask.answers(Self.questions(6)) }
        await fake.started.wait(atLeast: 4)
        fake.switches.update { stop.apply(to: &$0) }
        fake.release.open()
        _ = await task.value
        #expect(fake.process.contentRuns == 4)
    }

    @Test func cancellingTheJobEndsTheRequestsUnderWayAndStartsNone() async {
        let fake = Fake()
        let ask = fake.ask()
        let task = Task { await ask.answers(Self.questions(6)) }
        await fake.started.wait(atLeast: 4)
        task.cancel()
        #expect(await task.value.isEmpty)
        #expect(fake.cancelled.count == 4)
        #expect(fake.process.contentRuns == 4)
    }

    /// After twenty seconds what has answered is all there is.
    @Test func theLimitKeepsTheAnswersThatCame() async {
        let fake = Fake(atOnce: [0])
        let clock = LintelTestSupport.TestClock()
        let ask = fake.ask(sleep: clock.sleeper)
        let task = Task { await ask.answers(Self.questions(5)) }
        // The fifth starts only when the first has been taken.
        await fake.started.wait(atLeast: 5)
        await clock.waitForSleepers(1)
        clock.advance(by: ActionWithdrawalAsk.limit - .seconds(1))
        #expect(fake.cancelled.count == 0)
        clock.advance(by: .seconds(1))
        #expect(Self.texts(await task.value) == [0: ["answer 0"]])
        #expect(fake.cancelled.count == 4)
        #expect(ActionWithdrawalAsk.limit == .seconds(20))
    }

    @Test func aFailedRequestHasNoAnswer() async {
        let fake = Fake(failing: [1])
        fake.release.open()
        #expect(Self.texts(await fake.ask().answers(Self.questions(3))) == [0: ["answer 0"], 2: ["answer 2"]])
    }

    /// A question that failed or came too late is not sent again: one request each. Late: a question past the fourth is
    /// sent only when an answer was taken, so the seventh request says that the first three answers are in.
    @Test(arguments: [false, true])
    func noQuestionIsSentTwice(isLate: Bool) async {
        let fake = Fake(atOnce: [0, 1, 2], failing: isLate ? [] : [3])
        let count = isLate ? 7 : 4
        let clock = LintelTestSupport.TestClock()
        let ask = fake.ask(sleep: clock.sleeper)
        if !isLate { fake.release.open() }
        let task = Task { await ask.answers(Self.questions(count)) }
        if isLate {
            await fake.started.wait(atLeast: count)
            await clock.waitForSleepers(1)
            clock.advance(by: ActionWithdrawalAsk.limit)
        }
        #expect(Self.texts(await task.value) == [0: ["answer 0"], 1: ["answer 1"], 2: ["answer 2"]])
        #expect(fake.process.contentRuns == count)
    }

    @Test(arguments: [
        ActionsWriter.localModel(LLMModelCatalog.actionsModel),
        .server(URL(string: "http://127.0.0.1:11434")!, model: nil),
    ])
    func onlyClaudeIsAsked(writer: ActionsWriter) async {
        let fake = Fake()
        fake.release.open()
        fake.switches.update { $0.chosen = writer }
        #expect(await fake.ask(writer: writer).answers(Self.questions(2)).isEmpty)
        #expect(fake.process.contentRuns == 0)
    }
}
