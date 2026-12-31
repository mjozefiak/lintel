import Foundation
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// The decision table of `ActionsWriterPolicy` (spec `2026-12-09-post-meeting-actions`, "Writer (D8)",
/// step 1.6): every outcome, the pairs where an input does not matter, and the 4B never chosen. Every input has the
/// model on this Mac released; the switch off is `ActionsMacModelSwitchTests`.
@Suite struct ActionsWriterPolicyTests {
    private static let actions = LLMModelCatalog.actionsModel
    private static let fourB = LLMModelCatalog.qwen3Small
    private static let thirtyB = LLMModelCatalog.qwen3Large
    private static let local = URL(string: "http://127.0.0.1:11434")!
    private static let remote = URL(string: "http://example.com:11434")!

    private func input(
        notes: ActionsWriterPolicy.NotesSource = .local,
        capable: Bool = true,
        model: LLMModel? = actions,
        downloaded: Bool = true,
        fits: Bool = true,
        choice: ActionsWriterPolicy.UserChoice = .none,
        consent: Bool = true,
        server: URL? = nil,
        asked: Bool = false
    ) -> ActionsWriterPolicy.Input {
        ActionsWriterPolicy.Input(
            notes: notes, localModel: model, modelDownloaded: downloaded, modelFitsMemory: fits,
            macIsCapable: capable, choice: choice, consent: consent, serverURL: server, writerAsked: asked,
            isMacModelReleased: true)
    }

    // MARK: No consent

    /// No consent, no process: whatever the writer would be, nothing runs.
    @Test func noConsentMeansNoProcessWhateverTheWriterWouldBe() {
        let cases: [ActionsWriterPolicy.Input] = [
            input(notes: .claude, consent: false),
            input(downloaded: true, consent: false),
            input(downloaded: false, consent: false),
            input(choice: .claude, consent: false),
            input(choice: .server, consent: false, server: Self.local),
            input(capable: false, choice: .claude, consent: false),
            input(capable: false, choice: .server, consent: false, server: Self.local),
            input(choice: .thisMac, consent: false),
            input(capable: false, choice: .none, consent: false),
            input(capable: false, choice: .none, consent: false, asked: true),
            input(capable: false, model: Self.fourB, consent: false),
        ]
        for value in cases {
            #expect(ActionsWriterPolicy.decide(value) == .noProcess)
        }
    }

    // MARK: Notes written by Claude

    /// Without a choice for actions, notes by Claude → Claude where that choice covers the actions, else nothing until
    /// the user says so, whatever the local model, the memory and the server are.
    @Test(arguments: [true, false])
    func withoutAChoiceNotesWrittenByClaudeUseClaudeOnlyWhenCovered(covers: Bool) {
        for model in [nil, Self.fourB, Self.thirtyB, Self.actions] as [LLMModel?] {
            for downloaded in [false, true] {
                for fits in [false, true] {
                    for capable in [false, true] {
                        for server in [nil, Self.local, Self.remote] as [URL?] {
                            for asked in [false, true] {
                                var value = input(
                                    notes: .claude, capable: capable, model: model, downloaded: downloaded,
                                    fits: fits, server: server, asked: asked)
                                value.notesChoiceCoversActions = covers
                                #expect(
                                    ActionsWriterPolicy.decide(value) == (covers ? .claude : .needsWriter),
                                    "notes by Claude go to Claude or wait: \(value)")
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: A choice for actions

    /// Owner decision of 2026-12-23: the choice for actions comes before the notes' origin.
    @Test(arguments: [ActionsWriterPolicy.NotesSource.claude, .local])
    func aChoiceForActionsWinsWhoeverWroteTheNotes(notes: ActionsWriterPolicy.NotesSource) {
        #expect(ActionsWriterPolicy.decide(input(notes: notes, choice: .claude)) == .claude)
        #expect(
            ActionsWriterPolicy.decide(input(notes: notes, choice: .server, server: Self.local))
                == .server(Self.local))
        #expect(ActionsWriterPolicy.decide(input(notes: notes, choice: .server)) == .needsWriter)
        #expect(ActionsWriterPolicy.decide(input(notes: notes, choice: .thisMac)) == .localModel(Self.actions))
    }

    /// The model on this Mac was chosen and is not there: its download or nothing, never Claude.
    @Test(arguments: [ActionsWriterPolicy.NotesSource.claude, .local])
    func theChosenModelOnThisMacIsNeverReplaced(notes: ActionsWriterPolicy.NotesSource) {
        #expect(
            ActionsWriterPolicy.decide(input(notes: notes, downloaded: false, choice: .thisMac))
                == .offerDownload(Self.actions))
        #expect(
            ActionsWriterPolicy.decide(input(notes: notes, downloaded: false, choice: .thisMac, asked: true))
                == .needsWriter)
        #expect(ActionsWriterPolicy.decide(input(notes: notes, capable: false, choice: .thisMac)) == .needsWriter)
        #expect(ActionsWriterPolicy.decide(input(notes: notes, fits: false, choice: .thisMac)) == .needsWriter)
    }

    // MARK: Local model

    /// A file on the disk runs nothing by itself (decision of 2026-12-29): the choice is asked for, after "Not now"
    /// nothing, and the chosen model runs.
    @Test func aDownloadedActionsModelRunsOnlyWhenChosen() {
        let ready = input(capable: true, downloaded: true, fits: true)
        #expect(ActionsWriterPolicy.decide(ready) == .chooseWriter)
        #expect(ActionsWriterPolicy.decide(input(downloaded: true, asked: true)) == .needsWriter)
        #expect(
            ActionsWriterPolicy.decide(input(downloaded: true, choice: .thisMac, asked: true))
                == .localModel(Self.actions))
    }

    /// Owner decision 2026-12-23: an explicit choice wins over a ready local model, so downloading the model never
    /// changes the writer. A chosen server that cannot be used is `needsWriter`, not the local model.
    @Test func anExplicitChoiceWinsOverAReadyLocalModel() {
        for asked in [false, true] {
            #expect(ActionsWriterPolicy.decide(input(downloaded: true, choice: .claude, asked: asked)) == .claude)
            #expect(
                ActionsWriterPolicy.decide(input(downloaded: true, choice: .server, server: Self.local, asked: asked))
                    == .server(Self.local))
            for address in [nil, Self.remote] {
                #expect(
                    ActionsWriterPolicy.decide(input(downloaded: true, choice: .server, server: address, asked: asked))
                        == .needsWriter)
            }
        }
    }

    /// A capable Mac without the downloaded model (R1) → the download offer; nothing is downloaded by the policy.
    @Test func aCapableMacWithoutTheModelOffersTheDownload() {
        let offer = ActionsWriterPolicy.Decision.offerDownload(Self.actions)
        #expect(ActionsWriterPolicy.decide(input(downloaded: false)) == offer)
        #expect(ActionsWriterPolicy.decide(input(model: nil, downloaded: false)) == offer)
        #expect(ActionsWriterPolicy.decide(input(model: nil, downloaded: true)) == offer)
        #expect(ActionsWriterPolicy.decide(input(model: Self.fourB, downloaded: true)) == offer)
        #expect(ActionsWriterPolicy.decide(input(model: Self.thirtyB, downloaded: false)) == offer)
        #expect(ActionsWriterPolicy.decide(input(downloaded: false, choice: .none, asked: false)) == offer)
    }

    /// After "Not now" the offer is not shown again: only `needsWriter` remains (I7). An explicit choice still
    /// runs.
    @Test func afterNotNowOnlyNeedsWriterRemains() {
        #expect(ActionsWriterPolicy.decide(input(downloaded: false, asked: true)) == .needsWriter)
        #expect(ActionsWriterPolicy.decide(input(capable: false, choice: .none, asked: true)) == .needsWriter)
        #expect(
            ActionsWriterPolicy.decide(input(capable: false, model: nil, fits: false, asked: true))
                == .needsWriter)
        #expect(ActionsWriterPolicy.decide(input(downloaded: false, choice: .claude, asked: true)) == .claude)
        #expect(
            ActionsWriterPolicy.decide(
                input(capable: false, choice: .server, server: Self.local, asked: true))
                == .server(Self.local))
    }

    /// D8: the 4B is never chosen for actions, and neither is any model other than the actions model.
    @Test func the4BIsNeverChosenForActions() {
        #expect(Self.actions.id != Self.fourB.id)
        #expect(Self.actions.id != Self.thirtyB.id)
        let cases: [ActionsWriterPolicy.Input] = [
            input(model: Self.fourB, downloaded: true),
            input(model: Self.fourB, downloaded: true, choice: .none),
            input(model: Self.thirtyB, downloaded: true),
            input(capable: true, model: Self.thirtyB, downloaded: true, fits: true),
        ]
        for value in cases {
            let decision = ActionsWriterPolicy.decide(value)
            #expect(decision != .localModel(Self.fourB))
            #expect(decision != .localModel(Self.thirtyB))
            #expect(decision == .offerDownload(Self.actions))
        }
        // Even with a choice or on a weak Mac the 4B never runs.
        #expect(ActionsWriterPolicy.decide(input(model: Self.fourB, choice: .claude)) == .claude)
        #expect(
            ActionsWriterPolicy.decide(input(model: Self.fourB, choice: .server, server: Self.local))
                == .server(Self.local))
        #expect(
            ActionsWriterPolicy.decide(input(capable: false, model: Self.fourB, choice: .none))
                == .chooseWriter)
        var covered = input(notes: .claude, model: Self.fourB)
        #expect(ActionsWriterPolicy.decide(covered) == .needsWriter)
        covered.notesChoiceCoversActions = true
        #expect(ActionsWriterPolicy.decide(covered) == .claude)
    }

    /// A model too large for this Mac's memory cannot run locally and is not offered: the user's choice
    /// decides, as on a weak Mac.
    @Test func aModelTooLargeForMemoryFallsBackToTheChoice() {
        let tooLarge = input(capable: true, downloaded: true, fits: false)
        #expect(ActionsWriterPolicy.decide(tooLarge) == .chooseWriter)
        #expect(ActionsWriterPolicy.decide(input(downloaded: true, fits: false, asked: true)) == .needsWriter)
        #expect(ActionsWriterPolicy.decide(input(downloaded: true, fits: false, choice: .claude)) == .claude)
        #expect(
            ActionsWriterPolicy.decide(
                input(downloaded: true, fits: false, choice: .server, server: Self.local))
                == .server(Self.local))
    }

    // MARK: Weak Mac and the user's choice

    /// A weak Mac → the user's choice (`plugins.meetings.actionsWriter`: claude or server); no
    /// choice → `needsWriter` (after "Not now") or the writer choice.
    @Test func aWeakMacUsesTheUsersChoice() {
        // A downloaded, fitting model does not run on a Mac below the memory floor.
        #expect(ActionsWriterPolicy.decide(input(capable: false, downloaded: true, fits: true)) == .chooseWriter)
        #expect(
            ActionsWriterPolicy.decide(input(capable: false, downloaded: true, fits: true, asked: true))
                == .needsWriter)

        // claude
        #expect(ActionsWriterPolicy.decide(input(capable: false, choice: .claude)) == .claude)
        #expect(ActionsWriterPolicy.decide(input(capable: false, model: nil, choice: .claude)) == .claude)

        // server, loopback only
        #expect(
            ActionsWriterPolicy.decide(input(capable: false, choice: .server, server: Self.local))
                == .server(Self.local))
        #expect(
            ActionsWriterPolicy.decide(input(capable: false, choice: .server, server: Self.remote))
                == .needsWriter)
        #expect(
            ActionsWriterPolicy.decide(input(capable: false, choice: .server, server: nil))
                == .needsWriter)

        // no choice
        #expect(ActionsWriterPolicy.decide(input(capable: false, choice: .none)) == .chooseWriter)
        #expect(ActionsWriterPolicy.decide(input(capable: false, choice: .none, asked: true)) == .needsWriter)
    }

    /// A capable Mac without the downloaded model also obeys an explicit choice before offering anything,
    /// so a user who chose Claude or My server is not offered the download forever.
    @Test func aCapableMacWithoutTheModelUsesTheUsersChoiceFirst() {
        #expect(ActionsWriterPolicy.decide(input(downloaded: false, choice: .claude, asked: false)) == .claude)
        #expect(ActionsWriterPolicy.decide(input(downloaded: false, choice: .claude, asked: true)) == .claude)
        #expect(
            ActionsWriterPolicy.decide(input(downloaded: false, choice: .server, server: Self.local))
                == .server(Self.local))
        #expect(
            ActionsWriterPolicy.decide(input(downloaded: false, choice: .server, server: Self.remote))
                == .needsWriter)
        #expect(
            ActionsWriterPolicy.decide(input(downloaded: false, choice: .none, asked: false))
                == .offerDownload(Self.actions))
    }

    /// The server address is loopback only; a remote or missing address is refused and never replaced by
    /// another writer.
    @Test func aRemoteServerAddressIsRefusedNeverAnotherWriter() {
        let bad: [URL?] = [
            Self.remote, nil, URL(string: "http://192.168.1.10:11434")!,
            URL(string: "http://127.0.0.1@evil.example:11434")!,
            URL(string: "https://example.com")!,
        ]
        for server in bad {
            for capable in [false, true] {
                let decision = ActionsWriterPolicy.decide(
                    input(capable: capable, downloaded: false, choice: .server, server: server))
                #expect(decision == .needsWriter)
                #expect(decision != .claude)
                #expect(decision != .server(Self.local))
            }
        }
    }

    /// `localhost` is normalised to `127.0.0.1` by the validator and the port is kept.
    @Test func aServerOnThisMacIsReturnedNormalised() {
        let localhost = URL(string: "http://localhost:1234/v1")!
        #expect(
            ActionsWriterPolicy.decide(input(capable: false, choice: .server, server: localhost))
                == .server(URL(string: "http://127.0.0.1:1234/v1")!))
    }

    // MARK: Stored choice

    @Test func theStoredChoiceReadsOnlyTheThreeWriters() {
        #expect(ActionsWriterPolicy.UserChoice(stored: "claude") == .claude)
        #expect(ActionsWriterPolicy.UserChoice(stored: "server") == .server)
        #expect(ActionsWriterPolicy.UserChoice(stored: "thisMac") == .thisMac)
        for stored in [nil, "", "notes", "CLAUDE", "Server", " claude ", "other", "local", "thismac"] as [String?] {
            #expect(
                ActionsWriterPolicy.UserChoice(stored: stored) == .none,
                "unexpected choice for \(stored ?? "nil")")
        }
    }
}
