import Foundation
import LintelKit
import LintelSpeech
import LintelUI

/// The main window's banner of Settings → Meetings (prototype `set-meetings`, spec step 5.2).
extension MeetingsPlugin {
    /// `.recording` while audio is captured; `.processing` while a session is finishing (also one that outlives a
    /// switch-off), a resumed meeting is transcribed or notes are written. `nil` when nothing runs.
    public var busyReason: BusyReason? {
        let controllers = [controller, lingeringController].compactMap { $0 }
        if let reason = controllers.lazy.compactMap(\.busyReason).first(where: { $0 == .recording }) { return reason }
        if controllers.contains(where: { $0.busyReason != nil }) || library.isProcessing || notes.isBusy {
            return .processing
        }
        return nil
    }

    /// The shell reads it only while the plugin is active and while the view draws, so it only reads: the speech
    /// model's place and the microphone are re-read on activation, when the pane appears and when Lintel becomes
    /// the active app, and a change signals `resultsChanged`. A denied microphone is listed by the shell's
    /// derivation and counted in the title's number (`ThingsToDo`); System Audio Recording cannot be read and is
    /// never counted (spec 2.2).
    public var settingsStatus: SettingsStatus? {
        let model = ui.model
        let library = library
        // The plugin's own change signal: resultsChanged, the Notes and Actions sources, and `actionsRelay`.
        let changed = self.changed
        let denied = ThingsToDo.deniedPermissions(
            requiredPermissions, countedByPlugin: model.microphone == .notDetermined ? [.microphone] : [],
            reader: context.permissions)
        let notesOn = settings.notesEnabled
        // The engine the next recording uses (`MeetingEngineRouting`): Whisper when the languages need it and it is
        // installed (then the chosen model's own state does not matter), else the chosen model, and the language
        // Whisper is missing for.
        let chosen = model.speech.package
        let route = MeetingEngineRouting.decide(
            selected: chosen, selection: context.speechLanguages.current(), whisperInstalled: model.whisperInstalled)
        let switchesToWhisper = route.engine == .whisper && chosen.id != ModelCatalog.whisperLargeV3Turbo.id
        let base = Self.settingsStatus(
            location: model.speech.location, microphone: model.microphone, library: library.status,
            modelTitle: switchesToWhisper ? ModelCatalog.whisperLargeV3Turbo.title : chosen.title,
            packageID: chosen.id, deniedPermissions: denied, usesWhisperInstead: switchesToWhisper,
            missingWhisperLanguage: route.missingWhisperLanguage,
            localNotes: notesOn && model.provider.isLocal ? model.provider.actionsReach : nil,
            allowMicrophone: { await model.requestMicrophoneAccess() },
            retryLibrary: {
                await library.openInBackground()
                changed()
            })
        // Notes written by a provider: its states (not found, not signed in, a failed job, ...) come before the
        // recording's own "things to do" only when they need attention; Ready and "writing" give way to those.
        guard ProviderChoiceModel.surfacesProvider(notesEnabled: notesOn, isLocal: model.provider.isLocal), let base,
            library.status == .ready || library.status == .closed,
            let chosen = model.provider.chosen, let provider = model.provider.model
        else { return base }
        let banner = ProviderStatusBanner.status(
            ProviderBannerInput(
                providerName: chosen.displayName, recipient: chosen.recipient, modelName: provider.displayName,
                check: model.provider.check, failure: model.provider.failure, jobRunning: model.provider.jobRunning,
                actionsSend: model.provider.actionsReach.sends),
            actions: model.provider.bannerActions)
        if banner.level == .attention || banner.level == .error { return banner }
        return base.level == .ok || settings.qaProviderScenario != nil ? banner : base
    }

    /// The banner ids of the plugin's own actions.
    nonisolated static let allowMicrophoneActionID = "allowMicrophone"
    nonisolated static let retryLibraryActionID = "retry"

    /// Most important first: a library that cannot be opened (nothing can be recorded; Try Again, nothing is
    /// deleted), then what recording needs: a microphone macOS has not asked about yet and the speech model
    /// ("N things to do" with one "Fix Next" button, as in the prototype), then Whisper for a language the
    /// standard model cannot transcribe (spec `2026-11-23-automatic-language-detection`, Banner). The speaker model
    /// is optional and not counted: finishing falls back to one speaker without it. `deniedPermissions` is how many
    /// denied required permissions the shell adds to the detail; the number in the title counts them too.
    ///
    /// - Parameters:
    ///   - usesWhisperInstead: the languages switch the recording to an installed Whisper, so the chosen model's
    ///     own state does not stop it; `modelTitle` is then Whisper's.
    ///   - missingWhisperLanguage: a language in play that needs Whisper while Whisper is not installed and the
    ///     standard model is chosen. One more thing to do; its detail and "Get It in Models" show once nothing
    ///     before it is left.
    ///   - localNotes: notes are written on this Mac, and where the actions take such a meeting; `nil` without such
    ///     notes. Ready then says what is true of that.
    static func settingsStatus(
        location: ModelLocation,
        microphone: MicrophoneAccess,
        library: MeetingsLibrary.Status,
        modelTitle: String,
        packageID: String,
        deniedPermissions: Int = 0,
        usesWhisperInstead: Bool = false,
        missingWhisperLanguage: String? = nil,
        // The language Lintel's interface is shown in, as the Languages sheet names languages, not the Mac's region.
        locale: Locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en"),
        localNotes: ActionsReach? = nil,
        allowMicrophone: @escaping @MainActor @Sendable () async -> Void,
        retryLibrary: @escaping @MainActor @Sendable () async -> Void
    ) -> SettingsStatus? {
        if let paused = pausedStatus(library, retry: retryLibrary) { return paused }
        let needsModel = !usesWhisperInstead && location.folder == nil
        let needsMicrophone = microphone == .notDetermined
        let getModel = SettingsStatusAction(
            title: LocalizedStringResource(
                "Get It in Models", comment: "Settings banner button: opens the Models pane on the missing model"),
            destination: .models(packageID: packageID))
        let title = ThingsToDo.title(
            (needsModel ? 1 : 0) + (needsMicrophone ? 1 : 0) + (missingWhisperLanguage == nil ? 0 : 1)
                + deniedPermissions)
        switch (needsModel, needsMicrophone) {
        case (true, true):
            // One button: the microphone first (it asks only on this click), then the banner offers the model.
            return SettingsStatus(
                level: .attention, title: title,
                detail: LocalizedStringResource(
                    "Allow the microphone and get the speech model.",
                    comment: "Settings banner detail: the microphone was not asked yet and the speech model is missing"
                ),
                fix: [
                    SettingsStatusAction(
                        title: LocalizedStringResource(
                            "Fix Next", comment: "Settings banner button: fixes the first of several things to do"),
                        destination: .plugin(id: allowMicrophoneActionID, perform: allowMicrophone))
                ])
        case (true, false):
            let detail: LocalizedStringResource
            if case .customFolderUnavailable = location {
                detail = LocalizedStringResource(
                    "The speech model’s folder isn’t available.",
                    comment: "Settings → Meetings banner detail: the folder the user chose for the speech model is gone"
                )
            } else {
                detail = LocalizedStringResource(
                    "The speech model isn’t installed.", comment: "Settings banner detail: the speech model is missing")
            }
            return SettingsStatus(level: .attention, title: title, detail: detail, fix: [getModel])
        case (false, true):
            return SettingsStatus(
                level: .attention, title: title,
                detail: LocalizedStringResource(
                    "Allow the microphone so Lintel can hear the meeting.",
                    comment: "Settings → Meetings banner detail: macOS has not asked for the microphone yet"),
                fix: [
                    SettingsStatusAction(
                        title: LocalizedStringResource(
                            "Allow Microphone", comment: "Button that asks for microphone access"),
                        destination: .plugin(id: allowMicrophoneActionID, perform: allowMicrophone))
                ])
        case (false, false) where missingWhisperLanguage != nil:
            let code = missingWhisperLanguage ?? ""
            let name = locale.localizedString(forLanguageCode: code) ?? code
            return SettingsStatus(
                level: .attention, title: title,
                detail: LocalizedStringResource(
                    "Get Whisper to transcribe \(name)",
                    comment:
                        "Settings → Meetings and Dictation banner detail: a listed language needs the Whisper model, which is not installed; the argument is the language's name"
                ),
                fix: [
                    SettingsStatusAction(
                        title: LocalizedStringResource(
                            "Get It in Models",
                            comment: "Settings banner button: opens the Models pane on the missing model"),
                        destination: .models(packageID: ModelCatalog.whisperLargeV3Turbo.id))
                ])
        case (false, false) where localNotes != nil:
            return SettingsStatus(
                level: .ok,
                title: LocalizedStringResource("Ready", comment: "Settings banner level, spoken"),
                detail: localNotesDetail(localNotes ?? .off))
        case (false, false):
            return SettingsStatus(
                level: .ok,
                title: LocalizedStringResource("Ready", comment: "Settings banner level, spoken"),
                detail: LocalizedStringResource(
                    "Speech model: \(modelTitle).",
                    comment: "Settings → Meetings banner detail when recording is ready: the speech model's name"))
        }
    }

    /// What stays on the Mac when the notes are written here. "Nothing is sent" only while there are no actions: an
    /// approved action can go to another app, and Claude finds them without any click.
    private static func localNotesDetail(_ actions: ActionsReach) -> LocalizedStringResource {
        switch actions {
        case .off:
            LocalizedStringResource(
                "Notes are written on this Mac. Nothing is sent anywhere.",
                comment: "Settings → Meetings banner detail when notes are written by the built-in model")
        case .claude:
            LocalizedStringResource(
                "Notes are written on this Mac. Claude finds actions: the meeting’s text goes to Anthropic.",
                comment: "Settings → Meetings banner detail: built-in notes, and Claude finds the actions")
        case .noWriterOutside, .server:
            LocalizedStringResource(
                "Notes are written on this Mac.",
                comment: "Settings → Meetings banner detail: built-in notes, with actions on and not found by Claude")
        }
    }

    /// The library is locked or broken: recording cannot start, nothing was deleted.
    private static func pausedStatus(
        _ library: MeetingsLibrary.Status, retry: @escaping @MainActor @Sendable () async -> Void
    ) -> SettingsStatus? {
        let detail: LocalizedStringResource
        switch library {
        case .unavailable:
            detail = LocalizedStringResource(
                "Lintel can’t read the library’s key. Nothing was deleted.",
                comment: "Settings → Meetings banner detail when the library key cannot be read")
        case .failed:
            detail = LocalizedStringResource(
                "The library couldn’t be opened. Nothing was deleted.",
                comment: "Settings → Meetings banner detail when the library database cannot be opened")
        case .closed, .ready:
            return nil
        }
        return SettingsStatus(
            level: .error,
            title: LocalizedStringResource(
                "Meetings are paused", comment: "Settings → Meetings banner when the library cannot be opened"),
            detail: detail,
            fix: [
                SettingsStatusAction(
                    title: LocalizedStringResource(
                        "Try Again (meetings library)", defaultValue: "Try Again",
                        comment: "Settings → Meetings banner button that opens the library again"),
                    destination: .plugin(id: retryLibraryActionID, perform: retry))
            ])
    }
}
