import Foundation
import LintelProviders
import LintelSpeech

/// Who looks for the actions of one meeting (spec `.ai/specs/2026-12-09-post-meeting-actions.md`, "Writer
/// (D8)" and step 1.6; owner decisions D8, R1, D22 and I7).
///
/// Pure: reads no setting, starts no process, downloads nothing and touches no file. `decide(_:)` takes one
/// `Input`, built fresh for the job from the meeting's notes row, the catalog, the disk and the settings; the
/// same input always gives the same decision. The job never switches to another writer by itself: a decision
/// that names no writer leaves `actions_status = 'needsWriter'` and runs nothing.
///
/// While `isMacModelReleased` is off the actions model on this Mac does not exist for the decision: every rule that
/// would name it or offer its download gives the writer choice instead (`.chooseWriter`, after "Not now"
/// `.needsWriter`), whatever the disk holds. The rules below that speak of that model are those of the switch on,
/// which this build is.
///
/// The rules, in order:
/// 1. No consent (D11): nothing runs — `.noProcess`.
/// 2. An explicit choice in `plugins.meetings.actionsWriter` wins, whoever wrote the notes and also over a
///    downloaded actions model (owner decisions of 2026-12-23), so neither the notes nor a download change who writes:
///    - `claude`: `.claude` (consent for actions only, D11);
///    - `server`: `.server` for a loopback address (`ActionsServerAddress`), or `.needsWriter` when the
///      address is missing or is not on this Mac — never another writer;
///    - `thisMac`: the actions model on this Mac: `.localModel`, `.offerDownload` while it is not downloaded and
///      "Not now" was not answered, else `.needsWriter` — never Claude.
/// 3. With no choice, notes written by Claude (`notes_provider = 'claude-code'`): `.claude` through the provider
///    runner only when the choice for the notes covers the actions (`ClaudeNotesConsent`), else `.needsWriter` —
///    the meeting waits until the user says yes, and no other writer is taken meanwhile.
/// 4. With no choice the model on this Mac never writes, also when its file is on the disk (decision of
///    2026-12-29): it runs only where it was chosen (rule 2), under the words that say what it misses. Only
///    `LLMModelCatalog.actionsModel` (Qwen3.6-35B-A3B) is ever that model; the 4B is never used for actions (D8).
/// 5. With no choice and notes written on this Mac:
///    - a Mac that can run the actions model but has not downloaded it: `.offerDownload` (R1): the download
///      with its size is offered first and nothing downloads without the click;
///    - every other Mac, the one with the model's file too: `.chooseWriter`, the D8 choice, or `.needsWriter`
///      once the user answered "Not now" (`plugins.meetings.actionsWriterAsked`, I7), after which only the paused
///      state remains.
enum ActionsWriterPolicy {
    /// **The one switch of the actions model on this Mac, on**: enabled by the owner's decision of 2026-12-29 despite
    /// the failed bar of that day's measurement, with a warning wherever it is chosen (`ActionsWriterText`). It has
    /// not passed a measurement. Off, nothing runs that model and nothing offers it, also where its file is on the
    /// disk; the file is left alone.
    static let isMacModelReleased = true

    /// **The one place that names the Claude model of the actions** (LIN-124): the exact version the measurements ran
    /// on, never an alias and never the model chosen for the notes. It is in no menu. A model the account or Claude
    /// does not have fails the run (`writerModelNotAvailable`): nothing moves to another or a newer one by itself. A
    /// change of it is a new measurement.
    static let claudeSelection = NotesProviderSelection(provider: .claudeCode, model: "claude-sonnet-5-6")

    /// The oldest Claude Code that runs `claudeSelection`: "Use Claude Code v2.1.354 or later with Opus 5.6 and
    /// Sonnet 5.6" (https://code.claude.com/docs/en/model-config). The actions only, and it changes with the model.
    static let claudeMinimumVersion = ProviderVersion([2, 1, 354])

    /// Where the meeting's notes were written.
    enum NotesSource: Equatable, Sendable {
        /// Written by Claude (`notes_provider = 'claude-code'`).
        case claude
        /// Written on this Mac by the built-in model.
        case local
    }

    /// `plugins.meetings.actionsWriter`: the user's explicit choice for actions (D8).
    enum UserChoice: Equatable, Sendable {
        /// `claude`: Claude writes the actions; choosing it is the consent for actions only (D11).
        case claude
        /// `server`: the user's own server on this Mac at `plugins.meetings.actionsServerURL`.
        case server
        /// `thisMac`: the actions model on this Mac.
        case thisMac
        /// Unset, `notes` (the default), an unknown value or no choice yet.
        case none

        /// Reads the stored string. Only `claude`, `server` and `thisMac` name a writer; every other value is
        /// `.none`, so a hand-edited value never picks a writer.
        init(stored: String?) {
            switch stored {
            case "claude": self = .claude
            case "server": self = .server
            case "thisMac": self = .thisMac
            default: self = .none
            }
        }
    }

    /// Everything the decision depends on, as facts of one job.
    struct Input: Equatable, Sendable {
        /// Where this meeting's notes were written.
        var notes: NotesSource
        /// The local model resolved for actions (`LLMModelCatalog.actionsModel`, which no catalog list holds);
        /// `nil` when no local model is present.
        var localModel: LLMModel?
        /// Whether `localModel` is downloaded on this Mac.
        var modelDownloaded: Bool
        /// Whether `localModel` fits this Mac's memory.
        var modelFitsMemory: Bool
        /// Whether this Mac meets the actions model's memory floor (48 GB for Qwen3.6-35B-A3B).
        var macIsCapable: Bool
        /// `plugins.meetings.actionsWriter`.
        var choice: UserChoice
        /// The user's consent that Lintel looks for actions (D11). Without it no process runs.
        var consent: Bool
        /// `plugins.meetings.actionsServerURL`, read only when `choice` is `.server`.
        var serverURL: URL?
        /// `plugins.meetings.actionsWriterAsked`: the user answered "Not now" once (I7).
        var writerAsked: Bool
        /// The choice of Claude for the notes is the consent for actions too (`ClaudeNotesConsent`); read only
        /// without a choice for actions.
        var notesChoiceCoversActions: Bool
        /// `ActionsWriterPolicy.isMacModelReleased`; a test sets it to hold both.
        var isMacModelReleased: Bool

        init(
            notes: NotesSource,
            localModel: LLMModel? = LLMModelCatalog.actionsModel,
            modelDownloaded: Bool = false,
            modelFitsMemory: Bool = true,
            macIsCapable: Bool = true,
            choice: UserChoice = .none,
            consent: Bool,
            serverURL: URL? = nil,
            writerAsked: Bool = false,
            notesChoiceCoversActions: Bool = false,
            isMacModelReleased: Bool = ActionsWriterPolicy.isMacModelReleased
        ) {
            self.notes = notes
            self.localModel = localModel
            self.modelDownloaded = modelDownloaded
            self.modelFitsMemory = modelFitsMemory
            self.macIsCapable = macIsCapable
            self.choice = choice
            self.consent = consent
            self.serverURL = serverURL
            self.writerAsked = writerAsked
            self.notesChoiceCoversActions = notesChoiceCoversActions
            self.isMacModelReleased = isMacModelReleased
        }
    }

    /// What the caller does for one job. `.offerDownload`, `.chooseWriter` and `.needsWriter` leave
    /// `actions_status = 'needsWriter'` and start no process; only `.claude`, `.localModel` and `.server`
    /// name a writer that runs.
    enum Decision: Equatable, Sendable {
        /// Claude writes through `ProviderRunner` (feature `.meetingsActions`), never another writer.
        case claude
        /// The local actions model writes through `LLMLease` (`background`). Never the 4B.
        case localModel(LLMModel)
        /// R1: the Mac can run the actions model but it is not downloaded. Show the download offer with its
        /// size; Claude and My server are the alternatives. Nothing downloads without the click.
        case offerDownload(LLMModel)
        /// D8: no writer is chosen and there is nothing to download: show the writer choice (Claude, My server, or
        /// the model that is already on this Mac).
        case chooseWriter
        /// The user's own server on this Mac, at an address that passed the loopback check.
        case server(URL)
        /// No writer chosen or the chosen writer is not usable: nothing runs, `actions_status = 'needsWriter'`.
        case needsWriter
        /// No consent (D11): nothing runs.
        case noProcess
    }

    static func decide(_ input: Input) -> Decision {
        guard input.consent else { return .noProcess }

        switch input.choice {
        case .claude:
            return .claude
        case .server:
            guard let address = input.serverURL.flatMap(ActionsServerAddress.validated) else {
                return .needsWriter
            }
            return .server(address)
        case .thisMac:
            guard input.isMacModelReleased else { return askForWriter(input) }
            guard input.macIsCapable, input.modelFitsMemory else { return .needsWriter }
            return actionsModel(input)
        case .none:
            if input.notes == .claude { return input.notesChoiceCoversActions ? .claude : .needsWriter }
            // A file on the disk enables nothing: without a choice only the download is offered.
            guard input.isMacModelReleased, input.macIsCapable, input.modelFitsMemory, !hasActionsModel(input) else {
                return askForWriter(input)
            }
            return actionsModel(input)
        }
    }

    /// The writer choice, and after "Not now" only the paused state (I7).
    private static func askForWriter(_ input: Input) -> Decision {
        input.writerAsked ? .needsWriter : .chooseWriter
    }

    /// The actions model and no other one is on this Mac.
    private static func hasActionsModel(_ input: Input) -> Bool {
        input.localModel?.id == LLMModelCatalog.actionsModel.id && input.modelDownloaded
    }

    /// For a Mac that can run the actions model.
    private static func actionsModel(_ input: Input) -> Decision {
        let model = LLMModelCatalog.actionsModel
        if hasActionsModel(input) { return .localModel(model) }
        return input.writerAsked ? .needsWriter : .offerDownload(model)
    }
}
