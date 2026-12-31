import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
import LintelUI
import Synchronization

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
        static let notesProviderCoversActions = "notesProviderCoversActions"
        static let notesProviderChosenAt = "notesProviderChosenAt"
        static let notesActionsSince = "notesActionsSince"
        static let actionsNotice = "actionsNotice"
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
        static let actionsServerModel = "actionsServerModel"
        static let actionsServerModelMayLeaveMac = "actionsServerModelMayLeaveMac"
        static let actionsModel = "actionsModel"
        static let actionsWriterAsked = "actionsWriterAsked"
        static let actionsSearching = "actionsSearching"
        static let actionsWriterChosenAt = "actionsWriterChosenAt"
    }

    static let defaultSpeechModel = "parakeet-ultra"
    static let defaultRetentionDays = 90
    static let defaultOrphanAudioDays = 7
    static let defaultKeptAudioDays = 30
    static let defaultNotesChunkTokens = 3_000
    static let defaultNotesReduceInputTokens = 4_500
    /// Choices in Settings; 0 keeps meetings until the user deletes them.
    static let retentionDayChoices = [7, 30, 90, 180, 365, 0]

    /// Counts what happened since Lintel started. Copies of the settings share the count.
    final class Count: Sendable {
        private let count = Mutex(0)
        var number: Int { count.withLock { $0 } }
        @discardableResult
        func add() -> Int {
            count.withLock {
                $0 += 1
                return $0
            }
        }
    }

    /// The clicks that say who finds actions, on any screen, "Not now" and Erase Data among them. The last one decides:
    /// a way that has to wait before it can store takes its number at once, and stores only while no newer one was
    /// taken.
    private(set) var actionsClicks = Count()
    /// Every choice for actions that was stored, its removals and every no. A download that does not happen takes the
    /// choice of its own click back only while no other one was stored.
    private(set) var actionsChoices = Count()
    private let settings: PluginSettings
    private let physicalMemory: UInt64
    private let now: @Sendable () -> Date

    init(
        _ settings: PluginSettings, physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.physicalMemory = physicalMemory
        self.now = now
    }

    /// The service and every screen count the same clicks and the same choices.
    mutating func shareActionCounts(of other: MeetingsSettings) {
        actionsClicks = other.actionsClicks
        actionsChoices = other.actionsChoices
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
    /// by default. It does nothing while `ActionsReleaseGate` is off, and only then has Settings no control for it.
    static let actionsEnabledByDefault = true

    var actionsEnabled: Bool { settings.bool(Key.actionsEnabled, default: Self.actionsEnabledByDefault) }

    func setActionsEnabled(_ enabled: Bool) { settings.set(enabled, for: Key.actionsEnabled) }

    /// `plugins.meetings.actionsWriter` (`notes`, the default, `claude`, `server` or `thisMac`; D8): who looks for
    /// actions. A choice wins whoever wrote the notes. Anything else reads as no choice, so a hand-edited value never
    /// picks a writer.
    var actionsWriterChoice: ActionsWriterPolicy.UserChoice {
        ActionsWriterPolicy.UserChoice(stored: settings.string(Key.actionsWriter))
    }

    /// The choice of a click made now (D8). For `claude` it is the consent for actions only (D11).
    func setActionsWriterChoice(_ choice: ActionsWriterPolicy.UserChoice) {
        actionsClicks.add()
        storeActionsWriterChoice(choice)
    }

    /// The choice of a click that had to wait: `false`, and nothing is stored, when a newer one came meanwhile.
    func setActionsWriterChoice(_ choice: ActionsWriterPolicy.UserChoice, of click: Int) -> Bool {
        guard isLastActionsClick(click) else { return false }
        storeActionsWriterChoice(choice)
        return true
    }

    /// Whether no newer click that says who finds actions came after `click`.
    func isLastActionsClick(_ click: Int) -> Bool { click == actionsClicks.number }

    /// The choice of a download that does not happen goes back. No click: an older one that still waits keeps its turn.
    func takeBackActionsWriterChoice() { storeActionsWriterChoice(.none) }

    private func storeActionsWriterChoice(_ choice: ActionsWriterPolicy.UserChoice) {
        actionsChoices.add()
        // Every change, the removal of a choice too, is a new moment of choosing: Claude and the user's server take by
        // themselves only meetings that end after it (`ActionsService`). The same choice again keeps its time.
        let isUntimed = actionsWriterChosenAt == nil && (choice == .claude || choice == .server)
        let isNewMoment = choice != actionsWriterChoice || isUntimed
        // A removal is the first thing written: an app that ends after it has no writer chosen.
        if choice == .none { settings.removeValue(for: Key.actionsWriter) }
        if isNewMoment {
            setTime(now(), for: Key.actionsWriterChosenAt)
        }
        switch choice {
        case .claude: settings.set("claude", for: Key.actionsWriter)
        case .server: settings.set("server", for: Key.actionsWriter)
        case .thisMac: settings.set("thisMac", for: Key.actionsWriter)
        case .none: break
        }
    }

    /// When the choice for actions last changed, stored in milliseconds; `nil` when nothing was ever chosen or the time
    /// is unknown.
    var actionsWriterChosenAt: Date? {
        let milliseconds = settings.integer(Key.actionsWriterChosenAt, default: 0)
        return milliseconds > 0 ? Date(timeIntervalSince1970: Double(milliseconds) / 1000) : nil
    }

    /// "My server" for actions, on this Mac only (D22 = A): `nil` when unset or when the stored text is anything else.
    var actionsServerURL: URL? {
        settings.string(Key.actionsServerURL).flatMap(ActionsServerAddress.parse)
    }

    /// Saves the address when it is on this Mac; empty text removes it. `false`, and nothing changes, otherwise.
    /// The choice of a model belongs to its server, so another address forgets it.
    @discardableResult
    func setActionsServerURL(_ text: String) -> Bool {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            setActionsServerModel(nil)
            settings.removeValue(for: Key.actionsServerURL)
            return true
        }
        guard let url = ActionsServerAddress.parse(text) else { return false }
        if url != actionsServerURL { setActionsServerModel(nil) }
        settings.set(url.absoluteString, for: Key.actionsServerURL)
        return true
    }

    /// The model the user chose at that server; `nil` while none is chosen.
    var actionsServerModel: ActionsServerModel? {
        guard let name = settings.string(Key.actionsServerModel), !name.isEmpty else { return nil }
        return ActionsServerModel(
            name: name, mayLeaveMac: settings.bool(Key.actionsServerModelMayLeaveMac, default: false))
    }

    /// Written so that a new name is never read with the consent given for an earlier one.
    func setActionsServerModel(_ model: ActionsServerModel?) {
        settings.removeValue(for: Key.actionsServerModelMayLeaveMac)
        guard let model else { return settings.removeValue(for: Key.actionsServerModel) }
        settings.set(model.name, for: Key.actionsServerModel)
        if model.mayLeaveMac { settings.set(true, for: Key.actionsServerModelMayLeaveMac) }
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

    /// The meetings, by uuid, whose first search for actions began and has not ended. One that is still here at a
    /// start was interrupted. The newest twenty are kept.
    var actionsSearching: [String] { settings.stringArray(Key.actionsSearching) ?? [] }

    func setActionsSearching(_ uuid: String, _ isSearching: Bool) {
        var all = actionsSearching.filter { $0 != uuid }
        if isSearching { all.append(uuid) }
        if all.isEmpty {
            settings.removeValue(for: Key.actionsSearching)
        } else {
            settings.set(Array(all.suffix(20)), for: Key.actionsSearching)
        }
    }

    /// Erase Data: the writer of the actions, its server and model, and "Not now". The choice of Claude is a consent,
    /// so it goes like the notes provider.
    func clearActionsWriter() {
        actionsClicks.add()
        actionsChoices.add()
        setActionsServerModel(nil)
        for key in [
            Key.actionsWriter, Key.actionsWriterChosenAt, Key.actionsServerURL, Key.actionsModel,
            Key.actionsWriterAsked, Key.actionsSearching,
        ] {
            settings.removeValue(for: key)
        }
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
    /// choice never reads as one. Choosing is the consent (owner decision, 2026-11-20); what the choice covers for the
    /// actions is `recordNotesProviderChoice`.
    func setNotesProvider(_ selection: NotesProviderSelection) {
        settings.set(selection.provider.rawValue, for: Key.notesProvider)
        settings.set(selection.model, for: Key.notesProviderModel)
    }
    /// Back to the built-in model: removes the two keys of the choice and everything the choice allowed for the
    /// actions, so that choosing a provider again is a new choice.
    func clearNotesProvider() {
        for key in [
            Key.notesProvider, Key.notesProviderModel, Key.notesProviderCoversActions, Key.notesProviderChosenAt,
            Key.notesActionsSince, Key.actionsNotice,
        ] {
            settings.removeValue(for: key)
        }
    }

    /// A provider is about to be chosen for the notes (never a change of its model). `coversActions` says that the
    /// words shown with the choice name the actions. Where the actions are released, only meetings that end from now
    /// on go to it by themselves; where they are not, that moment is set by the first start that releases them
    /// (`startNotesActions`).
    func recordNotesProviderChoice(coversActions: Bool, actionsReleased: Bool) {
        // Words that name the actions say who finds them: an older click that still waits stores nothing.
        if coversActions { actionsClicks.add() }
        setNotesProviderCoversActions(coversActions)
        setTime(now(), for: Key.notesProviderChosenAt)
        setTime(actionsReleased ? now() : nil, for: Key.notesActionsSince)
        settings.removeValue(for: Key.actionsNotice)
    }

    /// Written at the choice of a provider, never at a change of its model: whether the words the user chose under
    /// named the actions too (`ClaudeNotesConsent.newChoicesCoverActions`).
    func setNotesProviderCoversActions(_ covers: Bool) {
        if covers {
            settings.set(true, for: Key.notesProviderCoversActions)
        } else {
            settings.removeValue(for: Key.notesProviderCoversActions)
        }
    }

    /// Whether the choice of Claude for the notes is also the consent for it to find actions. After "Not now" it never
    /// is, whatever is chosen later or was stored earlier: only a choice of Claude for the actions is one then.
    func notesChoiceCoversActions(_ consent: ClaudeNotesConsent) -> Bool {
        guard !actionsWriterAsked else { return false }
        return switch consent {
        case .notesOnly: false
        case .newChoicesCoverActions: settings.bool(Key.notesProviderCoversActions, default: false)
        case .everyChoiceCoversActions: true
        }
    }

    /// When the provider of the notes was chosen; `nil` for a choice an earlier build stored.
    var notesProviderChosenAt: Date? { time(for: Key.notesProviderChosenAt) }

    /// Where the choice for the notes alone names Claude for the actions, only a meeting that ended after this goes by
    /// itself; `nil` holds every one.
    var notesActionsSince: Date? { time(for: Key.notesActionsSince) }

    /// The first start of a build that releases the actions, with a provider chosen earlier: nothing that ended before
    /// it goes by itself. Later starts keep the time.
    func startNotesActions() {
        guard notesProviderSelection != nil, notesActionsSince == nil else { return }
        setTime(now(), for: Key.notesActionsSince)
    }

    /// The information that Claude finds actions too: `nil` while it was never on screen.
    var actionsNotice: ActionsNotice? { settings.string(Key.actionsNotice).flatMap(ActionsNotice.init) }

    /// The information is on screen for a choice made without words that name the actions: from here on that choice
    /// covers them. A meeting that ended up to `waited` before now still goes by itself (the service passes 0: none),
    /// one that ended before the moment already stored never does.
    func recordActionsNoticeShown(waited: TimeInterval) {
        // The order holds when the app ends between two writes. The moment first: the consent never stands with an
        // older one, which would let a meeting of before go. The consent before the mark: without it the mark would
        // keep it from ever being written.
        let now = now()
        setTime(notesActionsSince.map { max($0, now.addingTimeInterval(-waited)) } ?? now, for: Key.notesActionsSince)
        setNotesProviderCoversActions(true)
        settings.set(ActionsNotice.shown.rawValue, for: Key.actionsNotice)
    }

    /// Claude is named for the actions by its choice for the notes alone: nothing chosen for the actions and no
    /// "Not now".
    var namesClaudeByNotesAlone: Bool {
        actionsWriterChoice == .none && !actionsWriterAsked && notesProviderSelection?.provider == .claudeCode
    }

    /// The choice of Claude for the notes was made without words that name the actions and the information that it
    /// finds them too was never on screen: nothing goes until it is. With the notes off too, since the information
    /// comes back with them.
    func awaitsActionsNotice(_ consent: ClaudeNotesConsent) -> Bool {
        consent == .newChoicesCoverActions && namesClaudeByNotesAlone && actionsNotice == nil
            && !notesChoiceCoversActions(consent)
    }

    /// "Not now", on the card of Settings and on a meeting's tab. It is the user's last word: nothing more of a meeting
    /// goes to Claude for the actions, whatever the clicked screen still showed and whatever is chosen for the notes
    /// later (`notesChoiceCoversActions`), until Claude is chosen for the actions. The choice of the model of the notes
    /// and the switch of the actions stay.
    func declineActions() {
        actionsClicks.add()
        actionsChoices.add()
        // The choice goes first: an app that ends here must not be left with Claude chosen.
        // The model on this Mac too: also a choice that still waits for its download.
        if actionsWriterChoice == .claude || actionsWriterChoice == .thisMac { storeActionsWriterChoice(.none) }
        // The information on screen is what let the choice for the notes cover the actions: that is taken back.
        let takesBack = actionsNotice != nil
        if takesBack { setNotesProviderCoversActions(false) }
        setActionsWriterAsked()
        if takesBack { settings.removeValue(for: Key.actionsNotice) }
    }

    /// The user closed the information: it does not come back for this choice.
    func dismissActionsNotice() { settings.set(ActionsNotice.dismissed.rawValue, for: Key.actionsNotice) }

    enum ActionsNotice: String {
        case shown, dismissed
    }

    private func time(for key: String) -> Date? {
        let milliseconds = settings.integer(key, default: 0)
        return milliseconds > 0 ? Date(timeIntervalSince1970: Double(milliseconds) / 1000) : nil
    }

    /// Whole milliseconds, rounded up: a stored moment is a line a meeting has to end after, so one that ended just
    /// before it must not count as after.
    private func setTime(_ date: Date?, for key: String) {
        if let date {
            let seconds = date.timeIntervalSince1970
            var milliseconds = (seconds * 1000).rounded()
            if milliseconds / 1000 < seconds { milliseconds += 1 }
            settings.set(Int(milliseconds), for: key)
        } else {
            settings.removeValue(for: key)
        }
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
