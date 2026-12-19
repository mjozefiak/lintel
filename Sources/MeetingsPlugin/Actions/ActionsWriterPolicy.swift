import Foundation
import LintelSpeech

/// Who looks for the actions of one meeting (spec `.ai/specs/2026-12-09-post-meeting-actions.md`, "Writer
/// (D8)" and step 1.6; owner decisions D8, R1, D22 and I7).
///
/// Pure: reads no setting, starts no process, downloads nothing and touches no file. `decide(_:)` takes one
/// `Input`, built fresh for the job from the meeting's notes row, the catalog, the disk and the settings; the
/// same input always gives the same decision. The job never switches to another writer by itself: a decision
/// that names no writer leaves `actions_status = 'needsWriter'` and runs nothing.
///
/// The rules, in order:
/// 1. No consent (D11): nothing runs — `.noProcess`.
/// 2. Notes written by Claude (`notes_provider = 'claude-code'`): `.claude` through the provider runner. The
///    local model, the memory, the user's choice and the server are not consulted (the notes choice is the
///    consent for actions too).
/// 3. Notes written on this Mac with the actions model installed, downloaded and fitting the memory of a
///    capable Mac: `.localModel`. Only `LLMModelCatalog.actionsModel` (Qwen3.6-35B-A3B) is ever chosen; the
///    4B is never used for actions (D8).
/// 4. Otherwise the user's explicit choice in `plugins.meetings.actionsWriter`:
///    - `claude`: `.claude` (consent for actions only, D11);
///    - `server`: `.server` for a loopback address (`ActionsServerAddress`), or `.needsWriter` when the
///      address is missing or is not on this Mac — never another writer.
/// 5. With no choice:
///    - a Mac that can run the actions model but has not downloaded it: `.offerDownload` (R1): the download
///      with its size is offered first and nothing downloads without the click;
///    - a Mac too weak for the actions model (or a model that does not fit its memory): `.chooseWriter`, the
///      D8 choice (Claude or My server), or `.needsWriter` once the user answered "Not now"
///      (`plugins.meetings.actionsWriterAsked`, I7), after which only the paused state remains.
enum ActionsWriterPolicy {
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
        /// Unset, `notes` (the default), an unknown value or no choice yet.
        case none

        /// Reads the stored string. Only `claude` and `server` name a writer; every other value is `.none`,
        /// so a hand-edited value never picks a writer.
        init(stored: String?) {
            switch stored {
            case "claude": self = .claude
            case "server": self = .server
            default: self = .none
            }
        }
    }

    /// Everything the decision depends on, as facts of one job.
    struct Input: Equatable, Sendable {
        /// Where this meeting's notes were written.
        var notes: NotesSource
        /// The local model resolved for actions (`plugins.meetings.actionsModel` in the catalog, the catalog's
        /// actions model when unset); `nil` when no local model is present.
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

        init(
            notes: NotesSource,
            localModel: LLMModel? = LLMModelCatalog.actionsModel,
            modelDownloaded: Bool = false,
            modelFitsMemory: Bool = true,
            macIsCapable: Bool = true,
            choice: UserChoice = .none,
            consent: Bool = true,
            serverURL: URL? = nil,
            writerAsked: Bool = false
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
        /// D8: the Mac is too weak for the actions model and no writer is chosen yet. Show the writer choice
        /// (Claude or My server).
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
        if input.notes == .claude { return .claude }

        let model = LLMModelCatalog.actionsModel
        let localReady =
            input.localModel?.id == model.id && input.modelDownloaded && input.modelFitsMemory
            && input.macIsCapable
        if localReady { return .localModel(model) }

        switch input.choice {
        case .claude:
            return .claude
        case .server:
            guard let address = input.serverURL.flatMap(ActionsServerAddress.validated) else {
                return .needsWriter
            }
            return .server(address)
        case .none:
            guard input.macIsCapable, input.modelFitsMemory else {
                return input.writerAsked ? .needsWriter : .chooseWriter
            }
            return input.writerAsked ? .needsWriter : .offerDownload(model)
        }
    }
}
