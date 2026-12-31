import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

private let serverText = "http://127.0.0.1:11434"
private let serverURL = URL(string: serverText) ?? URL(filePath: "/")

/// An invented server that answers like Ollama: the models it lists, where each one runs, and the answer.
final class TaggedServer: HTTPTransport {
    enum Place: Sendable {
        /// A file on this Mac.
        case here
        /// The server says it runs elsewhere.
        case elsewhere
        /// The server says nothing of it.
        case unsaid
    }

    struct Model: Sendable {
        var name: String
        var place: Place

        static func here(_ name: String) -> Model { Model(name: name, place: .here) }
        static func elsewhere(_ name: String) -> Model { Model(name: name, place: .elsewhere) }
        static func unsaid(_ name: String) -> Model { Model(name: name, place: .unsaid) }
    }

    let models: Shared<[Model]>
    /// What `/api/tags` answers from the n-th question on, when it differs from `models`.
    let tagsChange = Shared<(after: Int, models: [Model])?>(nil)
    let paths = Shared<[String]>([])
    let bodies = Shared<[Data]>([])
    let isDown = Shared(false)
    private let tagsAsked = Shared(0)

    init(_ models: [Model]) {
        self.models = Shared(models)
    }

    var chats: Int { paths.get().count { $0 == "/v1/chat/completions" } }

    /// The models the chat requests named.
    var asked: [String] {
        bodies.get().compactMap {
            (try? JSONSerialization.jsonObject(with: $0) as? [String: Any])?["model"] as? String
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path ?? ""
        paths.update { $0.append(path) }
        guard !isDown.get() else { throw URLError(.cannotConnectToHost) }
        let object: [String: Any]
        switch path {
        case "/v1/models":
            object = ["data": models.get().map { ["id": $0.name] }]
        case "/api/tags":
            tagsAsked.update { $0 += 1 }
            let listed = tagsChange.get().map { tagsAsked.get() > $0.after ? $0.models : models.get() } ?? models.get()
            object = [
                "models": listed.compactMap { model -> [String: Any]? in
                    switch model.place {
                    case .here: ["name": model.name, "size": 1_000, "digest": "invented"]
                    case .elsewhere: ["name": model.name, "remote_host": "https://elsewhere.example"]
                    case .unsaid: nil
                    }
                }
            ]
        default:
            bodies.update { $0.append(request.httpBody ?? Data()) }
            let content = PipelineFixtures.answer([
                PipelineFixtures.action(
                    "mail", "google", "wyślę Tomkowi ofertę", title: "Oferta", ["to": ["Tomek"]])
            ]).text
            object = ["choices": [["message": ["content": content], "finish_reason": "stop"]]]
        }
        let response = HTTPURLResponse(
            url: request.url ?? serverURL, statusCode: 200, httpVersion: nil, headerFields: nil)
        return (try JSONSerialization.data(withJSONObject: object), response ?? HTTPURLResponse())
    }
}

private let material = ActionsMaterial(
    document: PipelineFixtures.document([(PipelineFixtures.marta, "Tak, wyślę Tomkowi ofertę.")]), selfName: nil)

private func detector(_ server: TaggedServer) -> ActionsDetector {
    var dependencies = ActionsDetector.Dependencies(
        targets: { PipelineFixtures.targets },
        runner: ProviderFixtures.runner(CountingProviderProcess(), gate: ProviderGate()), modelFile: { _ in nil })
    dependencies.transport = server
    dependencies.timeZone = { PipelineFixtures.warsaw }
    return ActionsDetector(dependencies)
}

private func failure(_ server: TaggedServer, writer: ActionsWriter) async -> ActionsDetectionFailure? {
    let authorization = ActionsAuthorization(
        writer: writer, isOn: { true }, currentWriter: { writer }, isMeetingLive: { true })
    do throws(ActionsDetectionFailure) {
        _ = try await detector(server).detect(material, authorization: authorization)
        return nil
    } catch {
        return error
    }
}

/// The model of "My server": Lintel takes one by itself only when it is the only one and a file on this Mac.
@Suite struct ActionsServerModelDetectionTests {
    @Test(arguments: [TaggedServer.Model.elsewhere("invented-9b"), .unsaid("invented-9b"), .here("invented:cloud")])
    func theOnlyModelIsNotTakenUnlessItIsOnThisMac(model: TaggedServer.Model) async {
        let server = TaggedServer([model])
        #expect(await failure(server, writer: .server(serverURL)) == .writerMissing)
        #expect(server.chats == 0)
    }

    @Test func theOnlyModelOnThisMacIsTakenByItself() async {
        let server = TaggedServer([.here("invented-9b"), .here("invented-embed")])
        #expect(await failure(server, writer: .server(serverURL)) == nil)
        #expect(server.asked == ["invented-9b"])
    }

    @Test func twoModelsAndNoChoiceAskNothing() async {
        let server = TaggedServer([.here("invented-9b"), .here("invented-27b")])
        #expect(await failure(server, writer: .server(serverURL)) == .writerMissing)
        #expect(server.chats == 0)
    }

    @Test func theChosenModelIsTheOneAsked() async {
        let server = TaggedServer([.here("invented-9b"), .here("invented-27b")])
        let writer = ActionsWriter.server(serverURL, model: ActionsServerModel(name: "invented-27b"))
        #expect(await failure(server, writer: writer) == nil)
        #expect(server.asked == ["invented-27b"])
    }

    /// Never another one, also when what is left could be taken without a choice.
    @Test func aChosenModelThatLeftTheServerIsNotReplaced() async {
        let server = TaggedServer([.here("invented-9b")])
        let writer = ActionsWriter.server(serverURL, model: ActionsServerModel(name: "invented-27b"))
        #expect(await failure(server, writer: writer) == .writerMissing)
        #expect(server.chats == 0)
    }

    @Test(arguments: [TaggedServer.Model.elsewhere("invented-9b"), .unsaid("invented-9b")])
    func aModelOffThisMacIsAskedOnlyWhenTheUserSawThatItLeaves(model: TaggedServer.Model) async {
        let server = TaggedServer([model])
        let unseen = ActionsServerModel(name: model.name)
        #expect(await failure(server, writer: .server(serverURL, model: unseen)) == .writerMissing)
        #expect(server.chats == 0)

        let seen = ActionsServerModel(name: model.name, mayLeaveMac: true)
        #expect(await failure(server, writer: .server(serverURL, model: seen)) == nil)
        #expect(server.asked == [model.name])
    }

    /// Where the model runs is asked again directly before the transcript goes.
    @Test(arguments: [nil, ActionsServerModel(name: "invented-9b")])
    func aModelThatLeftThisMacBeforeTheSendGetsNothing(chosen: ActionsServerModel?) async {
        let server = TaggedServer([.here("invented-9b")])
        server.tagsChange.update { $0 = (after: 1, models: [.elsewhere("invented-9b")]) }
        #expect(await failure(server, writer: .server(serverURL, model: chosen)) == .writerMissing)
        #expect(server.paths.get().count { $0 == "/api/tags" } == 2)
        #expect(server.chats == 0)
    }

    @Test func aServerThatDoesNotAnswerIsSaidToBeSilent() async {
        let server = TaggedServer([.here("invented-9b")])
        server.isDown.update { $0 = true }
        #expect(await failure(server, writer: .server(serverURL)) == .serverSilent)
        #expect(server.chats == 0)
    }
}

/// The API of the screen that chooses the model (`ActionsServerModelPicker`) and the meetings that wait for it.
@MainActor @Suite struct ActionsServerModelChoiceTests {
    private func rig(_ server: TaggedServer) throws -> ActionsRig {
        let real = detector(server)
        let rig = try ActionsRig(
            FakeDetector { material, authorization throws(ActionsDetectionFailure) in
                try await real.detect(material, authorization: authorization)
            })
        #expect(rig.settings.setActionsServerURL(serverText))
        rig.settings.setActionsWriterChoice(.server)
        return rig
    }

    private func picker(_ rig: ActionsRig, _ server: TaggedServer) -> ActionsServerModelPicker {
        ActionsServerModelPicker(
            settings: rig.settings, transport: server,
            changed: { [service = rig.service] in await service.writerChanged() })
    }

    private func meeting(_ rig: ActionsRig) async throws -> Int64 {
        await rig.service.start()
        let id = try await rig.meeting(provider: nil)
        rig.service.notesStored(id, origin: .builtIn)
        await rig.settle()
        return id
    }

    @Test func twoModelsWaitForTheChoiceAndRunWithIt() async throws {
        let server = TaggedServer([.here("invented-9b"), .here("invented-27b")])
        let rig = try rig(server)
        let id = try await meeting(rig)
        #expect(try rig.status(id) == .needsWriter)
        #expect(server.chats == 0)
        let picker = picker(rig, server)
        let offers = [
            ActionsServerOffer(name: "invented-9b", locality: .onThisMac),
            ActionsServerOffer(name: "invented-27b", locality: .onThisMac),
        ]
        #expect(await picker.listing() == .models(offers, use: nil))

        #expect(await picker.choose("invented-27b", shownThatItMayLeaveMac: false))
        await rig.settle()
        #expect(server.asked == ["invented-27b"])
        #expect(try rig.status(id) != .needsWriter)
        #expect(await picker.listing() == .models(offers, use: "invented-27b"))
    }

    /// The chosen model is gone: the user is asked again, and no other one is taken.
    @Test func aModelThatLeftTheServerAsksForAChoiceAgain() async throws {
        let server = TaggedServer([.here("invented-9b"), .here("invented-27b")])
        let rig = try rig(server)
        #expect(await picker(rig, server).choose("invented-27b", shownThatItMayLeaveMac: false))
        server.models.update { $0 = [.here("invented-9b")] }
        let id = try await meeting(rig)
        #expect(try rig.status(id) == .needsWriter)
        #expect(server.chats == 0)
        #expect(
            await picker(rig, server).listing()
                == .models([ActionsServerOffer(name: "invented-9b", locality: .onThisMac)], use: nil))
    }

    @Test func onlyAListedModelIsStoredAndOneThatLeavesOnlyWhenShown() async throws {
        let server = TaggedServer([.here("invented-9b"), .elsewhere("invented-27b")])
        let rig = try rig(server)
        let picker = picker(rig, server)
        #expect(await !picker.choose("invented-3b", shownThatItMayLeaveMac: true))
        #expect(await !picker.choose("invented-27b", shownThatItMayLeaveMac: false))
        #expect(rig.settings.actionsServerModel == nil)

        #expect(await picker.choose("invented-27b", shownThatItMayLeaveMac: true))
        #expect(rig.settings.actionsServerModel == ActionsServerModel(name: "invented-27b", mayLeaveMac: true))
        // The consent belongs to that choice alone.
        #expect(await picker.choose("invented-9b", shownThatItMayLeaveMac: true))
        #expect(rig.settings.actionsServerModel == ActionsServerModel(name: "invented-9b"))
    }

    @Test func anotherAddressAndEraseDataForgetTheModel() async throws {
        let server = TaggedServer([.elsewhere("invented-9b")])
        let rig = try rig(server)
        let chosen = ActionsServerModel(name: "invented-9b", mayLeaveMac: true)
        rig.settings.setActionsServerModel(chosen)
        #expect(rig.settings.setActionsServerURL(serverText))
        #expect(rig.settings.actionsServerModel == chosen)
        #expect(!rig.settings.setActionsServerURL("http://192.168.1.5:8080"))
        #expect(rig.settings.actionsServerModel == chosen)
        #expect(rig.settings.setActionsServerURL("http://127.0.0.1:1234"))
        #expect(rig.settings.actionsServerModel == nil)

        rig.settings.setActionsServerModel(chosen)
        #expect(rig.settings.setActionsServerURL(""))
        #expect(rig.settings.actionsServerModel == nil)

        rig.settings.setActionsServerModel(chosen)
        rig.settings.clearActionsWriter()
        #expect(rig.harness.context.settings.string("actionsServerModel") == nil)
        #expect(!rig.harness.context.settings.bool("actionsServerModelMayLeaveMac", default: false))
    }

    @Test func noAddressAndNoAnswerAreSaid() async throws {
        let server = TaggedServer([.here("invented-9b")])
        let rig = try rig(server)
        server.isDown.update { $0 = true }
        #expect(await picker(rig, server).listing() == .noAnswer)
        #expect(await !picker(rig, server).choose("invented-9b", shownThatItMayLeaveMac: false))
        #expect(rig.settings.setActionsServerURL(""))
        #expect(await picker(rig, server).listing() == .noAddress)
    }
}
