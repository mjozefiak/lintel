import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// An answer that cannot be read is asked for once more (LIN-124). Invented meetings.
private enum Invented {
    static let document = PipelineFixtures.document([
        (PipelineFixtures.marta, "Zamówię farbę do magazynu."),
        (PipelineFixtures.marta, "Przygotuję grafik dyżurów."),
    ])

    static func task(_ quote: String, _ title: String) -> String {
        PipelineFixtures.answer([
            PipelineFixtures.action("task", "jira", quote, title: title, ["assignee": "Marta"])
        ]).text
    }

    static let good = task("Zamówię farbę do magazynu", "Farba")
    /// Two data blocks where one belongs. Its cards are of another line, so none of them may show up later.
    static let bad = task("Przygotuję grafik dyżurów", "Grafik") + "\n" + task("Przygotuję grafik dyżurów", "Plan")

    /// `answers` in their order, the last one for every later call.
    static func claude(_ answers: [String]) -> CountingProviderProcess {
        CountingProviderProcess { call, _ in
            ProviderFixtures.output(answer: answers[min(call, answers.count) - 1])
        }
    }
}

@Suite struct ActionsAskAgainTests {
    private let askedAgain = Shared(0)
    private let writer = ActionsWriter.provider(ActionsFixtureSet.actionsSelection)

    private func detector(
        _ process: CountingProviderProcess, transport: any HTTPTransport = LoopbackTransport(),
        llm: ScriptedLLM? = nil, between: @escaping @Sendable () -> Void = {}
    ) -> ActionsDetector {
        var dependencies = ActionsDetector.Dependencies(
            targets: { PipelineFixtures.targets }, runner: ProviderFixtures.runner(process, gate: ProviderGate()),
            modelFile: { _ in URL(filePath: "/invented/actions.gguf") })
        dependencies.transport = transport
        dependencies.lease = LLMLease()
        if let llm { dependencies.makeRuntime = { llm } }
        dependencies.timeZone = { PipelineFixtures.warsaw }
        let askedAgain = askedAgain
        dependencies.askedAgain = {
            askedAgain.update { $0 += 1 }
            between()
        }
        return ActionsDetector(dependencies)
    }

    private var authorization: ActionsAuthorization {
        let writer = writer
        return ActionsAuthorization(writer: writer, isOn: { true }, currentWriter: { writer }, isMeetingLive: { true })
    }

    private func result(
        _ detector: ActionsDetector, _ authorization: ActionsAuthorization
    ) async -> Result<ActionsDetection, ActionsDetectionFailure> {
        await ActionsIO.detect(
            with: detector, ActionsMaterial(document: Invented.document, selfName: nil), authorization: authorization)
    }

    private func titles(_ detection: ActionsDetection) -> [String] {
        detection.actions.map(\.content.title)
    }

    @Test func anUnreadableAnswerIsAskedForOnceMoreAndNothingOfItIsKept() async throws {
        let process = Invented.claude([Invented.bad, Invented.good])

        let detection = try await result(detector(process), authorization).get()

        #expect(titles(detection) == ["Farba"])
        #expect(process.contentRuns == 2 && askedAgain.get() == 1)
    }

    /// The same text and the same model, byte for byte.
    @Test func theSecondQuestionIsTheFirstOneAgain() async throws {
        let process = Invented.claude([Invented.bad, Invented.good])

        _ = await result(detector(process), authorization)

        let specs = process.specs
        try #require(specs.count == 2)
        #expect(!specs[0].stdin.isEmpty && specs[0].stdin == specs[1].stdin)
        #expect(specs[0].arguments == specs[1].arguments)
    }

    @Test func twoUnreadableAnswersAreTheEndOfIt() async {
        // A third question would get a readable answer.
        let process = Invented.claude([Invented.bad, Invented.bad, Invented.good])

        #expect(await result(detector(process), authorization) == .failure(.unusableAnswer))
        #expect(process.contentRuns == 2)
    }

    @Test func aReadableAnswerIsAskedForOnce() async throws {
        let process = Invented.claude([Invented.good])

        let detection = try await result(detector(process), authorization).get()

        #expect(titles(detection) == ["Farba"])
        #expect(process.contentRuns == 1 && askedAgain.get() == 0)
    }

    /// What has its own message is not asked again.
    @Test(arguments: [
        ("You've hit your session limit · resets 3:45pm", ActionsDetectionFailure.writerLimitReached),
        ("Claude usage limit reached", .writerLimitReached),
        ("API Error: Unable to connect to API (ConnectionRefused)", .writerFailed),
        ("Not logged in · Please run /login", .writerFailed),
    ])
    func anErrorOfClaudeIsNotAskedAgain(text: String, failure: ActionsDetectionFailure) async {
        let process = CountingProviderProcess { _, _ in ProviderFixtures.output(answer: text, isError: true) }

        #expect(await result(detector(process), authorization) == .failure(failure))
        #expect(process.contentRuns == 1 && askedAgain.get() == 0)
    }

    @Test func anAnswerOfAnotherModelIsNotAskedAgain() async {
        let process = CountingProviderProcess { _, _ in
            ProviderFixtures.output(answer: Invented.bad, modelUsage: ["claude-opus-5-6": ["inputTokens": 1]])
        }

        #expect(await result(detector(process), authorization) == .failure(.writerModelNotAvailable))
        #expect(process.contentRuns == 1 && askedAgain.get() == 0)
    }

    enum Between: CaseIterable { case noConsent, switchedOff, quitting, meetingGone, otherNotes, cancelled }

    /// The checks of the first question stand directly before the second one.
    @Test(arguments: Between.allCases)
    func whatEndsTheJobBetweenTheQuestionsSendsNoSecondOne(_ change: Between) async {
        let happened = Shared(false)
        let writer = writer
        var authorization = ActionsAuthorization(
            writer: writer, isOn: { !(change == .switchedOff && happened.get()) },
            currentWriter: { change == .noConsent && happened.get() ? nil : writer },
            isMeetingLive: { !(change == .meetingGone && happened.get()) })
        authorization.mayStart = { !(change == .quitting && happened.get()) }
        authorization.hasSameNotes = { !(change == .otherNotes && happened.get()) }
        let process = Invented.claude([Invented.bad, Invented.good])
        let detector = detector(process) {
            happened.update { $0 = true }
            if change == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let asked = authorization

        let failure = await Task { await result(detector, asked) }.value

        #expect(failure == .failure(change == .cancelled ? .cancelled : .notAuthorized))
        #expect(process.contentRuns == 1 && askedAgain.get() == 1)
    }

    /// The token limit ended it: the same question would be cut again.
    @Test func aCutAnswerIsNotAskedAgain() async {
        let llm = ScriptedLLM { _, _, _ in .init(text: "{\"actions\":[", stoppedByTokenLimit: true) }
        let authorization = ActionsAuthorization(
            writer: .localModel(LLMModelCatalog.actionsModel), isOn: { true },
            currentWriter: { .localModel(LLMModelCatalog.actionsModel) }, isMeetingLive: { true })

        let failure = await result(detector(CountingProviderProcess(), llm: llm), authorization)

        #expect(failure == .failure(.unusableAnswer))
        #expect(llm.calls.count == 1 && askedAgain.get() == 0)
    }

    @Test func theModelOnThisMacIsAskedAgainTheSameWay() async throws {
        let llm = ScriptedLLM { call, _, _ in .done(call == 1 ? Invented.bad : Invented.good) }
        let writer = ActionsWriter.localModel(LLMModelCatalog.actionsModel)
        let authorization = ActionsAuthorization(
            writer: writer, isOn: { true }, currentWriter: { writer }, isMeetingLive: { true })

        let detection = try await result(detector(CountingProviderProcess(), llm: llm), authorization).get()

        #expect(titles(detection) == ["Farba"])
        try #require(llm.calls.count == 2)
        #expect(llm.calls[0] == llm.calls[1])
    }

    /// The user's own server: the model of the first question, also when the server lists another one by then, and
    /// where it runs asked again before the transcript goes.
    @Test func theServerIsAskedAgainForTheSameModel() async throws {
        let server = TwoAnswers()
        let writer = ActionsWriter.server(TwoAnswers.url)
        let authorization = ActionsAuthorization(
            writer: writer, isOn: { true }, currentWriter: { writer }, isMeetingLive: { true })
        let detector = detector(CountingProviderProcess(), transport: server) {
            server.models.update { $0 = ["invented-30b", "invented-9b"] }
        }

        let detection = try await result(detector, authorization).get()

        #expect(titles(detection) == ["Farba"] && detection.servedModel == "invented-9b")
        #expect(
            server.paths.get() == [
                "/v1/models", "/api/tags", "/api/tags", "/v1/chat/completions", "/api/tags", "/v1/chat/completions",
            ])
        // The order of the keys of a body is the encoder's; the model and the text are what is compared.
        let bodies = try server.bodies.get().map { data -> NSDictionary in
            try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
        }
        try #require(bodies.count == 2)
        #expect(bodies[0] == bodies[1])
    }

    private final class TwoAnswers: HTTPTransport {
        static let url = URL(string: "http://127.0.0.1:8080") ?? URL(filePath: "/")

        let paths = Shared<[String]>([])
        let bodies = Shared<[Data]>([])
        let models = Shared(["invented-9b"])

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            paths.update { $0.append(request.url?.path ?? "") }
            let names = models.get()
            let object: [String: Any]
            if request.url?.path == "/api/tags" {
                object = ["models": names.map { ["name": $0, "size": 1_000, "digest": "invented"] as [String: Any] }]
            } else if request.httpMethod == "GET" {
                object = ["data": names.map { ["id": $0] }]
            } else {
                bodies.update { $0.append(request.httpBody ?? Data()) }
                let content = bodies.get().count == 1 ? Invented.bad : Invented.good
                object = ["choices": [["message": ["content": content], "finish_reason": "stop"]]]
            }
            let response = HTTPURLResponse(
                url: request.url ?? Self.url, statusCode: 200, httpVersion: nil, headerFields: nil)
            return (try JSONSerialization.data(withJSONObject: object), response ?? HTTPURLResponse())
        }
    }
}

/// The same inside `ActionsService`: what the meeting says, and what "Try Again" does.
@MainActor
@Suite struct ActionsAskAgainServiceTests {
    private static let good = PipelineFixtures.answer([
        PipelineFixtures.action(
            "task", "jira", ActionsFixtureSet.sentence, speaker: ActionsFixtureSet.speaker, title: "Offer",
            ["assignee": ActionsFixtureSet.speaker])
    ]).text
    private static let bad = good + "\n" + good

    private func rig(
        _ process: CountingProviderProcess, between: @escaping @Sendable () -> Void = {}
    ) throws -> ActionsRig {
        var dependencies = ActionsDetector.Dependencies(
            targets: { PipelineFixtures.targets }, runner: ProviderFixtures.runner(process, gate: ProviderGate()),
            modelFile: { _ in nil })
        dependencies.askedAgain = between
        let detector = ActionsDetector(dependencies)
        return try ActionsRig { $0.detector = detector }
    }

    private func search(_ rig: ActionsRig) async throws -> Int64 {
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        return id
    }

    @Test func aSecondReadableAnswerIsTheResult() async throws {
        let process = Invented.claude([Self.bad, Self.good])
        let rig = try rig(process)

        let id = try await search(rig)

        #expect(try rig.status(id) == .ok)
        #expect(try rig.actions(id).count == 1)
        #expect(process.contentRuns == 2)
    }

    /// Never "no actions"; "Try Again" is a new search, with its own two questions.
    @Test func twoUnreadableAnswersFailAndTryAgainAsksAnew() async throws {
        let process = Invented.claude([Self.bad, Self.bad, Self.bad, Self.good])
        let rig = try rig(process)

        let id = try await search(rig)

        #expect(try rig.status(id) == .failed)
        #expect(try rig.service.board.status(of: rig.uuid(id)) == .failed)
        #expect(try rig.actions(id).isEmpty)
        #expect(process.contentRuns == 2)

        #expect(await rig.service.retry(id))
        await rig.settle()

        #expect(try rig.status(id) == .ok)
        #expect(try rig.actions(id).count == 1)
        #expect(process.contentRuns == 4)
    }

    /// Notes written again between the two questions: the old transcript does not go a second time.
    @Test func otherNotesBetweenTheQuestionsSendNoSecondOne() async throws {
        let process = Invented.claude([Self.bad, Self.good])
        let store = Shared<MeetingsStore?>(nil)
        let meeting = Shared<Int64>(0)
        let rig = try rig(process) {
            _ = try? store.get()?.beginNotes(meeting.get())
        }
        let opened = rig.store
        store.update { $0 = opened }
        await rig.service.start()
        let id = try await rig.meeting()
        meeting.update { $0 = id }

        rig.notesStored(id)
        await rig.settle()

        #expect(process.contentRuns == 1)
        #expect(try rig.status(id) == ActionsStatus.none)
    }
}
