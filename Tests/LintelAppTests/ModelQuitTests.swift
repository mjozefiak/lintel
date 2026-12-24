import Foundation
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelApp

/// The last step of quitting: the plugins stop, the language model is released, then the app replies.
@Suite struct ModelQuitTests {
    private let model = URL(filePath: "/models/llm/m.gguf")

    private func warm(_ lease: LLMLease, _ runtime: StuckLLM) async throws {
        let handle = try await lease.acquire(
            key: .init(modelID: model.path, contextLength: 4096), runtime: runtime, modelURL: model,
            priority: .interactive, keepWarm: { .seconds(300) })
        await handle.release()
    }

    @Test func theModelIsReleasedAfterThePluginsStoppedAndBeforeTheReply() async throws {
        let lease = LLMLease()
        let runtime = StuckLLM()
        runtime.unloadGate.open()
        try await warm(lease, runtime)
        var steps: [String] = []

        let released = await ModelQuit.finish(
            after: { steps.append(runtime.unloaded.isOpen ? "stop late" : "stop") }, lease: lease,
            reply: { steps.append(runtime.unloaded.isOpen ? "reply" : "reply early") })

        #expect(released)
        #expect(steps == ["stop", "reply"])
    }

    @Test func aModelStillBusyAtTheLimitDoesNotHoldTheQuit() async throws {
        let lease = LLMLease()
        let runtime = StuckLLM()
        try await warm(lease, runtime)
        let clock = TestClock()
        let replied = Latch()

        let quit = Task {
            await ModelQuit.finish(after: {}, lease: lease, clock: clock, reply: { replied.open() })
        }
        await clock.waitForSleepers(1)
        #expect(!replied.isOpen)
        clock.advance(by: ModelQuit.limit)

        #expect(await replied.wait())
        #expect(!runtime.unloaded.isOpen)
        runtime.unloadGate.open()
        #expect(await quit.value == false)
    }

    /// `applicationShouldTerminate` cannot run in a test: it must hand the reply to `ModelQuit`.
    @Test func theAppQuitsThroughThisStep() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/LintelApp/LintelMain.swift").standardized
        let source = try String(contentsOf: file, encoding: .utf8)
        #expect(
            source.contains(
                "await ModelQuit.finish(after: coordinator.stop) { sender.reply(toApplicationShouldTerminate: true) }"))
        #expect(source.components(separatedBy: "toApplicationShouldTerminate").count == 2)
    }
}

/// A model whose unload waits until the test lets it go.
private final class StuckLLM: LLMRuntime, Sendable {
    let unloadGate = Latch()
    let unloaded = Latch()

    var isLoaded: Bool { get async { false } }
    func load(modelAt url: URL) async throws {}
    func unload() async {
        await unloadGate.wait()
        unloaded.open()
    }
    func generate(messages: [ChatMessage], maxTokens: Int) async throws -> String { "" }
}
