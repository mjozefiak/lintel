import Foundation
import LintelKit
import LintelProviders
import LintelSpeech

/// `plugins.meetings.*` (a protected contract from the release that ships it, `BACKWARD_COMPATIBILITY.md` §3).
/// Every key is declared here and nowhere else. `plugins.meetings.enabled` belongs to the host.
struct MeetingsSettings: Sendable {
    enum Key {
        static let speechModel = "speechModel"
        static let speechModelFolder = "speechModelFolder"
        static let diarizationModelFolder = "diarizationModelFolder"
        static let inputDevice = "inputDevice"
        static let inputDeviceName = "inputDeviceName"
        static let voiceProcessing = "voiceProcessing"
        static let systemAudio = "systemAudio"
        static let diarization = "diarization"
        static let consentReminder = "consentReminder"
        static let notesEnabled = "notesEnabled"
        static let builtInLLMModel = "builtInLLMModel"
        static let notesProvider = "notesProvider"
        static let notesProviderModel = "notesProviderModel"
        static let notesProviderBinary = "notesProviderBinary"
        static let qaProviderStatus = "qaProviderStatus"
        static let qaProviderScenario = "qaProviderScenario"
        static let qaAccountName = "qaAccountName"
        static let qaProviderBinary = "qaProviderBinary"
        static let qaNotesDownload = "qaNotesDownload"
        static let qaAudio = "qaAudio"
        static let qaMicWAV = "qaMicWAV"
        static let qaSystemWAV = "qaSystemWAV"
        static let qaSpoolDirectory = "qaSpoolDir"
        static let notesChunkTokens = "notesChunkTokens"
        static let notesReduceInputTokens = "notesReduceInputTokens"
        static let suggestMeetings = "suggestMeetings"
        static let suggestMutedBundleIDs = "suggestMutedBundleIDs"
        static let suggestExtraBundleIDs = "suggestExtraBundleIDs"
        static let retentionDays = "retentionDays"
        static let orphanAudioDays = "orphanAudioDays"
        static let keepAudio = "keepAudio"
        static let keptAudioDays = "keptAudioDays"
        static let selfName = "selfName"
        static let namesFromConversation = "namesFromConversation"
        static let actionsEnabled = "actionsEnabled"
        static let actionsWriter = "actionsWriter"
        static let actionsServerURL = "actionsServerURL"
        static let actionsModel = "actionsModel"
        static let actionsWriterAsked = "actionsWriterAsked"
    }

    static let defaultSpeechModel = "parakeet-ultra"
    static let defaultRetentionDays = 90
    static let defaultOrphanAudioDays = 7
    static let defaultKeptAudioDays = 30
    static let defaultNotesChunkTokens = 3_000
    static let defaultNotesReduceInputTokens = 4_500
    /// Choices in Settings; 0 keeps meetings until the user deletes them.
    static let retentionDayChoices = [7, 30, 90, 180, 365, 0]

    private let settings: PluginSettings
    private let physicalMemory: UInt64

    init(_ settings: PluginSettings, physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        self.settings = settings
        self.physicalMemory = physicalMemory
    }

    // MARK: Speech and audio

    var speechModelID: String { settings.string(Key.speechModel) ?? Self.defaultSpeechModel }

    /// A folder the user downloaded the speech model into by hand.
    var speechModelFolder: URL? {
        guard let path = settings.string(Key.speechModelFolder), !path.isEmpty else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// A folder the user downloaded the diarization model into by hand.
    var diarizationModelFolder: URL? {
        guard let path = settings.string(Key.diarizationModelFolder), !path.isEmpty else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// The input device's UID; `nil` follows the system's input.
    var inputDevice: String? {
        guard let uid = settings.string(Key.inputDevice), !uid.isEmpty else { return nil }
        return uid
    }

    /// Capture system audio (the remote side of a call) next to the microphone; off records the microphone only.
    var systemAudio: Bool { settings.bool(Key.systemAudio, default: true) }
    var voiceProcessing: Bool { settings.bool(Key.voiceProcessing, default: false) }
    var diarization: Bool { settings.bool(Key.diarization, default: true) }
    var consentReminder: Bool { settings.bool(Key.consentReminder, default: true) }

    // MARK: Notes

    /// Automatic notes after each meeting, written by the built-in model on this Mac unless the user chose a provider.
    /// On by default since issue #252 (owner decision 2026-11-24); an install from before keeps its old value `false`
    /// (`NotesDefaultMigration` in `LintelApp` pins it). The model is never downloaded without a click.
    static let defaultNotesEnabled = true

    var notesEnabled: Bool { settings.bool(Key.notesEnabled, default: Self.defaultNotesEnabled) }

    /// Names said in the conversation become speaker names (spec `2026-11-25-meeting-speaker-names`, owner decision
    /// Q5): on by default. It works only together with `notesEnabled` (the pass uses the notes' own writer, and
    /// without notes no model is loaded just for names), so it never widens what the notes switch allows to leave
    /// the Mac. Settings → Meetings → Speaker names → "From the conversation" (step 1.6), inactive while notes
    /// are off.
    static let defaultNamesFromConversation = true

    var namesFromConversation: Bool {
        settings.bool(Key.namesFromConversation, default: Self.defaultNamesFromConversation)
    }

    /// Lintel looks for follow-ups after each meeting (spec `2026-12-09-post-meeting-actions`, owner decision D4): on
    /// by default. It does nothing while `ActionsReleaseGate` is off and has no control in Settings yet.
    static let actionsEnabledByDefault = true

    var actionsEnabled: Bool { settings.bool(Key.actionsEnabled, default: Self.actionsEnabledByDefault) }

    /// `plugins.meetings.actionsWriter` (`notes`, the default, `claude` or `server`; D8): who looks for the actions of
    /// notes written on this Mac. Anything else reads as no choice, so a hand-edited value never picks a writer.
    var actionsWriterChoice: ActionsWriterPolicy.UserChoice {
        ActionsWriterPolicy.UserChoice(stored: settings.string(Key.actionsWriter))
    }

    /// The choice of the writer card (D8). For `claude` it is the consent for actions only (D11).
    func setActionsWriterChoice(_ choice: ActionsWriterPolicy.UserChoice) {
        switch choice {
        case .claude: settings.set("claude", for: Key.actionsWriter)
        case .server: settings.set("server", for: Key.actionsWriter)
        case .none: settings.removeValue(for: Key.actionsWriter)
        }
    }

    /// "My server" for actions, on this Mac only (D22 = A): `nil` when unset or when the stored text is anything else.
    var actionsServerURL: URL? {
        settings.string(Key.actionsServerURL).flatMap(ActionsServerAddress.parse)
    }

    /// Saves the address when it is on this Mac; empty text removes it. `false`, and nothing changes, otherwise.
    @discardableResult
    func setActionsServerURL(_ text: String) -> Bool {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            settings.removeValue(for: Key.actionsServerURL)
            return true
        }
        guard let url = ActionsServerAddress.parse(text) else { return false }
        settings.set(url.absoluteString, for: Key.actionsServerURL)
        return true
    }

    /// `plugins.meetings.actionsModel`, the local actions model. There is one (D8), so any other stored id reads as it.
    var actionsModel: LLMModel {
        let model = LLMModelCatalog.actionsModel
        return settings.string(Key.actionsModel).flatMap { $0 == model.id ? model : nil } ?? model
    }

    /// Whether this Mac has the memory the actions model needs.
    var canRunActionsModel: Bool { physicalMemory >= UInt64(actionsModel.minimumMemoryBytes) }

    /// The user answered "Not now" to the writer choice (I7): it is not asked again.
    var actionsWriterAsked: Bool { settings.bool(Key.actionsWriterAsked, default: false) }

    func setActionsWriterAsked() { settings.set(true, for: Key.actionsWriterAsked) }

    /// Erase Data: the writer of the actions, its server and model, and "Not now". The choice of Claude is a consent,
    /// so it goes like the notes provider.
    func clearActionsWriter() {
        for key in [Key.actionsWriter, Key.actionsServerURL, Key.actionsModel, Key.actionsWriterAsked] {
            settings.removeValue(for: key)
        }
    }

    /// The Claude model a job of the actions uses when the notes did not name one (notes written on this Mac, "Use
    /// Claude" chosen for actions): the one stored for notes if it is still offered, else the provider's default.
    var actionsClaudeSelection: NotesProviderSelection {
        let descriptor = ProviderDescriptor.claudeCode
        if let chosen = notesProviderSelection, chosen.provider == descriptor.id { return chosen }
        let stored = settings.string(Key.notesProviderModel)
        let model =
            stored.flatMap { id in descriptor.models.contains { $0.id == id } ? id : nil } ?? descriptor.defaultModelID
        return NotesProviderSelection(provider: descriptor.id, model: model)
    }

    /// The built-in notes model; the default one (the smallest) when none is chosen, the stored id left the
    /// catalog or the model no longer fits this Mac's memory.
    var builtInLLMModel: LLMModel {
        let offered = LLMModelCatalog.available(physicalMemory: physicalMemory)
        return settings.string(Key.builtInLLMModel).flatMap { LLMModelCatalog.model(id: $0) }
            .flatMap { model in offered.contains { $0.id == model.id } ? model : nil } ?? LLMModelCatalog.defaultModel
    }

    /// The external provider the user chose to write the notes, or `nil` for the built-in model (the default).
    /// Choosing a provider is the consent: a transcript leaves the Mac only while this is not `nil`. Read fresh
    /// on every call. A missing, empty, unknown or malformed value, and a model that the provider does not offer (the hidden Haiku, a typed id), is `nil`, never a guess: it means the built-in
    /// model, and `ProviderRunner` starts nothing for it (owner decision 2026-11-20; no UI yet).
    var notesProviderSelection: NotesProviderSelection? {
        guard let id = settings.string(Key.notesProvider), !id.isEmpty,
            let descriptor = Self.knownProviders.first(where: { $0.id.rawValue == id }),
            let model = settings.string(Key.notesProviderModel), ProviderDescriptor.isValidModelID(model),
            descriptor.models.contains(where: { $0.id == model })
        else { return nil }
        return NotesProviderSelection(provider: descriptor.id, model: model)
    }

    /// The providers this build knows (the descriptors of `LintelProviders`); an id outside the list is "not chosen".
    static let knownProviders: [ProviderDescriptor] = [.claudeCode]

    /// The stored model is not the one in use: it left the catalog or does not fit this Mac's memory (the
    /// settings pane says so; the stored value stays, so it applies again on a Mac that fits it).
    var builtInLLMModelWasReplaced: Bool {
        guard let stored = settings.string(Key.builtInLLMModel) else { return false }
        return stored != builtInLLMModel.id
    }

    /// The models this Mac has the memory for; the default one alone when none qualifies.
    var offeredLLMModels: [LLMModel] {
        let offered = LLMModelCatalog.available(physicalMemory: physicalMemory)
        return offered.isEmpty ? [LLMModelCatalog.defaultModel] : offered
    }

    var notesChunkTokens: Int {
        max(1, settings.integer(Key.notesChunkTokens, default: Self.defaultNotesChunkTokens))
    }

    var notesReduceInputTokens: Int {
        max(1, settings.integer(Key.notesReduceInputTokens, default: Self.defaultNotesReduceInputTokens))
    }

    // MARK: Your name

    /// The longest name the field accepts.
    static let maximumSelfNameLength = 60

    /// Why a typed name is not saved.
    enum SelfNameError: Error, Equatable, Sendable {
        /// A word the notes cannot use as a person ("I", "Speaker 1", "On"; `NotesGuard.isGenericLabel`).
        case generic
        case tooLong
    }

    /// The name of the person who records, as the notes call them; empty when unset. Read through the same
    /// validation as a save, so a hand-edited preference cannot put a generic word or a long text in the prompt.
    var selfName: String {
        guard let stored = settings.string(Key.selfName),
            case .success(let name) = Self.validatedSelfName(stored)
        else { return "" }
        return name
    }

    /// The trimmed name, or the reason it is rejected. Empty is valid: it clears the setting.
    static func validatedSelfName(_ text: String) -> Result<String, SelfNameError> {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return .success("") }
        if name.count > maximumSelfNameLength { return .failure(.tooLong) }
        if NotesGuard.isGenericLabel(name) { return .failure(.generic) }
        return .success(name)
    }

    /// Saves the name when it passes `validatedSelfName(_:)`; an empty one removes the setting. A rejected
    /// name changes nothing.
    @discardableResult
    func setSelfName(_ text: String) -> Result<String, SelfNameError> {
        let result = Self.validatedSelfName(text)
        if case .success(let name) = result {
            if name.isEmpty { settings.removeValue(for: Key.selfName) } else { settings.set(name, for: Key.selfName) }
        }
        return result
    }

    // MARK: Meeting suggestions

    var suggestMeetings: Bool { settings.bool(Key.suggestMeetings, default: false) }
    /// Read through the validation, so a hand-edited preference cannot put junk or an endless list in the
    /// detector.
    var suggestMutedBundleIDs: [String] {
        Self.sanitized(settings.stringArray(Key.suggestMutedBundleIDs), minimumDots: 1, limit: Self.maximumMutedApps)
    }
    var suggestExtraBundleIDs: [String] {
        Self.sanitized(settings.stringArray(Key.suggestExtraBundleIDs), minimumDots: 2, limit: Self.maximumExtraApps)
    }

    /// More than this many added apps is not a list a person edits by hand.
    static let maximumExtraApps = 50
    static let maximumMutedApps = 100

    /// A reverse-DNS identifier: ASCII letters, digits, `.`, `-` and `_`, at least `minimumDots` dots (two for
    /// an added app, so `com.apple` does not match every Apple app), no empty label, at most 255 characters.
    static func isValidBundleID(_ text: String, minimumDots: Int = 2) -> Bool {
        guard !text.isEmpty, text.count <= 255, !text.hasPrefix("."), !text.hasSuffix("."),
            !text.contains(".."), text.filter({ $0 == "." }).count >= minimumDots
        else { return false }
        return text.unicodeScalars.allSatisfy {
            ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains(Character($0))))
                || $0 == "." || $0 == "-" || $0 == "_"
        }
    }

    private static func sanitized(_ ids: [String]?, minimumDots: Int, limit: Int) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for id in ids ?? [] where isValidBundleID(id, minimumDots: minimumDots) {
            guard seen.insert(id.lowercased()).inserted else { continue }
            result.append(id)
            if result.count == limit { break }
        }
        return result
    }

    // MARK: Retention

    /// 0 means unlimited; a negative stored value counts as the default.
    var retentionDays: Int {
        let days = settings.integer(Key.retentionDays, default: Self.defaultRetentionDays)
        return days < 0 ? Self.defaultRetentionDays : days
    }

    /// Keep the encrypted recording after the transcript is ready (owner decision M-Q3). Off by default: it
    /// stores more than the app did before, so it only changes when the user flips it.
    var keepAudio: Bool { settings.bool(Key.keepAudio, default: false) }

    /// How long kept audio stays; at least a day.
    var keptAudioDays: Int { max(1, settings.integer(Key.keptAudioDays, default: Self.defaultKeptAudioDays)) }

    var orphanAudioDays: Int { max(1, settings.integer(Key.orphanAudioDays, default: Self.defaultOrphanAudioDays)) }

    func setSpeechModelID(_ id: String) { settings.set(id, for: Key.speechModel) }

    func setSpeechModelFolder(_ url: URL?) {
        if let url {
            settings.set(url.path, for: Key.speechModelFolder)
        } else {
            settings.removeValue(for: Key.speechModelFolder)
        }
    }

    func setDiarizationModelFolder(_ url: URL?) {
        if let url {
            settings.set(url.path, for: Key.diarizationModelFolder)
        } else {
            settings.removeValue(for: Key.diarizationModelFolder)
        }
    }

    /// The chosen device's name as Settings showed it, kept so the message "Microphone … is unavailable" can name a
    /// device that is unplugged; `nil` when the choice predates the name (the UID may still tell, for USB).
    var inputDeviceName: String? {
        guard let name = settings.string(Key.inputDeviceName), !name.isEmpty else { return nil }
        return name
    }

    func setInputDevice(_ uid: String?, name: String? = nil) {
        if let uid { settings.set(uid, for: Key.inputDevice) } else { settings.removeValue(for: Key.inputDevice) }
        if uid != nil, let name, !name.isEmpty {
            settings.set(name, for: Key.inputDeviceName)
        } else {
            settings.removeValue(for: Key.inputDeviceName)
        }
    }

    func setVoiceProcessing(_ value: Bool) { settings.set(value, for: Key.voiceProcessing) }
    func setSystemAudio(_ value: Bool) { settings.set(value, for: Key.systemAudio) }
    func setDiarization(_ value: Bool) { settings.set(value, for: Key.diarization) }
    func setConsentReminder(_ value: Bool) { settings.set(value, for: Key.consentReminder) }
    func setNotesEnabled(_ value: Bool) { settings.set(value, for: Key.notesEnabled) }
    func setNamesFromConversation(_ value: Bool) { settings.set(value, for: Key.namesFromConversation) }
    func setBuiltInLLMModel(_ model: LLMModel) { settings.set(model.id, for: Key.builtInLLMModel) }
    /// The choice in Settings → Meetings → "Notes are written by": two keys that go together, so a half-written
    /// choice never reads as one. Choosing is the consent (owner decision, 2026-11-20); nothing else is stored.
    func setNotesProvider(_ selection: NotesProviderSelection) {
        settings.set(selection.provider.rawValue, for: Key.notesProvider)
        settings.set(selection.model, for: Key.notesProviderModel)
    }
    /// Back to the built-in model: removes both keys.
    func clearNotesProvider() {
        settings.removeValue(for: Key.notesProvider)
        settings.removeValue(for: Key.notesProviderModel)
    }

    /// The CLI the user chose with "Choose File…"; `nil` searches the fixed directories.
    var notesProviderBinary: String? {
        guard let path = settings.string(Key.notesProviderBinary), !path.isEmpty else { return nil }
        return path
    }
    func setNotesProviderBinary(_ path: String?) {
        if let path, !path.isEmpty {
            settings.set(path, for: Key.notesProviderBinary)
        } else {
            settings.removeValue(for: Key.notesProviderBinary)
        }
    }

    /// DEBUG only (`--qa-setting plugins.meetings.qaProviderBinary=<path>`): the answer of "Choose File…" for the
    /// notes provider, so a QA run opens no file panel and shows no path from the tester's home folder.
    var qaProviderBinary: URL? {
        #if DEBUG
        settings.string(Key.qaProviderBinary).map { URL(filePath: $0) }
        #else
        nil
        #endif
    }

    /// DEBUG only (`--qa-setting plugins.meetings.qaAccountName=<name>`): the macOS account's full name as the
    /// "Your name" suggestion reads it, so a screenshot shows an invented name, never the tester's.
    var qaAccountName: String? {
        #if DEBUG
        settings.string(Key.qaAccountName)
        #else
        nil
        #endif
    }

    /// DEBUG only (`--qa-setting plugins.meetings.qaProviderScenario=running|confirm|details|ready|<failure reason>`; any value puts the provider banner first): a job
    /// in progress, the D12 question, the notice's Details open, or the last job failed with that reason
    /// (`timedOut`, `network`, `rateLimited`, `other`, `tooLong`, `modelNotAvailable`). Nothing runs.
    var qaProviderScenario: String? {
        #if DEBUG
        settings.string(Key.qaProviderScenario)
        #else
        nil
        #endif
    }

    /// DEBUG only: the settings of a `--qa` run's meeting audio, `nil` in every other run. `AppEnvironment.qa` always
    /// sets `plugins.meetings.qaAudio` (a `--qa-setting` cannot turn it off), plus the WAV files and the spool folder
    /// when `--qa-meeting-mic-wav`, `--qa-meeting-system-wav` and `--qa-meeting-spool-dir` are given. While it is set
    /// the plugin never builds a real microphone, system-audio tap or tone player (`QAAudio`).
    var qaAudio: QAAudioSettings? {
        #if DEBUG
        guard settings.bool(Key.qaAudio, default: false) else { return nil }
        // An empty path means no file: `AppEnvironment.qaAudioSettings` writes one so an earlier run's path is not
        // kept.
        func path(_ key: String) -> String? { settings.string(key).flatMap { $0.isEmpty ? nil : $0 } }
        return QAAudioSettings(
            micWAV: path(Key.qaMicWAV).map { URL(filePath: $0) },
            systemWAV: path(Key.qaSystemWAV).map { URL(filePath: $0) },
            spoolDirectory: path(Key.qaSpoolDirectory).map { URL(filePath: $0, directoryHint: .isDirectory) }
        )
        #else
        nil
        #endif
    }

    /// DEBUG only (`--qa-setting plugins.meetings.qaNotesDownload=missing|partial|downloading|offline|noSpace|installed`):
    /// the state the "Notes on this Mac" offer of the `meetings.setup` step shows, with nothing downloaded or read
    /// from the disk (the free space of `noSpace` is invented). Release builds never read it.
    var qaNotesDownload: NotesDownloadQAState? {
        #if DEBUG
        settings.string(Key.qaNotesDownload).flatMap(NotesDownloadQAState.init(rawValue:))
        #else
        nil
        #endif
    }

    /// DEBUG only (`--qa-setting plugins.meetings.qaProviderStatus=ready|notInstalled|notSignedIn|incompatibleVersion`):
    /// the state the provider's row and banner show, with no process started. Release builds never read it.
    var qaProviderStatus: ProviderStatus? {
        #if DEBUG
        settings.string(Key.qaProviderStatus).flatMap(ProviderStatus.init(rawValue:))
        #else
        nil
        #endif
    }
    func setSuggestMeetings(_ value: Bool) { settings.set(value, for: Key.suggestMeetings) }
    func setSuggestMutedBundleIDs(_ ids: [String]) { settings.set(ids, for: Key.suggestMutedBundleIDs) }
    func setSuggestExtraBundleIDs(_ ids: [String]) { settings.set(ids, for: Key.suggestExtraBundleIDs) }
    func setRetentionDays(_ days: Int) { settings.set(max(0, days), for: Key.retentionDays) }
    func setKeepAudio(_ value: Bool) { settings.set(value, for: Key.keepAudio) }
    func setOrphanAudioDays(_ days: Int) { settings.set(days, for: Key.orphanAudioDays) }
}

/// What `MeetingsSettings.qaAudio` reads: the files a `--qa` run plays as the two tracks (`nil`: silence).
struct QAAudioSettings: Sendable, Equatable {
    var micWAV: URL?
    var systemWAV: URL?
    var spoolDirectory: URL?
}

/// The states `plugins.meetings.qaNotesDownload` (DEBUG only) can force on the "Notes on this Mac" offer.
enum NotesDownloadQAState: String, Sendable {
    case missing, partial, downloading, offline, noSpace, installed
}

/// The external provider and model that write the notes: the user's choice in settings, which is the consent.
struct NotesProviderSelection: Equatable, Sendable {
    var provider: ProviderID
    var model: String
}
