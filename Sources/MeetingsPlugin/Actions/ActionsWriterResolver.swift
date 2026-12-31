import Foundation
import LintelProviders
import LintelSpeech
import LintelUI

/// Builds the input of `ActionsWriterPolicy` for one meeting from the settings and the disk, and turns its decision
/// into the writer of a job. It keeps nothing: every question reads again.
struct ActionsWriterResolver: Sendable {
    let settings: MeetingsSettings
    /// The release gate.
    let isReleased: Bool
    /// The GGUF file of a downloaded model, or `nil`. Never downloads.
    let modelFile: @Sendable (LLMModel) async -> URL?
    /// What the choice of Claude for the notes allows for the actions.
    var notesConsent = ClaudeNotesConsent.current
    var isMacModelReleased = ActionsWriterPolicy.isMacModelReleased

    /// `notes_provider` of a meeting's row; `nil` for a provider this build does not know, which gets no job.
    static func notes(provider: String?) -> ActionsWriterPolicy.NotesSource? {
        switch provider {
        case nil: .local
        case ProviderID.claudeCode.rawValue: .claude
        default: nil
        }
    }

    /// The settings that name the writer of a meeting's actions. A job keeps them as they were when it was queued and
    /// ends when they are others: it never goes on with a writer the user chose in the meantime.
    struct Choice: Equatable, Sendable {
        /// Claude and the model of the actions, when Claude is the writer.
        var claude: NotesProviderSelection?
        /// `plugins.meetings.actionsWriter`; `.none` without a choice.
        var writer = ActionsWriterPolicy.UserChoice.none
        /// The server's address, when the server is the writer.
        var server: URL?
        /// The model the user chose there.
        var serverModel: ActionsServerModel?
    }

    func choice(for notes: ActionsWriterPolicy.NotesSource) -> Choice {
        let writer = settings.actionsWriterChoice
        // Without a choice, notes by Claude name the writer: Claude, while it is still chosen for the notes. The model
        // is the actions' own, never the notes' one.
        if writer == .none, notes == .claude {
            let isClaude = settings.notesProviderSelection?.provider == .claudeCode
            return Choice(claude: isClaude ? ActionsWriterPolicy.claudeSelection : nil)
        }
        return Choice(
            claude: writer == .claude ? ActionsWriterPolicy.claudeSelection : nil, writer: writer,
            server: writer == .server ? settings.actionsServerURL : nil,
            serverModel: writer == .server ? settings.actionsServerModel : nil)
    }

    /// The policy's answer now. The model's file is looked for first, so every setting is read after that wait.
    func decision(for notes: ActionsWriterPolicy.NotesSource) async -> ActionsWriterPolicy.Decision {
        let model = settings.actionsModel
        let isDownloaded = await modelFile(model) != nil
        let choice = settings.actionsWriterChoice
        // With a choice for actions, the choice is the consent. Without one: for notes by Claude the choice of Claude
        // for the notes is asked for and, where it covers the actions (`notesConsent`), is the consent, so it ends
        // with that choice; for notes written on this Mac nothing leaves it, and the switch is the rest.
        let hasConsent =
            choice != .none || notes == .local || settings.notesProviderSelection?.provider == .claudeCode
        let canRun = settings.canRunActionsModel
        return ActionsWriterPolicy.decide(
            ActionsWriterPolicy.Input(
                notes: notes, localModel: model, modelDownloaded: isDownloaded, modelFitsMemory: canRun,
                macIsCapable: canRun, choice: choice,
                consent: isReleased && settings.actionsEnabled && hasConsent, serverURL: settings.actionsServerURL,
                writerAsked: settings.actionsWriterAsked,
                notesChoiceCoversActions: settings.notesChoiceCoversActions(notesConsent),
                isMacModelReleased: isMacModelReleased))
    }

    /// `nil` for a decision that names no writer.
    func writer(for decision: ActionsWriterPolicy.Decision, notes: ActionsWriterPolicy.NotesSource) -> ActionsWriter? {
        switch decision {
        case .claude:
            if notes == .claude, settings.actionsWriterChoice == .none {
                choice(for: notes).claude.map(ActionsWriter.provider)
            } else {
                .provider(ActionsWriterPolicy.claudeSelection)
            }
        case .localModel(let model): .localModel(model)
        case .server(let url): .server(url, model: settings.actionsServerModel)
        case .offerDownload, .chooseWriter, .needsWriter, .noProcess: nil
        }
    }

    func writer(for notes: ActionsWriterPolicy.NotesSource) async -> ActionsWriter? {
        writer(for: await decision(for: notes), notes: notes)
    }
}
