import Foundation
import LintelProviders
import LintelSpeech

/// Builds the input of `ActionsWriterPolicy` for one meeting from the settings and the disk, and turns its decision
/// into the writer of a job. It keeps nothing: every question reads again.
struct ActionsWriterResolver: Sendable {
    let settings: MeetingsSettings
    /// The release gate.
    let isReleased: Bool
    /// The GGUF file of a downloaded model, or `nil`. Never downloads.
    let modelFile: @Sendable (LLMModel) async -> URL?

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
        /// The Claude model, when Claude is the writer.
        var claude: NotesProviderSelection?
        /// `plugins.meetings.actionsWriter`; `.none` for notes by Claude, which it says nothing about.
        var writer = ActionsWriterPolicy.UserChoice.none
        /// The server's address, when the server is the writer.
        var server: URL?
    }

    func choice(for notes: ActionsWriterPolicy.NotesSource) -> Choice {
        switch notes {
        case .claude: return Choice(claude: settings.notesProviderSelection)
        case .local:
            let writer = settings.actionsWriterChoice
            return Choice(
                claude: writer == .claude ? settings.actionsClaudeSelection : nil, writer: writer,
                server: writer == .server ? settings.actionsServerURL : nil)
        }
    }

    /// The policy's answer now. The model's file is looked for first, so every setting is read after that wait.
    func decision(for notes: ActionsWriterPolicy.NotesSource) async -> ActionsWriterPolicy.Decision {
        let model = settings.actionsModel
        let isDownloaded = notes == .local ? await modelFile(model) != nil : false
        // Notes by Claude: choosing Claude for notes is the consent (D11), so it ends with that choice. Notes written
        // on this Mac: nothing leaves it without the user's own `claude` choice, and the switch is the rest.
        let hasConsent = notes == .local || settings.notesProviderSelection?.provider == .claudeCode
        let canRun = settings.canRunActionsModel
        return ActionsWriterPolicy.decide(
            ActionsWriterPolicy.Input(
                notes: notes, localModel: model, modelDownloaded: isDownloaded, modelFitsMemory: canRun,
                macIsCapable: canRun, choice: settings.actionsWriterChoice,
                consent: isReleased && settings.actionsEnabled && hasConsent, serverURL: settings.actionsServerURL,
                writerAsked: settings.actionsWriterAsked))
    }

    /// `nil` for a decision that names no writer.
    func writer(for decision: ActionsWriterPolicy.Decision, notes: ActionsWriterPolicy.NotesSource) -> ActionsWriter? {
        switch decision {
        case .claude:
            switch notes {
            case .claude: settings.notesProviderSelection.map(ActionsWriter.provider)
            case .local: .provider(settings.actionsClaudeSelection)
            }
        case .localModel(let model): .localModel(model)
        case .server(let url): .server(url)
        case .offerDownload, .chooseWriter, .needsWriter, .noProcess: nil
        }
    }

    func writer(for notes: ActionsWriterPolicy.NotesSource) async -> ActionsWriter? {
        writer(for: await decision(for: notes), notes: notes)
    }
}
