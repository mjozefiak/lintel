import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

private let model = LLMModelCatalog.actionsModel
private let modelFile = URL(filePath: "/invented/actions.gguf")
private let serverText = "http://127.0.0.1:8080"
private let serverURL = URL(string: serverText) ?? URL(filePath: "/")

/// Spec `2026-12-09-post-meeting-actions`, step 1.6: the queue executes the decision of `ActionsWriterPolicy`.
@MainActor @Suite struct ActionsWriterWiringTests {
    /// A rig for notes written on this Mac, with the model's file appearing when `downloaded` says so.
    private struct Local {
        let rig: ActionsRig
        let downloaded: Shared<Bool>
        let clock = LintelTestSupport.TestClock()
        let writers: Shared<[ActionsWriter]>
        let release = LintelTestSupport.Latch()

        @MainActor init(
            downloaded isThere: Bool = false, memory: UInt64 = 64 << 30, held: Bool = false,
            settings: [String: SettingValue] = [:],
            answer: @escaping @Sendable () throws(ActionsDetectionFailure) -> String? = { nil }
        ) throws {
            let downloaded = Shared(isThere)
            let writers = Shared<[ActionsWriter]>([])
            self.downloaded = downloaded
            self.writers = writers
            let release = release
            let detector = FakeDetector { material, authorization throws(ActionsDetectionFailure) in
                writers.update { $0.append(authorization.writer) }
                if held { guard await release.wait() else { throw ActionsDetectionFailure.cancelled } }
                var detection = ActionsFixtureSet.detection(for: material)
                detection.servedModel = try answer()
                return detection
            }
            let clock = clock
            rig = try ActionsRig(detector, settings: settings, memory: memory) {
                $0.modelFile = { _ in downloaded.get() ? modelFile : nil }
                $0.sleep = clock.sleeper
            }
        }

        /// A meeting with notes by the built-in model, handed to the service and settled.
        @MainActor func notes() async throws -> Int64 {
            await rig.service.start()
            let id = try await rig.meeting(provider: nil)
            rig.service.notesStored(id, origin: .builtIn)
            await rig.settle()
            return id
        }

        /// One look of the watch for a writer.
        @MainActor func tick() async {
            await clock.waitForSleepers(1)
            clock.advance(by: .seconds(15))
            await clock.waitForSleepers(1)
            await rig.settle()
        }

        @MainActor func board(_ id: Int64) throws -> ActionDetectionStatus {
            rig.service.board.status(of: try rig.uuid(id))
        }

        @MainActor func mark(_ id: Int64) throws -> String? {
            try rig.store.read {
                try String.fetchOne($0, sql: "SELECT actions_writer FROM meeting WHERE id = ?", arguments: [id])
            }
        }
    }

    @Test func noWriterAtTheStartOfAJobLeavesTheMeetingWaiting() async throws {
        let local = try Local()
        let id = try await local.notes()
        #expect(try local.rig.status(id) == .needsWriter)
        #expect(try local.board(id) == .needsWriter(asked: false))
        #expect(local.writers.get().isEmpty)
        #expect(try local.mark(id) == nil)
        #expect(local.rig.service.waitingMeetings == [id])
    }

    /// The file is there and the Mac is too small for it: still no writer, and no other model.
    @Test func aMacWithoutTheMemoryNeverRunsTheLocalModel() async throws {
        let local = try Local(downloaded: true, memory: 16 << 30)
        let id = try await local.notes()
        #expect(try local.rig.status(id) == .needsWriter)
        #expect(local.writers.get().isEmpty)
    }

    /// Without the choice the file runs nothing (decision of 2026-12-29).
    @Test func aDownloadedModelWaitsForTheChoice() async throws {
        let local = try Local(downloaded: true)
        let id = try await local.notes()
        #expect(local.writers.get().isEmpty)
        #expect(try local.rig.status(id) == .needsWriter)
    }

    @Test func theChosenModelWrites() async throws {
        let local = try Local(downloaded: true, settings: ["plugins.meetings.actionsWriter": .string("thisMac")])
        let id = try await local.notes()
        #expect(local.writers.get() == [.localModel(model)])
        #expect(try local.rig.status(id) == .ok)
        #expect(try local.mark(id) == "thisMac:\(model.id)")
    }

    @Test func aWaitingMeetingRunsOnceTheModelIsOnTheMac() async throws {
        let local = try Local(settings: ["plugins.meetings.actionsWriter": .string("thisMac")])
        let id = try await local.notes()
        await local.tick()
        #expect(local.writers.get().isEmpty)
        #expect(try local.rig.status(id) == .needsWriter)
        local.downloaded.update { $0 = true }
        await local.tick()
        await local.rig.settle()
        #expect(local.writers.get() == [.localModel(model)])
        #expect(try local.rig.status(id) == .ok)
        #expect(local.rig.service.waitingMeetings.isEmpty)
    }

    @Test func choosingClaudeReleasesAWaitingMeetingAtOnce() async throws {
        let local = try Local()
        let id = try await local.notes()
        local.rig.settings.setActionsWriterChoice(.claude)
        await local.rig.service.writerChanged()
        await local.rig.settle()
        let claude = ActionsFixtureSet.actionsSelection
        #expect(local.writers.get() == [.provider(claude)])
        #expect(try local.mark(id) == ActionsFixtureSet.actionsMark)
    }

    /// Owner's decision of 2026-12-23: Claude or the user's server, once chosen, also wins over a ready model here.
    @Test(arguments: [ActionsWriterPolicy.UserChoice.claude, .server])
    func theUsersChoiceWinsOverADownloadedModel(choice: ActionsWriterPolicy.UserChoice) async throws {
        let local = try Local(downloaded: true)
        #expect(local.rig.settings.setActionsServerURL(serverText))
        local.rig.settings.setActionsWriterChoice(choice)
        _ = try await local.notes()
        let claude = ActionsFixtureSet.actionsSelection
        #expect(local.writers.get() == [choice == .claude ? .provider(claude) : .server(serverURL)])
    }

    /// The notes by Claude do not take the actions away from the writer chosen for them.
    @Test(arguments: [ActionsWriterPolicy.UserChoice.server, .thisMac])
    func theUsersChoiceWinsOverTheNotesByClaude(choice: ActionsWriterPolicy.UserChoice) async throws {
        let local = try Local(downloaded: true)
        #expect(local.rig.settings.setActionsServerURL(serverText))
        local.rig.settings.setActionsWriterChoice(choice)
        await local.rig.service.start()
        let id = try await local.rig.meeting()
        local.rig.notesStored(id)
        await local.rig.settle()
        #expect(local.writers.get() == [choice == .server ? .server(serverURL) : .localModel(model)])
        #expect(try local.rig.status(id) == .ok)
    }

    /// A choice made while the job of notes by Claude runs: it runs again with the chosen writer.
    @Test func aChoiceMadeWhileClaudeLooksMovesTheMeetingToIt() async throws {
        let local = try Local(downloaded: true, held: true, settings: ProviderFixtures.chosen)
        await local.rig.service.start()
        let id = try await local.rig.meeting()
        local.rig.notesStored(id)
        await local.rig.detector.started.wait(atLeast: 1)
        local.rig.settings.setActionsWriterChoice(.thisMac)
        await local.rig.service.writerChanged()
        await local.rig.detector.started.wait(atLeast: 2)
        local.release.open()
        await local.rig.settle()
        #expect(local.writers.get() == [.provider(ActionsFixtureSet.actionsSelection), .localModel(model)])
        #expect(try local.mark(id) == "thisMac:\(model.id)")
        #expect(try local.rig.actions(id).count == 1)
    }

    @Test func theModelTheServerAnsweredWithIsStored() async throws {
        let local = try Local(answer: { "invented-9b" })
        #expect(local.rig.settings.setActionsServerURL(serverText))
        local.rig.settings.setActionsWriterChoice(.server)
        let id = try await local.notes()
        #expect(try local.mark(id) == "server:invented-9b")
    }

    @Test(arguments: [
        "http://192.168.1.5:8080", "https://example.com", "http://127.0.0.1.example.com", "http://[2001:db8::1]:80",
    ])
    func anAddressOffThisMacIsRefused(address: String) async throws {
        let local = try Local()
        #expect(!local.rig.settings.setActionsServerURL(address))
        #expect(local.rig.harness.context.settings.string("actionsServerURL") == nil)
        // Also when it got into the file by hand.
        local.rig.harness.context.settings.set(address, for: "actionsServerURL")
        #expect(local.rig.settings.actionsServerURL == nil)
        local.rig.settings.setActionsWriterChoice(.server)
        let id = try await local.notes()
        #expect(try local.rig.status(id) == .needsWriter)
        #expect(local.writers.get().isEmpty)
    }

    @Test func notNowIsShownOnEveryWaitingMeeting() async throws {
        let local = try Local()
        let id = try await local.notes()
        local.rig.settings.setActionsWriterAsked()
        await local.rig.service.writerChanged()
        #expect(try local.board(id) == .needsWriter(asked: true))
    }

    @Test func aChangeOfTheWriterWhileAJobRunsRunsItAgainWithTheNewOne() async throws {
        let local = try Local(
            downloaded: true, held: true, settings: ["plugins.meetings.actionsWriter": .string("thisMac")])
        await local.rig.service.start()
        let id = try await local.rig.meeting(provider: nil)
        local.rig.service.notesStored(id, origin: .builtIn)
        await local.rig.detector.started.wait(atLeast: 1)
        local.rig.settings.setActionsWriterChoice(.claude)
        await local.rig.service.writerChanged()
        await local.rig.detector.started.wait(atLeast: 2)
        local.release.open()
        await local.rig.settle()
        let claude = ActionsFixtureSet.actionsSelection
        #expect(local.writers.get() == [.localModel(model), .provider(claude)])
        #expect(try local.mark(id) == ActionsFixtureSet.actionsMark)
        #expect(try local.rig.actions(id).count == 1)
    }

    /// The detector found no writer (several models on the server): the meeting waits, and the same settings are not
    /// tried every 15 s.
    @Test func aServerWithNoOneModelIsNotAskedAgainByItself() async throws {
        let local = try Local(answer: { () throws(ActionsDetectionFailure) in throw .writerMissing })
        #expect(local.rig.settings.setActionsServerURL(serverText))
        local.rig.settings.setActionsWriterChoice(.server)
        let id = try await local.notes()
        #expect(try local.rig.status(id) == .needsWriter)
        await local.tick()
        await local.tick()
        #expect(local.writers.get().count == 1)
        await local.rig.service.writerChanged()
        await local.rig.settle()
        #expect(local.writers.get().count == 2)
    }

    @Test func nothingWaitsOnceTheActionsAreOff() async throws {
        let local = try Local()
        _ = try await local.notes()
        local.rig.harness.context.settings.set(false, for: "actionsEnabled")
        local.downloaded.update { $0 = true }
        await local.clock.waitForSleepers(1)
        local.clock.advance(by: .seconds(15))
        await pollUntil("the watch to end") { local.rig.service.waitingMeetings.isEmpty }
        await local.rig.settle()
        #expect(local.writers.get().isEmpty)
    }

    /// Erase Data takes the consent with it: a job that waited in the queue sends nothing, and neither does a new
    /// meeting.
    @Test func afterEraseDataNeitherAQueuedNorANewMeetingIsSent() async throws {
        let local = try Local(held: true)
        local.rig.settings.setActionsWriterChoice(.claude)
        await local.rig.service.start()
        let running = try await local.rig.meeting(provider: nil)
        local.rig.service.notesStored(running, origin: .builtIn)
        await local.rig.detector.started.wait(atLeast: 1)
        let queued = try await local.rig.meeting(provider: nil)
        local.rig.service.notesStored(queued, origin: .builtIn)
        local.rig.settings.clearActionsWriter()
        local.release.open()
        await local.rig.settle()
        let later = try await local.rig.meeting(provider: nil)
        local.rig.service.notesStored(later, origin: .builtIn)
        await local.rig.settle()
        #expect(local.writers.get().count == 1)
        #expect(try local.rig.status(queued) != .ok)
        #expect(try local.rig.status(later) == .needsWriter)
    }

    /// "The library cannot say" is not "the meeting is gone": it is looked at again.
    @Test func aReadThatFailsKeepsTheMeetingWaiting() async throws {
        let local = try Local(settings: ["plugins.meetings.actionsWriter": .string("thisMac")])
        let id = try await local.notes()
        func rename(_ from: String, to: String) throws {
            try local.rig.store.write { try $0.execute(sql: "ALTER TABLE meeting RENAME COLUMN \(from) TO \(to)") }
        }
        try rename("notes_provider", to: "notes_provider_away")
        local.downloaded.update { $0 = true }
        await local.tick()
        #expect(local.writers.get().isEmpty)
        #expect(local.rig.service.waitingMeetings == [id])
        try rename("notes_provider_away", to: "notes_provider")
        await local.tick()
        #expect(local.writers.get() == [.localModel(model)])
    }

    // MARK: After a restart

    /// The meeting ended that long before the rig's clock.
    private func ended(_ local: Local, _ id: Int64, secondsAgo: Double) throws {
        try local.rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [1_800_000_000 - secondsAgo, id])
        }
    }

    /// Spec, "Trigger": a meeting that waited for a writer runs after a restart once one is named, and once.
    @Test func aMeetingThatWaitedRunsAfterARestartOnceAWriterIsNamed() async throws {
        let local = try Local()
        let id = try await local.notes()
        await local.rig.service.shutDown()
        try ended(local, id, secondsAgo: 23 * 3600)
        await local.rig.service.start()
        #expect(local.rig.service.waitingMeetings == [id])
        #expect(local.writers.get().isEmpty)
        local.rig.settings.setActionsWriterChoice(.claude)
        async let first: Void = local.rig.service.writerChanged()
        async let second: Void = local.rig.service.writerChanged()
        _ = await (first, second)
        await local.rig.settle()
        await local.rig.service.writerChanged()
        await local.rig.settle()
        #expect(local.writers.get().count == 1)
        #expect(try local.rig.status(id) == .ok)
    }

    enum LeftAlone: CaseIterable {
        case old, trashed, staleNotes, lookedAt
    }

    @Test(arguments: LeftAlone.allCases)
    func aRestartTakesUpNothingElse(left: LeftAlone) async throws {
        let local = try Local()
        let id = try await local.notes()
        await local.rig.service.shutDown()
        try ended(local, id, secondsAgo: left == .old ? 25 * 3600 : 3600)
        switch left {
        case .old: break
        case .trashed:
            _ = try local.rig.store.trash(uuid: local.rig.uuid(id), at: Date(timeIntervalSince1970: 1_800_000_000))
        case .staleNotes:
            try local.rig.store.write { try $0.execute(sql: "UPDATE meeting SET notes_status = 'stale'") }
        case .lookedAt:
            try local.rig.store.write { try $0.execute(sql: "UPDATE meeting SET actions_status = 'empty'") }
        }
        await local.rig.service.start()
        #expect(local.rig.service.waitingMeetings.isEmpty)
        local.rig.settings.setActionsWriterChoice(.claude)
        await local.rig.service.writerChanged()
        await local.rig.settle()
        #expect(local.writers.get().isEmpty)
    }

    // MARK: Older meetings and the model on this Mac

    /// A meeting that waited before this start and ended too long ago to be taken up again.
    private func older(_ local: Local) async throws -> Int64 {
        let id = try await local.notes()
        await local.rig.service.shutDown()
        try ended(local, id, secondsAgo: 72 * 3600)
        await local.rig.service.start()
        #expect(local.rig.service.waitingMeetings.isEmpty)
        return id
    }

    /// The choice alone leaves it; its tab offers the click, and two clicks are one search.
    @Test func anOlderMeetingIsSearchedOnlyAtItsClick() async throws {
        let local = try Local(downloaded: true)
        let id = try await older(local)
        local.rig.settings.setActionsWriterChoice(.thisMac)
        await local.rig.service.writerChanged()
        await local.rig.settle()
        #expect(local.writers.get().isEmpty)
        #expect(await local.rig.service.firstSearch(id) == ActionFirstSearch())
        async let one = local.rig.service.findFirstActions(id, with: nil)
        async let two = local.rig.service.findFirstActions(id, with: nil)
        let answers = try await [one, two]
        await local.rig.settle()
        #expect(answers.filter(\.self).count == 1)
        #expect(local.writers.get() == [.localModel(model)])
        #expect(try local.rig.status(id) == .ok)
        #expect(await local.rig.service.firstSearch(id) == nil)
    }

    enum NoButton: CaseIterable {
        case noModel, smallMac, notNow, noChoice, claude
    }

    /// No button that could not search, and the way of Claude is as it was.
    @Test(arguments: NoButton.allCases)
    func anOlderMeetingHasNoButtonThatCannotSearch(why: NoButton) async throws {
        let local = try Local(downloaded: why != .noModel, memory: why == .smallMac ? 16 << 30 : 64 << 30)
        let id = try await older(local)
        if why != .noChoice { local.rig.settings.setActionsWriterChoice(why == .claude ? .claude : .thisMac) }
        if why == .notNow { local.rig.settings.declineActions() }
        await local.rig.service.writerChanged()
        await local.rig.settle()
        #expect(await local.rig.service.firstSearch(id) == nil)
        #expect(try await !local.rig.service.findFirstActions(id, with: nil))
        await local.rig.settle()
        #expect(local.writers.get().isEmpty)
        #expect(await local.rig.service.searchOffer(id) == (why == .claude ? .anthropic : nil))
    }

    /// Its turn comes after another meeting: the tab says it is under way, not that somebody is to be chosen.
    @Test func aWaitingMeetingQueuedBehindAnotherIsUnderWay() async throws {
        let local = try Local(downloaded: true, held: true)
        _ = try await local.notes()
        let second = try await local.rig.meeting(provider: nil)
        local.rig.service.notesStored(second, origin: .builtIn)
        await local.rig.settle()
        local.rig.settings.setActionsWriterChoice(.thisMac)
        await local.rig.service.writerChanged()
        await local.rig.detector.started.wait(atLeast: 1)
        #expect(await local.rig.service.firstSearch(second)?.isUnderWay == true)
        #expect(try await !local.rig.service.findFirstActions(second, with: nil))
        local.release.open()
        await local.rig.settle()
        #expect(local.writers.get().count == 2)
    }

    @Test func shutDownEndsTheWatch() async throws {
        let local = try Local()
        _ = try await local.notes()
        await local.clock.waitForSleepers(1)
        await local.rig.service.shutDown()
        #expect(local.rig.service.waitingMeetings.isEmpty)
        await pollUntil("the watch to stop sleeping") { local.clock.sleeperCount == 0 }
    }
}

/// `ActionsDetector`: the writer the job names, asked directly before each request or generation.
@Suite struct ActionsDetectorTests {
    private final class Server: HTTPTransport {
        let paths = Shared<[String]>([])
        let bodies = Shared<[Data]>([])
        let models: [String]
        let finish: String
        /// An answer the token limit cut in its second action.
        var content: String {
            finish == "length" ? written.replacing("],\"withdrawals\":[]}", with: ",{\"type\":\"ma") : written
        }
        private let written: String

        init(models: [String] = ["invented-9b", "invented-embed"], finish: String = "stop", content: String? = nil) {
            self.models = models
            self.finish = finish
            written = content ?? Self.answer
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            paths.update { $0.append(request.url?.path ?? "") }
            let object: [String: Any]
            if request.url?.path == "/api/tags" {
                // Every model is a file on this Mac.
                object = ["models": models.map { ["name": $0, "size": 1_000, "digest": "invented"] as [String: Any] }]
            } else if request.httpMethod == "GET" {
                object = ["data": models.map { ["id": $0] }]
            } else {
                bodies.update { $0.append(request.httpBody ?? Data()) }
                object = ["choices": [["message": ["content": content], "finish_reason": finish]]]
            }
            let response = HTTPURLResponse(
                url: request.url ?? serverURL, statusCode: 200, httpVersion: nil, headerFields: nil)
            return (try JSONSerialization.data(withJSONObject: object), response ?? HTTPURLResponse())
        }

        static let answer = PipelineFixtures.answer([
            PipelineFixtures.action(
                "mail", "google", "wyślę Tomkowi ofertę", title: "Oferta", ["to": ["Tomek"]])
        ]).text
    }

    private let material = ActionsMaterial(
        document: PipelineFixtures.document([(PipelineFixtures.marta, "Tak, wyślę Tomkowi ofertę.")]), selfName: nil)

    private func detector(
        targets: [ActionTarget] = PipelineFixtures.targets, transport: any HTTPTransport = Server(),
        process: CountingProviderProcess = CountingProviderProcess(answer: Server.answer),
        llm: ScriptedLLM = ScriptedLLM { _, _, _ in .init(text: Server.answer, stoppedByTokenLimit: false) }
    ) -> ActionsDetector {
        var dependencies = ActionsDetector.Dependencies(
            targets: { targets }, runner: ProviderFixtures.runner(process, gate: ProviderGate()),
            modelFile: { _ in modelFile })
        dependencies.transport = transport
        dependencies.lease = LLMLease()
        dependencies.makeRuntime = { llm }
        dependencies.timeZone = { PipelineFixtures.warsaw }
        return ActionsDetector(dependencies)
    }

    /// Allows the writer for the first `questions` it is asked, then names none.
    private func authorization(_ writer: ActionsWriter, questions: Int = .max) -> ActionsAuthorization {
        let asked = Shared(0)
        return ActionsAuthorization(
            writer: writer, isOn: { true },
            currentWriter: {
                asked.update { $0 += 1 }
                return asked.get() <= questions ? writer : nil
            }, isMeetingLive: { true })
    }

    private func failure(
        _ detector: ActionsDetector, _ authorization: ActionsAuthorization
    ) async -> ActionsDetectionFailure? {
        do throws(ActionsDetectionFailure) {
            _ = try await detector.detect(material, authorization: authorization)
            return nil
        } catch {
            return error
        }
    }

    /// Quitting began while the job was under way: no writer starts, whichever it is.
    @Test func noWriterStartsOnceTheJobMayNot() async {
        let server = Server()
        let process = CountingProviderProcess(answer: Server.answer)
        let llm = ScriptedLLM { _, _, _ in .init(text: Server.answer, stoppedByTokenLimit: false) }
        let detector = detector(transport: server, process: process, llm: llm)
        let writers: [ActionsWriter] = [
            .provider(ActionsFixtureSet.selection), .localModel(LLMModelCatalog.actionsModel), .server(serverURL),
        ]
        for writer in writers {
            var stopped = authorization(writer)
            stopped.mayStart = { false }
            #expect(await failure(detector, stopped) != nil)
        }
        #expect(process.contentRuns == 0)
        #expect(llm.calls.isEmpty && !llm.isLoaded)
        #expect(server.paths.get().isEmpty)
    }

    @Test func theServerIsAskedForItsModelAndThenForTheAnswer() async throws {
        let server = Server()
        let detection = try await detector(transport: server)
            .detect(material, authorization: authorization(.server(serverURL)))
        #expect(server.paths.get() == ["/v1/models", "/api/tags", "/api/tags", "/v1/chat/completions"])
        #expect(detection.servedModel == "invented-9b" && detection.actions.count == 1)
        #expect(detection.promptVersion == ActionsPrompt.version && !detection.isPartial)
        let sent = try #require(server.bodies.get().first)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(body["model"] as? String == "invented-9b")
        #expect(body["temperature"] as? Int == 0 && body["stream"] as? Bool == false)
        #expect(body["max_tokens"] as? Int == 6000)
        #expect((body["chat_template_kwargs"] as? [String: Bool]) == ["enable_thinking": false])
    }

    /// Consent is asked before every request: a writer withdrawn after the model list sends nothing of the meeting.
    @Test(arguments: [(0, []), (1, ["/v1/models", "/api/tags", "/api/tags"])])
    func aWithdrawnServerGetsNoFurtherRequest(questions: Int, expected: [String]) async {
        let server = Server()
        let writer = ActionsWriter.server(serverURL)
        let failure = await failure(detector(transport: server), authorization(writer, questions: questions))
        #expect(failure == .notAuthorized)
        #expect(server.paths.get() == expected)
        #expect(server.bodies.get().isEmpty)
    }

    @Test(arguments: [[], ["one-a", "one-b"], ["only-embed"]])
    func aServerWithoutOneChatModelHasNoWriter(models: [String]) async {
        let server = Server(models: models)
        let failure = await failure(detector(transport: server), authorization(.server(serverURL)))
        #expect(failure == .writerMissing)
        #expect(server.bodies.get().isEmpty)
    }

    @Test func anAnswerCutByTheServerIsMarkedPartial() async throws {
        let detection = try await detector(transport: Server(finish: "length"))
            .detect(material, authorization: authorization(.server(serverURL)))
        #expect(detection.isPartial)
    }

    /// The app's transport, not a stub: an address off this Mac is refused before anything is sent.
    @Test func theLoopbackTransportRefusesAnotherAddress() async throws {
        let url = try #require(URL(string: "http://192.0.2.1:9"))
        let detector = detector(transport: LoopbackTransport())
        #expect(await failure(detector, authorization(.server(url))) == .serverSilent)
    }

    @Test func theLocalModelAnswersInOneGeneration() async throws {
        let llm = ScriptedLLM { _, _, _ in .init(text: Server.answer, stoppedByTokenLimit: false) }
        let process = CountingProviderProcess()
        let detection = try await detector(process: process, llm: llm)
            .detect(material, authorization: authorization(.localModel(model)))
        #expect(detection.actions.count == 1 && detection.servedModel == nil)
        #expect(llm.calls.map(\.maxTokens) == [6000])
        #expect(process.contentRuns == 0)
    }

    @Test func aWithdrawnLocalWriterGeneratesNothing() async {
        let llm = ScriptedLLM { _, _, _ in .init(text: Server.answer, stoppedByTokenLimit: false) }
        let failure = await failure(detector(llm: llm), authorization(.localModel(model), questions: 0))
        #expect(failure == .notAuthorized)
        #expect(llm.calls.isEmpty)
    }

    /// A name the quote says, without words that give the task: Claude's stands, another writer's is asked about.
    @Test func onlyClaudeIsBelievedByTheNameInTheQuote() async throws {
        let line = "Założę zadanie na testy wydajności, właścicielem będzie Ola."
        let answer = PipelineFixtures.answer([
            PipelineFixtures.action("task", "jira", String(line.dropLast()), title: "Testy", ["assignee": "Ola"])
        ]).text
        let material = ActionsMaterial(
            document: PipelineFixtures.document([
                (PipelineFixtures.marta, line), (PipelineFixtures.ola, "Dobrze."),
            ]), selfName: nil)
        let detector = detector(
            transport: Server(content: answer), process: CountingProviderProcess(answer: answer),
            llm: ScriptedLLM { _, _, _ in .init(text: answer, stoppedByTokenLimit: false) })
        let claude = ActionsWriter.provider(.init(provider: .claudeCode, model: "sonnet"))
        let expected: [(ActionsWriter, [String])] = [
            (claude, ["Ola"]), (.localModel(model), []), (.server(serverURL), []),
        ]
        for (writer, names) in expected {
            let detection = try await detector.detect(material, authorization: authorization(writer))
            #expect(detection.actions.map { $0.names("assignee") } == [names], "\(writer)")
        }
    }

    @Test func claudeGoesThroughTheRunnerAndIsAskedThereToo() async throws {
        let claude = ActionsWriter.provider(.init(provider: .claudeCode, model: "sonnet"))
        let process = CountingProviderProcess(answer: Server.answer)
        let server = Server()
        let detection = try await detector(transport: server, process: process)
            .detect(material, authorization: authorization(claude))
        #expect(detection.actions.count == 1 && process.contentRuns == 1)
        #expect(server.paths.get().isEmpty)

        let refused = CountingProviderProcess()
        let failure = await failure(detector(process: refused), authorization(claude, questions: 0))
        #expect(failure == .notAuthorized)
        #expect(refused.contentRuns == 0)
    }

    /// Claude, the model on this Mac and the user's server get the same system text: the one of the connected apps,
    /// with a task tracker or without one. The app's switch about own tasks is on, so with a tracker its sentences reach
    /// each of them.
    @Test(arguments: [false, true]) func everyWriterGetsThePromptOfTheConnectedApps(tracker: Bool) async throws {
        let targets = PipelineFixtures.targets.filter { tracker || $0.content != .native(.task) }
        let expected = ActionsPrompt.systemText(trackers: tracker ? [ConnectorID(rawValue: "jira")] : [])
        let server = Server()
        let process = CountingProviderProcess(answer: Server.answer)
        let llm = ScriptedLLM { _, _, _ in .init(text: Server.answer, stoppedByTokenLimit: false) }
        let detector = detector(targets: targets, transport: server, process: process, llm: llm)
        let claude = ActionsWriter.provider(.init(provider: .claudeCode, model: "sonnet"))
        for writer in [claude, .localModel(model), .server(serverURL)] {
            _ = try await detector.detect(material, authorization: authorization(writer))
        }
        let argv = try #require(process.specs.first?.arguments)
        let flag = try #require(argv.firstIndex(of: "--system-prompt"))
        #expect(argv.dropFirst(flag + 1).first == expected)
        #expect(llm.calls.first?.messages.first?.content == expected)
        let sent = try #require(server.bodies.get().first)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect((body["messages"] as? [[String: String]])?.first?["content"] == expected)
    }

    @Test func noConnectedAppAsksNoWriter() async {
        let server = Server()
        let failure = await failure(
            detector(targets: [], transport: server), authorization(.server(serverURL)))
        #expect(failure == .nothingToAsk)
        #expect(server.paths.get().isEmpty)
    }

    @Test func anAnswerThatIsNoListIsUnusable() async {
        let llm = ScriptedLLM { _, _, _ in .init(text: "no list", stoppedByTokenLimit: false) }
        #expect(await failure(detector(llm: llm), authorization(.localModel(model))) == .unusableAnswer)
    }
}
