import LintelKit
import LintelUI
import Testing

@testable import NotesPlugin

private let warning =
    "The model on this Mac misses some actions, and a card may have the wrong person or something that was called off. Check every card."

/// The model on this Mac beside Claude on a meeting's Actions tab (decision of 2026-12-29): the words of the card of
/// Settings, what the model misses wherever it can be taken, and clicks that do nothing by themselves.
@MainActor
@Suite("Notes: the model on this Mac on the Actions tab", .timeLimit(.minutes(1)))
struct ActionsModelChoiceTests {
    private func rig(
        status: ActionDetectionStatus = .needsWriter(asked: false), _ prepare: (ScriptedActionSource) -> Void
    ) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: status)
        prepare(rig.source)
        return (rig, await rig.follow(ActionCards.note))
    }

    private func choice(_ state: ActionModelChoice.State, problem: String? = nil) -> ActionModelChoice {
        ActionModelChoice(state, notesOnThisMac: true, problem: problem)
    }

    @Test("not downloaded: the download's title and words, what the model misses, and Download beside Claude")
    func download() async throws {
        let (rig, following) = await rig {
            $0.choice = .anthropic
            $0.model = choice(.download(bytes: 22_130_000_000, remaining: nil))
        }
        defer { following.cancel() }
        let writer = try #require(rig.model.content.writer)
        #expect(writer.title == "Download the actions model?")
        #expect(writer.text.hasPrefix("Lintel finds actions with a larger model that runs on this Mac"))
        #expect(writer.warning == warning)
        #expect(writer.downloadTitle?.hasPrefix("Download (") == true)
        #expect(writer.memoryLine == nil)
        // Nothing is downloaded by drawing it.
        #expect(rig.source.calls.isEmpty)
        await rig.model.downloadModel()?.value
        #expect(rig.source.calls == [.downloadModel(ActionCards.note)])
    }

    @Test("an interrupted download continues, a failed one tries again and says why, no room checks again")
    func buttons() async throws {
        let cases: [(ActionModelChoice.State, String?, String)] = [
            (.download(bytes: 2_000, remaining: 1_000), nil, "Continue Download ("),
            (.download(bytes: 2_000, remaining: 1_000), "Stopped.", "Try Again"),
            (.noSpace(bytes: 2_000), "Full.", "Check Again"),
        ]
        for (state, problem, title) in cases {
            let (rig, following) = await rig { $0.model = choice(state, problem: problem) }
            defer { following.cancel() }
            let writer = try #require(rig.model.content.writer)
            #expect(writer.downloadTitle?.hasPrefix(title) == true, "\(state)")
            #expect(writer.model?.problem == problem)
            #expect(writer.title == "Download the actions model?" && writer.warning == warning)
        }
    }

    @Test("downloaded and not chosen: Use This Mac, what the model misses, and no download")
    func downloaded() async throws {
        let (rig, following) = await rig {
            $0.choice = .anthropic
            $0.model = choice(.downloaded)
        }
        defer { following.cancel() }
        let writer = try #require(rig.model.content.writer)
        #expect(writer.title == "Actions are paused")
        #expect(writer.text == "Choose how Lintel finds actions. Your notes are still written on this Mac.")
        #expect(writer.downloadTitle == nil && writer.warning == warning)
        await rig.model.useModel()?.value
        #expect(rig.source.calls == [.useModel(ActionCards.note)])
    }

    @Test("a download under way is shown with Cancel, also after Not now, and is no way to Settings")
    func downloading() async throws {
        for asked in [false, true] {
            let (rig, following) = await rig(status: .needsWriter(asked: asked)) {
                $0.model = choice(.downloading(done: 500, total: 2_000))
            }
            defer { following.cancel() }
            guard case .downloading(let percent, _, _) = rig.model.content.writer?.step else {
                Issue.record("no download on the tab, asked \(asked)")
                continue
            }
            #expect(percent == 25)
            #expect(!rig.model.content.sendsToSettings)
            await rig.model.cancelModelDownload()?.value
            #expect(rig.source.calls == [.cancelModelDownload])
        }
    }

    @Test("a waiting meeting with a click of its own: Find Actions instead of the way to Settings")
    func anOlderMeetingsClick() async throws {
        let (rig, following) = await rig { $0.first = ActionFirstSearch() }
        defer { following.cancel() }
        #expect(rig.model.content.firstSearch == ActionFirstSearch())
        #expect(!rig.model.content.sendsToSettings)
        await rig.model.findFirstActions(with: nil)?.value
        #expect(rig.source.calls == [.findFirstActions(ActionCards.note, nil)])
    }

    @Test("a Mac without the memory: only Claude, why, and nothing of what the model misses")
    func smallMac() async throws {
        let (rig, following) = await rig {
            $0.choice = .anthropic
            $0.only = ActionOnlyAssistant(notesOnThisMac: true, memoryNeeded: 48)
        }
        defer { following.cancel() }
        let writer = try #require(rig.model.content.writer)
        #expect(writer.title == "Only Claude can find actions")
        #expect(writer.memoryLine == "The actions model needs a Mac with at least 48 GB of memory.")
        #expect(writer.warning == nil && writer.downloadTitle == nil && writer.model == nil)
        #expect(rig.model.downloadModel() == nil && rig.model.useModel() == nil)
    }

    @Test("no actions found by the model on this Mac: the empty tab says it misses some; else it says nothing of it")
    func emptyTab() async {
        for onThisMac in [false, true] {
            let (rig, following) = await rig(status: .empty) { $0.searchedOnThisMac = onThisMac }
            defer { following.cancel() }
            #expect(rig.model.content.searchedOnThisMac == onThisMac)
        }
    }
}
