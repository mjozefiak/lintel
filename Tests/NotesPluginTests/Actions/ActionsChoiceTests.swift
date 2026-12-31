import LintelKit
import LintelUI
import Testing

@testable import NotesPlugin

private let problems: [ActionAssistantProblem] = [.notInstalled, .notSignedIn, .outdated, .tooNew]

/// Choosing Claude on a meeting's Actions tab: under the list of what is sent, and never reported as done while its
/// program cannot be used.
@MainActor
@Suite("Notes: choosing Claude on the Actions tab", .timeLimit(.minutes(1)))
struct ActionsChoiceTests {
    private func rig(
        status: ActionDetectionStatus = .needsWriter(asked: false), _ prepare: (ScriptedActionSource) -> Void
    ) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: status)
        prepare(rig.source)
        return (rig, await rig.follow(ActionCards.note))
    }

    @Test("while Claude is the only one to choose, the tab says so, and of this Mac only for notes written here")
    func onlyClaude() async throws {
        let first = "Claude starts looking only after you agree. You see what is sent first."
        let said = [(true, first + " Your notes are still written on this Mac."), (false, first)]
        for (notesOnThisMac, text) in said {
            let (rig, following) = await rig {
                $0.choice = .anthropic
                $0.only = ActionOnlyAssistant(notesOnThisMac: notesOnThisMac)
            }
            defer { following.cancel() }
            let writer = try #require(rig.model.content.writer)
            #expect(writer.title == "Only Claude can find actions")
            #expect(writer.text == text)
            // The buttons stay the two of before.
            #expect(writer.isClaudeOnly && writer.downloadSize == nil)
        }
    }

    @Test("after Not now the tab says only Claude can find them, while it is the only one to choose")
    func afterNotNow() async {
        let old = "Choose how it finds them in Settings → Meetings."
        let onlyClaude = "Only Claude can find them, once you choose it for actions in Settings → Meetings."
        let only = ActionOnlyAssistant(notesOnThisMac: true)
        let cases: [(asked: Bool, only: ActionOnlyAssistant?, text: String)] = [
            (true, only, onlyClaude), (true, nil, old), (false, only, old), (false, nil, old),
        ]
        for state in cases {
            let (rig, following) = await rig(status: .needsWriter(asked: state.asked)) { $0.only = state.only }
            defer { following.cancel() }
            #expect(rig.model.content.sendsToSettings)
            #expect(rig.model.content.settingsText == state.text, "\(state.asked) \(state.only != nil)")
        }
    }

    @Test("with other ways to choose too, the words of the choice are those of before")
    func notOnlyClaude() async throws {
        let (rig, following) = await rig { $0.choice = .anthropic }
        defer { following.cancel() }
        let writer = try #require(rig.model.content.writer)
        #expect(writer.title == "Choose how Lintel finds actions")
        #expect(writer.text == "Claude can find them. You see what is sent before you agree.")
    }

    @Test("the first meeting offers Claude on its own tab, with what is sent before the click that chooses")
    func chooseOnTheTab() async {
        let (rig, following) = await rig { $0.choice = .anthropic }
        defer { following.cancel() }
        #expect(rig.model.content.writer?.isClaudeOnly == true)
        #expect(rig.model.content.writer?.step == .options)
        // Nothing is chosen from the first screen: the list comes first.
        #expect(rig.model.chooseAssistant() == nil)

        rig.model.handlers().chooseWriter(.consent)
        #expect(rig.model.content.writer?.step == .consent)
        await rig.model.chooseAssistant()?.value

        #expect(rig.source.calls == [.chooseAssistant(ActionCards.note, .anthropic)])
        #expect(rig.model.content.writer == nil)
        #expect(rig.model.content.assistantProblem == nil)
    }

    @Test(
        "a program that cannot be used is named on the tab, the choice stays, and Back forgets it", arguments: problems)
    func aProblemStays(problem: ActionAssistantProblem) async {
        let (rig, following) = await rig {
            $0.choice = .anthropic
            $0.clickProblem = problem
        }
        defer { following.cancel() }
        rig.model.showChoice(.consent)
        await rig.model.chooseAssistant()?.value

        #expect(rig.model.content.assistantProblem == problem)
        #expect(rig.model.content.writer?.step == .consent)
        #expect(!rig.model.content.isCheckingAssistant)

        rig.model.showChoice(.options)
        #expect(rig.model.content.assistantProblem == nil)
    }

    @Test("the question of the notes and the search of one meeting name the problem too")
    func theOtherClicks() async {
        let (rig, following) = await rig {
            $0.consent = .anthropic
            $0.offer = .anthropic
            $0.clickProblem = .notSignedIn
        }
        defer { following.cancel() }
        await rig.model.allowActions(with: .anthropic)?.value
        #expect(rig.model.content.assistantProblem == .notSignedIn)
        #expect(rig.model.content.consentOffer == .anthropic)

        await rig.model.findActions(with: .anthropic)?.value
        #expect(rig.model.content.assistantProblem == .notSignedIn)

        rig.source.clickProblem = nil
        await rig.model.allowActions(with: .anthropic)?.value
        #expect(rig.model.content.assistantProblem == nil)
        #expect(rig.model.content.consentOffer == nil)
    }

    @Test("one look at a time, and Back stops it: nothing is chosen")
    func backStopsTheLook() async throws {
        let gate = Gate()
        gate.hold()
        let (rig, following) = await rig {
            $0.choice = .anthropic
            $0.chooseGate = gate
        }
        defer { following.cancel() }
        rig.model.showChoice(.consent)
        let click = try #require(rig.model.chooseAssistant())
        #expect(rig.model.content.isCheckingAssistant)
        #expect(rig.model.chooseAssistant() == nil)
        await gate.held.wait(atLeast: 1)

        rig.model.showChoice(.options)
        #expect(!rig.model.content.isCheckingAssistant)
        gate.release()
        await click.value

        #expect(rig.source.choice == .anthropic, "the cancelled look stored nothing")
        #expect(rig.model.content.writer?.step == .options)
        #expect(rig.model.content.assistantProblem == nil)
    }

    @Test("Not now ends the offer")
    func notNow() async {
        let (rig, following) = await rig { $0.choice = .anthropic }
        defer { following.cancel() }
        await rig.model.declineAssistant()?.value
        #expect(rig.source.calls == [.declineAssistantChoice(ActionCards.note)])
        #expect(rig.model.content.writer == nil)
    }

    @Test("Not now is stored at the click, not in the task that follows it")
    func notNowAtTheClick() async {
        let (rig, following) = await rig {
            $0.choice = .anthropic
            $0.storesAtOnce = true
        }
        defer { following.cancel() }
        let told = rig.model.declineAssistant()
        #expect(rig.source.calls == [.declineAssistantChoice(ActionCards.note)])
        await told?.value
        #expect(rig.source.calls.count == 1)
        #expect(rig.model.content.writer == nil)
    }

    @Test(
        "a search that could not start, or that Claude refused, says why on the failed tab",
        arguments: [ActionAssistantProblem.notInstalled, .limitReached, .modelNotAvailable])
    func theFailedTabSaysWhy(problem: ActionAssistantProblem) async {
        let (rig, following) = await rig(status: .failed) { $0.storedProblem = problem }
        defer { following.cancel() }
        #expect(rig.model.content.assistantProblem == problem)
    }

    @Test("Claude's own answers are one sentence each, with no next step beside Try Again")
    func theAnswersOfClaudeHaveNoStep() {
        let sentences: [(ActionAssistantProblem, String)] = [
            (.limitReached, "Your Claude plan’s limit is reached. Try again when it resets."),
            (.modelNotAvailable, "Claude says your plan doesn’t include the model Lintel uses."),
        ]
        for (problem, sentence) in sentences {
            #expect(ActionsAssistantProblemView.title(of: problem).key == sentence)
            #expect(ActionsAssistantProblemView.detail(of: problem) == nil)
            #expect(ActionsAssistantProblemView.step(for: problem) == nil)
            #expect(ActionsAssistantProblemView.stepTitle(for: problem) == nil)
        }
    }

    @Test("a search that was cut off keeps the tab, says so and starts only on the click")
    func interrupted() async {
        let (rig, following) = await rig(status: .none) { $0.interrupted = true }
        defer { following.cancel() }
        #expect(rig.model.previewActions(for: ActionCards.note) != nil)
        #expect(rig.model.content.isInterrupted)
        #expect(rig.source.calls.isEmpty)

        await rig.model.retryDetection()?.value
        #expect(rig.source.calls == [.retryDetection(ActionCards.note)])
    }

    @Test("the next step opens the page or copies the command, as for the notes")
    func theNextStep() async throws {
        let (rig, following) = await rig { $0.choice = .anthropic }
        defer { following.cancel() }
        let handlers = rig.model.handlers()
        handlers.takeStep(try #require(ActionsAssistantProblemView.step(for: .notSignedIn)))
        handlers.takeStep(try #require(ActionsAssistantProblemView.step(for: .notInstalled)))
        #expect(rig.copied == [ClaudeCodeHelp.loginCommand])
        #expect(rig.opened == [ClaudeCodeHelp.installURL].compactMap(\.self))
    }
}
