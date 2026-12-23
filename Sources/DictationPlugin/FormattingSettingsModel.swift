import Foundation
import LintelProviders
import LintelSpeech
import Observation

/// What the "Formatting" section of the Dictation pane shows and does: how much to tidy, the servers found on this
/// Mac, the model to use, and a "Try it" button. Every address goes through `LoopbackPolicy`; a server on this Mac may
/// still run a model elsewhere, so Lintel takes by itself only a model it knows runs here (`selectedLocality`).
@MainActor @Observable
final class FormattingSettingsModel {
    enum TryState: Equatable {
        case idle
        case running
        case result(original: String, text: String, cleaned: Bool)
    }

    /// The values of the popup. A stored `full` is shown, and runs, as Standard while Full is not offered
    /// (`DictationSettings.offersFull`).
    enum TidyChoice: String, CaseIterable, Sendable {
        case off, light, standard, full

        init(_ settings: DictationSettings) {
            switch settings.effectiveLevel {
            case nil: self = .off
            case .light: self = .light
            case .standard: self = .standard
            case .full: self = .full
            }
        }

        /// The values a popup lists: all of them, Full only when it is offered. The one place that says so, so a view
        /// built without a model (the row's own default) cannot show Full while it is not offered.
        static func listed(offeringFull: Bool) -> [TidyChoice] {
            allCases.filter { $0 != .full || offeringFull }
        }

        /// The level a model runs at, `nil` for Off and Light, which run no model.
        var modelLevel: DictationSettings.CleanupLevel? {
            switch self {
            case .off, .light: nil
            case .standard: .standard
            case .full: .full
            }
        }
    }

    /// The values the popup lists: Full only while it is offered.
    var choices: [TidyChoice] { TidyChoice.listed(offeringFull: settings.offersFull) }

    /// The text "Try it" cleans up.
    static let sample = "yyy no więc jutro mamy spotkanie o dziesiątej nie to znaczy o jedenastej w biurze"

    /// "Tidy up my text": one popup over two keys. Off is `mode = raw` (the stored level stays, so turning it back on
    /// returns to it); Light and Standard are `mode = cleanup` plus `cleanupLevel`.
    var choice: TidyChoice {
        didSet {
            guard choice != oldValue else { return }
            switch choice {
            case .off:
                settings.setMode(.raw)
            case .light:
                settings.setCleanupLevel(.light)
                settings.setMode(.cleanup)
            case .standard:
                settings.setCleanupLevel(.standard)
                settings.setMode(.cleanup)
            case .full:
                settings.setCleanupLevel(.full)
                settings.setMode(.cleanup)
            }
            tryState = .idle
            if usesModel { Task { await refresh() } }
        }
    }
    private(set) var endpoints: [LLMEndpoint] = []
    private(set) var isProbing = false
    private(set) var tryState = TryState.idle
    /// The address field's text; `addressError` is set while it is not a loopback address.
    var address: String {
        didSet { applyAddress() }
    }
    private(set) var addressError = false
    private(set) var selectedEndpoint: URL?
    private(set) var selectedModel: String?

    /// Where the clean-up runs: the user's server, the model Lintel downloaded, or the external AI provider. Choosing the
    /// provider is the consent (no window): it writes `provider` + `providerModel` and the source.
    var source: DictationSettings.LLMSource {
        didSet {
            guard !isReadingStoredSource else { return }
            if source == .provider, settings.providerSelection == nil, let descriptor = Self.descriptor {
                settings.setProvider(
                    DictationSettings.ProviderSelection(provider: descriptor.id, model: descriptor.defaultModelID))
            }
            settings.setLLMSource(source)
            providerModelID = settings.providerSelection?.model ?? providerModelID
            tryState = .idle
            Task { await refresh() }
        }
    }

    /// What the last availability check of the provider found (nothing until it ran).
    enum ProviderCheck: Equatable {
        case unknown
        case checking
        case known(ProviderStatus)
    }

    private(set) var providerCheck = ProviderCheck.unknown
    /// The CLI's version number from the last check.
    private(set) var providerVersion: String?
    /// The descriptor of the provider dictation offers (Claude Code); `nil` when none is known.
    static var descriptor: ProviderDescriptor? { DictationSettings.knownProviders.first }

    /// Reads the provider's model choice again (it is written by `chooseProviderModel`).
    private(set) var providerModelID: String
    /// The built-in models this Mac has the memory for.
    let builtInModels: [LLMModel]
    private(set) var builtInModel: LLMModel
    private(set) var builtInLocation = ModelLocation.missing

    /// Set while `source` follows the stored value: nothing is written and nothing is probed.
    @ObservationIgnored private var isReadingStoredSource = false
    @ObservationIgnored private let settings: DictationSettings
    @ObservationIgnored private let probe: EndpointProbe
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private let llmModels: ModelManager?
    @ObservationIgnored private let runtime: KeepWarmRuntime?
    @ObservationIgnored private var tryTask: Task<Void, Never>?
    /// The two content-free probes of the provider (`ProviderRunner.report`); `nil` hides the provider (no menu entry,
    /// no rows).
    @ObservationIgnored private let providerStatus: (@Sendable (ProviderID) async -> ProviderStatusReport)?
    @ObservationIgnored private var lastProviderProbe: Date?
    @ObservationIgnored private let now: @Sendable () -> Date
    /// A working provider is looked at again after this long (a problem is looked at every time, so a fix shows at once).
    static let providerProbeInterval: TimeInterval = 600
    /// Tells the plugin where the built-in model is, so the formatter's local fallback knows without asking.
    @ObservationIgnored var onBuiltInLocation: (@Sendable (ModelLocation) -> Void)?

    /// - Parameters:
    ///   - llmModels: the manager of the built-in models; `nil` hides the built-in source.
    ///   - physicalMemory: decides which catalog models are offered.
    init(
        settings: DictationSettings, transport: any HTTPTransport, llmModels: ModelManager? = nil,
        runtime: KeepWarmRuntime? = nil, physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        providerStatus: (@Sendable (ProviderID) async -> ProviderStatusReport)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.llmModels = llmModels
        self.runtime = runtime
        self.providerStatus = providerStatus
        self.now = now
        probe = EndpointProbe(transport: transport)
        self.transport = transport
        let offered = LLMModelCatalog.available(physicalMemory: physicalMemory)
        builtInModels = offered.isEmpty ? [LLMModelCatalog.defaultModel] : offered
        let chosen = settings.builtInLLMModel
        builtInModel = builtInModels.contains(chosen) ? chosen : (builtInModels.first ?? chosen)
        let stored = settings.llmSource
        // A provider that is not chosen (or not offered here) shows as the local source it falls back to.
        if stored == .provider, providerStatus == nil || settings.providerSelection == nil {
            source = llmModels == nil ? .server : .builtIn
        } else {
            source = llmModels == nil && stored != .provider ? .server : stored
        }
        providerModelID =
            settings.providerSelection?.model ?? FormattingSettingsModel.descriptor?.defaultModelID ?? ""
        choice = TidyChoice(settings)
        address = settings.llmEndpoint?.absoluteString ?? ""
        selectedEndpoint = settings.llmEndpoint
        selectedModel = settings.llmModel
    }

    /// Whether anything is tidied (Light, Standard or Full).
    var isCleanupOn: Bool { choice != .off }

    /// Whether a language model (the built-in one or a server) does the tidying: Standard and Full. Light needs none.
    var usesModel: Bool { choice.modelLevel != nil }

    /// Full on the smallest catalog model: it works, but the larger one does it better (spec A6), so the pane says so.
    var showsSmallModelHint: Bool {
        guard choice == .full, isBuiltIn else { return false }
        let smallest = LLMModelCatalog.all.min { $0.residentBytes < $1.residentBytes }
        return builtInModel == smallest
    }

    /// The models of the selected server, from the last probe.
    var models: [String] {
        endpoints.first { $0.baseURL == selectedEndpoint }?.models ?? []
    }

    /// Where the chosen model of the server runs; `nil` while no server that lists it has answered.
    var selectedLocality: ModelLocality? {
        guard let selectedModel, let server = endpoints.first(where: { $0.baseURL == selectedEndpoint }),
            server.models.contains(selectedModel)
        else { return nil }
        return server.locality(of: selectedModel)
    }

    var offersBuiltIn: Bool { llmModels != nil }
    var isBuiltIn: Bool { source == .builtIn && offersBuiltIn }
    var isBuiltInInstalled: Bool { builtInLocation.folder != nil }

    /// Whether the provider is a source here at all (a status probe is wired in).
    var offersProvider: Bool { providerStatus != nil && Self.descriptor != nil }
    var isProvider: Bool { source == .provider && offersProvider }

    /// The stored choices of a model were taken back ("Erase Data"): the pane shows what is stored now.
    func modelsForgotten() {
        selectedModel = settings.llmModel
        providerModelID = Self.descriptor?.defaultModelID ?? ""
        providerCheck = .unknown
        providerVersion = nil
        lastProviderProbe = nil
        guard source == .provider else { return }
        isReadingStoredSource = true
        source = settings.llmSource
        isReadingStoredSource = false
    }

    /// The status of the provider once a check finished; `nil` while it is unknown or running.
    var providerReadiness: ProviderStatus? {
        if case .known(let status) = providerCheck { return status }
        return nil
    }

    /// The provider is always in the source menu: the descriptor names it, and listing it starts nothing. Its own row,
    /// shown once it is chosen, says whether the CLI works (owner decision 2026-11-27: this replaces the providers
    /// spec's D14 for dictation, where Claude was listed only when a check said it works); "Add a provider…" stays, for
    /// a provider this build does not know.
    var providerIsListed: Bool { offersProvider }

    /// "Try it" needs a target the user's own text can reach on this Mac: not the provider (it is a deliberate send, and
    /// the sample sentence is not worth it).
    var hasTarget: Bool {
        if isProvider { return false }
        return isBuiltIn ? isBuiltInInstalled : (selectedEndpoint != nil && selectedModel != nil)
    }

    /// Whether Claude serves the chosen level; when it does not, the level runs locally and the pane says so.
    var providerServesChosenLevel: Bool {
        guard let level = choice.modelLevel else { return true }
        return ProviderLevels.offered.contains(level)
    }

    /// The local source a level the provider does not serve falls back to, for the line under the source row.
    enum LocalFallback: Equatable {
        case thisMac
        case myServer
        case none
    }

    var localFallback: LocalFallback {
        if isBuiltInInstalled { return .thisMac }
        return settings.llmTarget != nil ? .myServer : .none
    }

    /// Looks for servers again (the pane calls it when it appears and when the mode is switched on).
    func refresh() async {
        guard usesModel else { return }
        await refreshBuiltIn()
        // The provider is in the menu from its descriptor alone; its CLI (a process) is looked at only after the user
        // chose it, and in a task of its own, so the servers and their models show without waiting for it (a probe
        // carries no dictated text).
        let providerProbe = startProviderProbe()
        if !isBuiltIn, !isProvider {
            isProbing = true
            endpoints = await probe.discover(custom: settings.llmEndpoint)
            isProbing = false
            let chosen = endpoints.first { $0.baseURL == selectedEndpoint }
            // Nothing chosen yet: the server already chosen when it has a model, else the first with a model on this
            // Mac, else the first with any (its models are then picked by hand).
            if settings.llmTarget == nil,
                let server = chosen.flatMap({ $0.models.isEmpty ? nil : $0 })
                    ?? endpoints.first(where: { $0.firstModelOnThisMac != nil })
                    ?? endpoints.first(where: { !$0.models.isEmpty })
            {
                chooseEndpoint(server.baseURL)
            } else if let model = selectedModel, !models.isEmpty, !models.contains(model),
                let replacement = chosen?.firstModelOnThisMac
            {
                chooseModel(replacement)
            }
        }
        await providerProbe?.value
    }

    /// Starts the provider's status probe when the provider is the chosen source (choosing it in the menu is the
    /// consent) and the level runs a model; without that choice nothing starts.
    private func startProviderProbe() -> Task<Void, Never>? {
        guard usesModel, isProvider else { return nil }
        return Task { await refreshProvider() }
    }

    func refreshBuiltIn() async {
        guard let llmModels else { return }
        builtInLocation = await llmModels.location(of: builtInModel.package)
        onBuiltInLocation?(builtInLocation)
    }

    /// Looks whether the provider's CLI is installed, signed in and of a known version. Runs only while the provider is
    /// the chosen source at a level that uses a model (`refresh()`, and "Check Again"), never for a plugin that is off or
    /// before the user chose a provider, only one at a time, and not again within `providerProbeInterval` while it works.
    func refreshProvider(force: Bool = false) async {
        guard usesModel, isProvider, let providerStatus, let descriptor = Self.descriptor else { return }
        if !force, providerCheck == .checking { return }
        if !force, providerReadiness == .ready, let last = lastProviderProbe,
            now().timeIntervalSince(last) < Self.providerProbeInterval
        {
            return
        }
        lastProviderProbe = now()
        #if DEBUG
        if let forced = settings.qaProviderStatus {
            providerCheck = .known(forced)
            providerVersion = forced == .ready ? "2.1.329" : nil
            return
        }
        #endif
        providerCheck = .checking
        let report = await providerStatus(descriptor.id)
        guard !Task.isCancelled else { return }
        providerVersion = report.version
        providerCheck = .known(report.status)
    }

    #if DEBUG
    /// DEBUG only (the design gallery): the state the rows draw, with no process and no model manager.
    func galleryShow(providerCheck check: ProviderCheck, version: String? = nil, builtInInstalled: Bool = false) {
        providerCheck = check
        providerVersion = version
        builtInLocation = builtInInstalled ? .installed(URL(filePath: "/gallery/model")) : .missing
    }

    /// For the gallery: a server that has answered, with `model` chosen.
    func galleryShow(server: LLMEndpoint, model: String?) {
        endpoints = [server]
        selectedEndpoint = server.baseURL
        selectedModel = model
    }
    #endif

    /// "Check Again" of the status line.
    func checkProviderAgain() { Task { await refreshProvider(force: true) } }

    /// The provider's models, as the second menu lists them (the hidden Haiku is not in the descriptor).
    var providerModels: [ProviderModel] { Self.descriptor?.models ?? [] }

    var chosenProviderModel: ProviderModel? { providerModels.first { $0.id == providerModelID } }

    func chooseProviderModel(_ id: String) {
        guard id != providerModelID, providerModels.contains(where: { $0.id == id }),
            let provider = settings.providerSelection?.provider ?? Self.descriptor?.id
        else { return }
        settings.setProvider(DictationSettings.ProviderSelection(provider: provider, model: id))
        providerModelID = id
    }

    func chooseBuiltInModel(_ id: String) {
        guard id != builtInModel.id, let chosen = builtInModels.first(where: { $0.id == id }) else { return }
        builtInModel = chosen
        settings.setBuiltInLLMModel(chosen)
        tryState = .idle
        Task { await refreshBuiltIn() }
    }

    func chooseEndpoint(_ url: URL) {
        guard LoopbackPolicy.isAllowed(url) else { return }
        let again = url == selectedEndpoint && selectedModel != nil
        _ = settings.setLLMEndpoint(url.absoluteString)
        selectedEndpoint = url
        address = url.absoluteString
        // The same server chosen once more keeps its model.
        if !again { chooseModel(endpoints.first { $0.baseURL == url }?.firstModelOnThisMac) }
    }

    func chooseModel(_ model: String?) {
        settings.setLLMModel(model)
        selectedModel = model
    }

    private func applyAddress() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            addressError = false
            return
        }
        if settings.setLLMEndpoint(text) {
            addressError = false
            selectedEndpoint = settings.llmEndpoint
        } else {
            addressError = true
        }
    }

    /// Looks for a server at the typed address.
    func checkAddress() {
        guard !addressError else { return }
        Task { await refresh() }
    }

    /// "Try it": cleans the sample with the chosen model.
    func tryIt() {
        guard tryTask == nil, hasTarget else { return }
        tryState = .running
        let level = choice.modelLevel ?? .standard
        let formatter: any TextFormatter
        if isBuiltIn, let runtime {
            formatter = BuiltInFormatter(runtime: runtime, level: level)
        } else {
            let settings = settings
            formatter = LocalLLMFormatter(transport: transport, target: { settings.llmTarget }, level: level)
        }
        tryTask = Task { [weak self] in
            let sample = Self.sample
            let result = try? await formatter.format(chunk: sample, previousContext: nil)
            guard let self else { return }
            if let result {
                tryState = .result(original: sample, text: result.text, cleaned: result.outcome == .formatted)
            } else {
                tryState = .idle
            }
            tryTask = nil
        }
    }
}
