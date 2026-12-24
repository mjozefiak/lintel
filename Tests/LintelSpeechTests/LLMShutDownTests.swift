import Foundation
import Synchronization
import Testing

@testable import LintelSpeech

/// `LLMLease.shutDown()`, the app's quit: whatever the model is doing, none stays in memory and none comes back.
@Suite struct LLMShutDownTests {
    let sleeper = ManualSleeper()
    let tracker = MemoryTracker()
    let lease: LLMLease
    let model = URL(filePath: "/models/llm/m.gguf")

    init() {
        let sleeper = sleeper
        lease = LLMLease(sleep: { try await sleeper.sleep($0) })
    }

    private func take(
        _ runtime: LeaseLLM, priority: LeasePriority = .interactive, file: URL? = nil
    ) async throws -> LLMHandle {
        let url = file ?? model
        return try await lease.acquire(
            key: .init(modelID: url.path, contextLength: runtime.contextLength), runtime: runtime, modelURL: url,
            priority: priority, keepWarm: { .seconds(60) })
    }

    private func ask(_ handle: LLMHandle, _ label: String) -> Task<GenerationResult, any Error> {
        Task { try await handle.generateResult(messages: [ChatMessage(role: "user", content: label)], maxTokens: 8) }
    }

    /// Starts `shutDown()` and says when it returned, so a broken one fails the test instead of hanging it.
    private func shutDown() -> (task: Task<Void, Never>, done: @Sendable () async -> Bool) {
        let done = Flag()
        let lease = lease
        let task = Task {
            await lease.shutDown()
            done.set()
        }
        return (task, { done.isSet })
    }

    /// `shutDown()` closed the lease: it cancels the loads and gives the resident model up in one step.
    private func closed() async -> Bool { await lease.residentKey == nil }

    @Test func anIdleWarmModelIsUnloaded() async throws {
        let runtime = LeaseLLM(tracker: tracker)
        await (try take(runtime)).release()
        #expect(runtime.isLoaded)

        await lease.shutDown()
        #expect(!runtime.isLoaded)
        #expect(tracker.current == 0)
        #expect(await lease.residentKey == nil)
        await until { sleeper.cancelled == 1 }
    }

    @Test func aRunningRequestIsCancelledAndItsModelUnloadedAlthoughTheLeaseIsHeld() async throws {
        let runtime = LeaseLLM(tracker: tracker)
        let handle = try await take(runtime, priority: .background)
        let running = ask(handle, "bg")
        await until { runtime.log == ["start bg"] }

        let quit = shutDown()
        await until(quit.done)
        running.cancel()
        await quit.task.value
        #expect(runtime.log == ["start bg", "cancelled bg"])
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(!runtime.isLoaded)

        // The holder knows nothing of the quit: its next request and its release are harmless.
        await #expect(throws: CancellationError.self) { try await ask(handle, "later").value }
        await handle.release()
        #expect(sleeper.durations.isEmpty)
    }

    /// Cancelling does not bring `llama_decode` back from the GPU: the model is freed only after it returned.
    @Test func theModelIsNotFreedUnderARequestThatHasNotReturned() async throws {
        let runtime = LeaseLLM(tracker: tracker)
        let gate = runtime.gateGeneration()
        let running = ask(try await take(runtime), "decode")
        await until { runtime.log == ["start decode"] }

        let quit = shutDown()
        await until { await closed() }
        await settle()
        #expect(await !quit.done())
        #expect(runtime.unloads == 0)

        gate.open()
        await quit.task.value
        _ = await running.result
        #expect(runtime.log == ["start decode", "done decode"])
        #expect(!runtime.isLoaded)
    }

    @Test func aRequestThatWaitsForItsTurnNeverStarts() async throws {
        let runtime = LeaseLLM(tracker: tracker)
        let first = try await take(runtime)
        let second = try await take(runtime)
        let running = ask(first, "bg")
        await until { runtime.log == ["start bg"] }
        let waiting = ask(second, "waiting")
        await until { lease.queued == 1 }

        let quit = shutDown()
        await until(quit.done)
        running.cancel()
        await quit.task.value
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(!runtime.log.contains("start waiting"))
        #expect(!runtime.isLoaded)
    }

    @Test func aLoadInProgressIsCancelledAndTheRequestsWaitingForItDoNotLoadAgain() async throws {
        let runtime = LeaseLLM(tracker: tracker)
        let gate = runtime.gateLoad()
        let first = Task { try await take(runtime) }
        await until { runtime.loadsStarted == 1 }
        let second = Task { try await take(runtime) }
        await until { await lease.activeLeases == 2 }

        let quit = shutDown()
        await until { await closed() }
        gate.open()
        await quit.task.value
        await #expect(throws: CancellationError.self) { try await first.value }
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(runtime.loadsStarted == 1)
        #expect(runtime.loads.isEmpty)
    }

    @Test func shutDownWaitsForALoadThatCannotBeInterruptedAndUnloadsIt() async throws {
        let runtime = LeaseLLM(tracker: tracker)
        runtime.state.withLock { $0.loadIgnoresCancellation = true }
        let gate = runtime.gateLoad()
        let pending = Task { try await take(runtime) }
        await until { runtime.loadsStarted == 1 }

        let quit = shutDown()
        await until { await closed() }
        await settle()
        #expect(await !quit.done())

        gate.open()
        await quit.task.value
        _ = try await pending.value
        #expect(runtime.loads == [model])
        #expect(!runtime.isLoaded)
    }

    /// The task of a request holds its answer: the lease drops it when the request returns.
    @Test func aFinishedRequestIsNotKept() async throws {
        let runtime = LeaseLLM(tracker: tracker)
        let gate = runtime.gateGeneration()
        let handle = try await take(runtime)
        let request = ask(handle, "x")
        await until { runtime.log == ["start x"] }
        #expect(lease.holdsRequest)

        gate.open()
        _ = try await request.value
        #expect(!lease.holdsRequest)
        await handle.release()
    }

    @Test func noNewLeaseIsGivenAfterwards() async throws {
        let runtime = LeaseLLM(tracker: tracker)
        await lease.shutDown()
        await #expect(throws: CancellationError.self) { try await take(runtime) }
        await #expect(throws: CancellationError.self) { try await take(runtime, priority: .background) }
        #expect(runtime.loadsStarted == 0)
    }

    /// Switching a plugin off and on only evicts: the lease stays usable.
    @Test func evictingAnIdleModelClosesNothing() async throws {
        let runtime = LeaseLLM(tracker: tracker)
        await (try take(runtime)).release()
        await lease.evictIdle()
        let again = try await take(runtime)
        #expect(try await ask(again, "x").value.text == "x#1")
        #expect(runtime.loads.count == 2)
        await again.release()
    }
}

private final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}
