import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import DictationPlugin
@testable import LintelSpeech

/// The scripted microphone, telling when it has delivered its audio and each time it is closed.
private final class TrackedInput: AudioInput {
    private let base = ScriptedAudioInput(seconds: 5)
    /// Holds the microphone back while it opens.
    private let opens: Gate?
    let opening = Latch()
    let started = Latch()
    let stops = CountLatch()

    init(opens: Gate? = nil) {
        self.opens = opens
    }

    func start(onLevel: @escaping @Sendable (Float) -> Void) async throws -> AsyncStream<[Float]> {
        opening.open()
        await opens?.wait()
        let stream = try await base.start(onLevel: onLevel)
        started.open()
        return stream
    }

    func stop() async {
        await base.stop()
        stops.increment()
    }
}

/// Sleep, a locked screen or another user during a dictation: the microphone closes, the words are kept, and nothing
/// is ever pasted.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct DictationInterruptionTests {
    typealias Rig = DictationControllerTests.Rig

    @MainActor private struct Setup {
        let rig: Rig
        let controller: DictationController
        let input = TrackedInput()
        /// Rung by every pill and every hand-over to the history.
        let bell = ChangeBell()

        init(_ prepare: (Rig) -> Void = { _ in }) throws {
            let rig = try Rig()
            self.rig = rig
            let input = input
            let bell = bell
            rig.makeInput = { input }
            rig.hud.onShow = { _ in bell.ring() }
            rig.hud.onHide = { bell.ring() }
            prepare(rig)
            controller = rig.controller()
        }

        var workspace: FakeWorkspace { rig.paste.workspace }
        var pasteboard: NamedPasteboard { rig.paste.pasteboard }
        var interruptedPills: [HUDState] {
            rig.hud.states.filter { if case .interrupted = $0 { true } else { false } }
        }

        /// Starts a toggle recording and waits until its audio is in.
        func record() async {
            controller.menu()
            await input.started.wait("the recording")
        }

        /// Waits until the composing is over: the gesture is idle again.
        func finished() async {
            await bell.wait("the dictation to end") { !controller.isBusy }
        }

        func comeBack() { workspace.setAway(false) }
        func goAway() { workspace.setAway(true) }
    }

    @Test func goingAwayInTheMiddleClosesTheMicrophoneAndKeepsTheTextInTheHistory() async throws {
        let engineGate = Gate()
        let setup = try Setup { $0.engine.transcribeGate = engineGate }
        defer { setup.rig.tearDown() }
        setup.pasteboard.setString("what I copied before")
        await setup.record()

        setup.goAway()
        // Before anything is transcribed (the engine is held).
        await setup.input.stops.wait(atLeast: 1, "the microphone to close")
        #expect(setup.rig.recorded.isEmpty)
        engineGate.open()
        await setup.finished()

        #expect(setup.rig.recorded.map(\.rawText) == ["segment 1"])
        #expect(setup.rig.recorded.map(\.pasteResult) == [.failed])
        #expect(setup.rig.recorded.map(\.targetBundleID) == [nil])
        #expect(setup.rig.paste.events.posts == 0)
        #expect(setup.pasteboard.string() == "what I copied before")
        // The pill waits for the user.
        #expect(setup.interruptedPills.isEmpty)
        #expect(setup.rig.claim.holder == nil)

        setup.comeBack()
        #expect(setup.rig.hud.last == .interrupted(.inHistory))
    }

    @Test func aMicrophoneStillOpeningIsToldToCloseAtOnce() async throws {
        let opens = Gate()
        let input = TrackedInput(opens: opens)
        let setup = try Setup()
        defer { setup.rig.tearDown() }
        setup.rig.makeInput = { input }
        setup.controller.menu()
        await input.opening.wait("the microphone to start opening")

        setup.goAway()
        // Not only after the opening is over.
        await input.stops.wait(atLeast: 1, "the close while opening")
        opens.open()
        await setup.finished()

        #expect(setup.rig.paste.events.posts == 0)
    }

    @Test(arguments: [true, false])
    func goingAwayWhileComposingCopiesNothingThatCouldOnlyBeCopied(historySaves: Bool) async throws {
        let engineGate = Gate()
        let setup = try Setup {
            $0.engine.transcribeGate = engineGate
            $0.historySaves = historySaves
            // With no Accessibility a paste only copies, and asks nothing on the way.
            $0.paste.permissions.states[.accessibility] = .denied
        }
        defer { setup.rig.tearDown() }
        setup.pasteboard.setString("before")
        await setup.record()
        setup.controller.menu()
        await setup.bell.wait("the composing") { setup.rig.hud.milestones.contains("finishing") }

        setup.goAway()
        engineGate.open()
        await setup.finished()

        #expect(setup.rig.paste.events.posts == 0)
        #expect(setup.rig.recorded.map(\.pasteResult) == [.failed])
        #expect(setup.pasteboard.string() == (historySaves ? "before" : "segment 1"))
        setup.comeBack()
        #expect(setup.rig.hud.last == .interrupted(historySaves ? .inHistory : .copied))
    }

    @Test func withTheHistoryOffOrBrokenTheTextIsCopiedForThisMacOnlyAndStays() async throws {
        let setup = try Setup { $0.historySaves = false }
        defer { setup.rig.tearDown() }
        setup.pasteboard.setString("what I copied before")
        await setup.record()

        setup.goAway()
        await setup.finished()

        #expect(setup.rig.recorded.count == 1, "the history is asked even when it will not take the text")
        #expect(setup.rig.paste.events.posts == 0)
        #expect(setup.pasteboard.string() == "segment 1")
        #expect(setup.pasteboard.ownWriteOptions() == [.currentHostOnly])
        #expect(setup.pasteboard.types().contains(PasteboardRepresentation.transientMarkerType))
        // Nothing is put back over it.
        #expect(!setup.rig.paste.clock.sleeps.contains(TextPaster.restoreDelay))
        setup.comeBack()
        #expect(setup.rig.hud.last == .interrupted(.copied))
    }

    @Test func goingAwayBeforeAnythingWasSaidLeavesNothingBehind() async throws {
        let setup = try Setup { $0.ranges = [] }
        defer { setup.rig.tearDown() }
        setup.pasteboard.setString("before")
        await setup.record()

        setup.goAway()
        await setup.finished()
        setup.comeBack()

        #expect(setup.rig.recorded.isEmpty)
        #expect(setup.rig.paste.events.posts == 0)
        #expect(setup.pasteboard.string() == "before")
        #expect(setup.rig.hud.milestones == ["recording", "finishing"])
        #expect(setup.rig.claim.holder == nil)
    }

    @Test func goingAwayWhileTheMicrophonePromptOrTheModelCheckIsOpenRecordsNothing() async throws {
        let setup = try Setup()
        defer { setup.rig.tearDown() }
        let workspace = setup.workspace
        setup.rig.onPackage = { workspace.setAway(true) }
        setup.controller.menu()
        await setup.finished()
        setup.comeBack()

        #expect(setup.rig.audioStarted == 0)
        #expect(setup.rig.recorded.isEmpty)
        #expect(setup.interruptedPills.isEmpty)
        #expect(setup.rig.claim.holder == nil)
    }

    @Test func goingAwayWhileTheSpeechIsTranscribedPastesNothing() async throws {
        let engineGate = Gate()
        let setup = try Setup { $0.engine.transcribeGate = engineGate }
        defer { setup.rig.tearDown() }
        await setup.record()
        setup.controller.menu()
        await setup.bell.wait("the composing") { setup.rig.hud.milestones.contains("finishing") }

        setup.goAway()
        engineGate.open()
        await setup.finished()

        #expect(setup.rig.paste.events.posts == 0)
        #expect(setup.rig.recorded.map(\.rawText) == ["segment 1"])
        #expect(setup.pasteboard.string() == nil)
        setup.comeBack()
        #expect(setup.rig.hud.last == .interrupted(.inHistory))
    }

    @Test func goingAwayWhileTheTextIsTidiedPastesNothingAndKeepsTheTidiedText() async throws {
        let tidyGate = Gate()
        let asked = Latch()
        let setup = try Setup { rig in
            rig.mode = .clean
            rig.formatter = StubFormatter { chunk, _ in
                asked.open()
                await tidyGate.wait()
                return FormatResult(text: "Clean: \(chunk)", outcome: .formatted)
            }
        }
        defer { setup.rig.tearDown() }
        await setup.record()
        setup.controller.menu()
        await asked.wait("the tidy-up")

        setup.goAway()
        tidyGate.open()
        await setup.finished()

        #expect(setup.rig.paste.events.posts == 0)
        #expect(setup.rig.recorded.map(\.formattedText) == ["Clean: segment 1"])
        #expect(setup.rig.recorded.map(\.rawText) == ["segment 1"])
        setup.comeBack()
        #expect(setup.rig.hud.last == .interrupted(.inHistory))
    }

    @Test(arguments: [true, false])
    func goingAwayWhileCommandVWaitsForTheShortcutsKeysPastesNothing(historySaves: Bool) async throws {
        let setup = try Setup { $0.historySaves = historySaves }
        defer { setup.rig.tearDown() }
        setup.pasteboard.setString("before")
        let workspace = setup.workspace
        setup.rig.paste.modifiersHeldFor = 2
        setup.rig.paste.clock.onSleep { duration in
            if duration == .milliseconds(20) { workspace.setAway(true) }
        }
        await setup.record()
        setup.controller.menu()
        await setup.finished()

        #expect(setup.rig.paste.events.posts == 0)
        #expect(setup.rig.recorded.count == 1)
        #expect(setup.pasteboard.string() == (historySaves ? "before" : "segment 1"))
        setup.comeBack()
        #expect(setup.rig.hud.last == .interrupted(historySaves ? .inHistory : .copied))
    }

    @Test func backBeforeTheComposingEndsShowsThePillThenAndStillPastesNothing() async throws {
        let engineGate = Gate()
        let setup = try Setup { $0.engine.transcribeGate = engineGate }
        defer { setup.rig.tearDown() }
        await setup.record()
        setup.goAway()
        await setup.input.stops.wait(atLeast: 1, "the microphone to close")
        setup.comeBack()
        engineGate.open()
        await setup.finished()

        #expect(setup.rig.paste.events.posts == 0)
        #expect(setup.rig.hud.last == .interrupted(.inHistory))
    }

    @Test func severalSignalsAtOnceGiveOneEntryAndOnePill() async throws {
        let engineGate = Gate()
        let setup = try Setup { $0.engine.transcribeGate = engineGate }
        defer { setup.rig.tearDown() }
        await setup.record()
        // Sleep, lock and another user, one after another.
        setup.goAway()
        setup.goAway()
        setup.goAway()
        engineGate.open()
        await setup.finished()
        setup.comeBack()
        setup.comeBack()
        setup.goAway()
        setup.comeBack()

        #expect(setup.rig.recorded.count == 1)
        #expect(setup.interruptedPills == [.interrupted(.inHistory)])
        #expect(setup.rig.paste.events.posts == 0)
        #expect(setup.rig.claim.holder == nil)
        #expect(setup.rig.escapeReleases == 1)
    }

    @Test func theNextDictationAfterAnInterruptedOneIsPastedAsUsual() async throws {
        let setup = try Setup()
        defer { setup.rig.tearDown() }
        await setup.record()
        setup.goAway()
        await setup.finished()
        setup.comeBack()

        setup.rig.makeInput = nil
        setup.controller.menu()
        await setup.bell.wait("the second recording") { setup.rig.hud.states.last?.offersCancel == true }
        setup.controller.menu()
        await setup.finished()

        #expect(setup.rig.paste.events.posts == 1)
        #expect(setup.rig.hud.last == .pasted)
        #expect(setup.rig.recorded.map(\.pasteResult) == [.failed, .pasted])
    }

    @Test func goingAwayWhileNothingRecordsChangesNothing() async throws {
        let setup = try Setup()
        defer { setup.rig.tearDown() }
        setup.goAway()
        setup.comeBack()
        #expect(setup.rig.hud.states.isEmpty)
        #expect(setup.rig.recorded.isEmpty)

        await setup.record()
        setup.controller.menu()
        await setup.finished()
        #expect(setup.rig.paste.events.posts == 1)
    }

    @Test func thePillOfAnInterruptedDictationStandsLongerThanTheOthers() {
        #expect(HUDState.interrupted(.inHistory).hidesAfter == .seconds(8))
        #expect(HUDState.interrupted(.copied).hidesAfter == .seconds(8))
        #expect(HUDState.copied(.targetGone).hidesAfter == .seconds(3))
        #expect(
            HUDState.interrupted(.inHistory).announcement == "Dictation stopped, text is in history")
        #expect(HUDState.interrupted(.copied).announcement == "Dictation stopped, text copied")
        #expect(HUDState.interrupted(.copied).pill()?.action == nil)
        #expect(HUDState.interrupted(.copied).pill()?.glyph == .attention)
    }
}

/// "Quit" while a dictation is composed or waits to be pasted: the text goes to the history and nowhere else.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct DictationQuitWhileComposingTests {
    typealias Rig = DictationControllerTests.Rig

    /// A toggle recording that has heard its audio.
    private func recording(_ rig: Rig) async -> DictationController {
        let input = TrackedInput()
        rig.makeInput = { input }
        let controller = rig.controller()
        controller.menu()
        await input.started.wait("the recording")
        return controller
    }

    /// Ends the recording and waits until the text is being composed.
    private func compose(_ rig: Rig, _ controller: DictationController) async {
        let finishing = Latch()
        rig.hud.onShow = { if $0 == .finishing { finishing.open() } }
        controller.menu()
        await finishing.wait("the composing")
    }

    /// Starts the quit and returns once it has begun.
    private func quit(_ rig: Rig, _ controller: DictationController) async -> Task<Void, Never> {
        let begun = Latch()
        rig.hud.onHide = { begun.open() }
        let quitting = Task { await controller.stopCapture() }
        await begun.wait("the quit to begin")
        return quitting
    }

    @Test func quittingWhileTheSpeechIsTranscribedKeepsTheTextInTheHistory() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let engineGate = Gate()
        rig.engine.transcribeGate = engineGate
        rig.paste.pasteboard.setString("before")
        let controller = await recording(rig)
        await compose(rig, controller)
        let finishing = controller.finishTask

        let quitting = await quit(rig, controller)
        engineGate.open()
        await quitting.value
        await finishing?.value

        #expect(rig.recorded.map(\.rawText) == ["segment 1"])
        #expect(rig.recorded.map(\.pasteResult) == [.failed])
        #expect(rig.paste.events.posts == 0)
        #expect(rig.paste.pasteboard.string() == "before")
        #expect(rig.claim.holder == nil)
    }

    @Test func quittingWhileTheTextIsTidiedKeepsItAsSpokenAndSendsNothingMore() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let tidyGate = Gate()
        let asked = CountLatch()
        rig.mode = .clean
        rig.formatter = StubFormatter { chunk, _ in
            asked.increment()
            await tidyGate.wait()
            return FormatResult(text: "Clean: \(chunk)", outcome: .formatted)
        }
        let controller = await recording(rig)
        await compose(rig, controller)
        await asked.wait(atLeast: 1, "the tidy-up")
        let finishing = controller.finishTask

        await controller.stopCapture()
        #expect(rig.recorded.map(\.rawText) == ["segment 1"])
        #expect(rig.recorded.map(\.formattedText) == [nil])
        tidyGate.open()
        await finishing?.value

        #expect(rig.recorded.count == 1)
        #expect(asked.count == 1)
        #expect(rig.paste.events.posts == 0)
        #expect(rig.paste.pasteboard.string() == nil)
    }

    @Test(arguments: [true, false])
    func quittingWhileCommandVWaitsForTheShortcutsKeysPastesNothing(historyOn: Bool) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.historyOn = historyOn
        rig.paste.pasteboard.setString("before")
        // Held until the wait gives up, so the quit comes while it runs.
        rig.paste.modifiersHeldFor = .max
        let controller = await recording(rig)
        let quit = Latch()
        var begun = false
        rig.paste.clock.onSleep { duration in
            guard duration == .milliseconds(20), !begun else { return }
            begun = true
            Task {
                await controller.stopCapture()
                quit.open()
            }
        }
        await compose(rig, controller)
        await quit.wait("the quit")
        await controller.finishTask?.value

        #expect(rig.paste.events.posts == 0)
        #expect(rig.paste.pasteboard.string() == "before")
        #expect(rig.recorded.map(\.pasteResult) == (historyOn ? [.failed] : []))
    }

    @Test func quittingWithTheHistoryOffSavesNothing() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.historyOn = false
        let engineGate = Gate()
        rig.engine.transcribeGate = engineGate
        rig.paste.pasteboard.setString("before")
        let controller = await recording(rig)
        await compose(rig, controller)
        let finishing = controller.finishTask

        await controller.stopCapture()
        engineGate.open()
        await finishing?.value

        #expect(rig.recorded.isEmpty)
        #expect(rig.paste.events.posts == 0)
        #expect(rig.paste.pasteboard.string() == "before")
    }

    @Test func quittingAfterSleepEndedTheDictationSavesItOnce() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let engineGate = Gate()
        rig.engine.transcribeGate = engineGate
        rig.historySaves = false
        let controller = await recording(rig)
        rig.paste.workspace.setAway(true)
        let finishing = controller.finishTask

        let quitting = await quit(rig, controller)
        engineGate.open()
        await quitting.value
        await finishing?.value

        #expect(rig.recorded.map(\.rawText) == ["segment 1"])
        // Quitting touches no clipboard, also when the history did not take the text.
        #expect(rig.paste.pasteboard.string() == nil)
    }

    @Test func quittingWhileTheHistoryIsBeingAskedAfterSleepTouchesNoClipboard() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let answer = Gate()
        rig.historyGate = answer
        rig.historySaves = false
        rig.paste.pasteboard.setString("before")
        let controller = await recording(rig)
        rig.paste.workspace.setAway(true)
        await rig.historyBell.wait("the entry to be handed over") { !rig.recorded.isEmpty }
        let finishing = controller.finishTask

        let quitting = await quit(rig, controller)
        // The history says it did not take the text only now.
        answer.open()
        await quitting.value
        await finishing?.value

        #expect(rig.recorded.count == 1)
        #expect(rig.paste.pasteboard.string() == "before")
        #expect(rig.paste.events.posts == 0)
    }

    @Test func escapeWhileTheTextIsComposedDoesNothing() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        let engineGate = Gate()
        rig.engine.transcribeGate = engineGate
        let controller = await recording(rig)
        await compose(rig, controller)

        rig.escapeHandler?()
        controller.cancel()
        engineGate.open()
        await controller.finishTask?.value

        #expect(rig.paste.events.posts == 1)
        #expect(rig.hud.last == .pasted)
        #expect(rig.recorded.map(\.rawText) == ["segment 1"])
    }
}
