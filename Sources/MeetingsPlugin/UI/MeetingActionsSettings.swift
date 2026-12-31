import LintelKit
import LintelSpeech
import LintelUI
import SwiftUI

/// What the "Actions" card of Settings → Meetings shows (spec `2026-12-09-post-meeting-actions`: D4, D8, R1, I7, I22,
/// D23; prototype iteration 5 `v5-settings.js`). A plain value: `MeetingActionsSettingsModel` builds it in the running
/// app, the design gallery makes its own.
struct MeetingActionsSettingsState: Equatable, Sendable {
    /// The built-in actions model on this Mac.
    enum LocalModel: Equatable, Sendable {
        case installed
        /// The Mac can run it, nobody has downloaded it (R1: the download is offered first).
        case downloadable
        case downloading(done: Int64)
        /// Below the memory floor (D8).
        case tooWeak
        /// `ActionsWriterPolicy.isMacModelReleased` is off: the card says nothing of a model, whatever the Mac and its
        /// disk are.
        case notReleased
    }

    /// Who finds actions.
    enum Writer: Equatable, Sendable {
        /// The built-in model.
        case thisMac
        /// Claude, chosen for actions.
        case claude
        /// Claude with no choice for actions, because it writes the notes.
        case claudeForNotes
        /// A server on this Mac, as host and port.
        case server(String)
    }

    /// Where the user is in the writer choice.
    enum ChoiceStep: Equatable, Sendable {
        case options
        /// Claude's consent sentence (D11).
        case claudeConsent
        case serverAddress(String, modelsFound: Int?)
    }

    /// The parts of the design that need more than a switch and a stored choice.
    struct Offers: OptionSet, Sendable {
        let rawValue: Int
        static let download = Offers(rawValue: 1)
        static let server = Offers(rawValue: 2)
        static let inboxRetention = Offers(rawValue: 4)
        static let calendar = Offers(rawValue: 8)
        static let all: Offers = [.download, .server, .inboxRetention, .calendar]
    }

    /// What the card offers. The running app offers only what works; the gallery also draws the rest.
    var offers = Offers.all
    var findsActions = true
    /// An app that takes a task is connected, so the help under the switch speaks of tickets.
    var takesTasks = false
    /// `false` until the app has looked for the model on the disk, which it does not while the plugin is off.
    var knowsWriter = true
    var localModel = LocalModel.installed
    /// The size of the built-in actions model, in bytes.
    var modelBytes: Int64 = 0
    var modelName = ""
    /// The least memory a Mac needs for the built-in actions model, in bytes.
    var memoryFloor = LLMModelCatalog.actionsModel.minimumMemoryBytes
    /// What an interrupted download still has to fetch; `nil` when none waits.
    var remainingBytes: Int64?
    /// The disk has no room for the download: no download button.
    var spaceShortage: ModelSpaceCheck?
    /// Why the last download stopped, unless it was cancelled.
    var downloadFailure: String?
    /// `nil` while nothing can find actions.
    var writer: Writer? = .thisMac
    /// The notes of new meetings are written on this Mac.
    var notesOnThisMac = true
    /// Notes are written after each meeting.
    var notesEnabled = true
    /// Claude writes the notes under a choice that did not name the actions, and the information that it finds them
    /// too is still to be shown (`MeetingsSettings.awaitsActionsNotice`): its showing starts the search.
    var startsWithTheNotice = false
    /// "Change…" or "Choose…" opened the choices.
    var isChanging = false
    /// "Not now" was pressed once (I7): only the quiet bar remains.
    var saidNotNow = false
    var choiceStep = ChoiceStep.options
    /// "Use Claude" is looking at Claude's program.
    var isChecking = false
    /// Why the last "Use Claude" stored nothing.
    var problem: ActionAssistantProblem?
    /// The design gallery draws the consent with its list open too; the app starts it closed.
    var consentStartsExpanded = false
    /// 0 = forever.
    var inboxDays = 7
    var usesCalendar = false

    /// No writer can find actions yet.
    var needsWriter: Bool { writer == nil }

    var offersDownload: Bool { localModel == .downloadable && offers.contains(.download) }

    /// The model is on this Mac and somebody else still finds the actions: that one's name, for the sentence that
    /// says so. `nil` when This Mac is chosen, when nobody finds actions and without the model.
    var findsActionsInsteadOfThisMac: String? {
        guard findsActions, knowsWriter, localModel == .installed else { return nil }
        return switch writer {
        case .claude, .claudeForNotes: "Claude"
        case .server:
            String(localized: "My server", comment: "Dictation settings choice of the user's formatting server")
        case .thisMac, nil: nil
        }
    }

    /// "Stop Using Claude" takes back a choice for the actions alone. While Claude writes the notes too that choice
    /// is not what sends them, so only the switch stops them; after "Not now" the choice for the notes covers no
    /// actions, and taking this one back does stop them.
    var offersStoppingClaude: Bool { writer == .claude && (notesOnThisMac || saidNotNow) && localModel != .installed }

    /// Whether "Change…" has anything to offer. With Claude, "Use Claude…" is not among the choices, and "Use This
    /// Mac" of a model that is here already stands under its sentence, so alone it is no reason to open them.
    var offersAChange: Bool {
        switch writer {
        case .claude, .claudeForNotes: offersStoppingClaude || offersDownload || offers.contains(.server)
        case .thisMac, .server, nil: true
        }
    }

    static let inboxChoices = [1, 7, 30, 0]

    /// Why the disk cannot take the model.
    static func spaceSentence(_ space: ModelSpaceCheck) -> String {
        let needed = MeetingActionsChoice.gigabytes(Int64(space.needed))
        let free = MeetingActionsChoice.gigabytes(Int64(space.available))
        return String(
            localized: "Not enough free space. The actions model needs \(needed), and \(free) is free.",
            comment: "Settings → Meetings: the disk is too full for the actions model; needed and free space")
    }
}

/// The words over the choice, and whether "Use This Mac" is one of its buttons.
extension MeetingActionsSettingsState {
    var offersThisMac: Bool { localModel == .installed && writer != .thisMac }

    /// Claude is the only one there is to choose: the model on this Mac is not released, or this Mac has not its
    /// memory. A server, which only the gallery offers, is another way.
    var isOnlyClaude: Bool { localModel == .notReleased || localModel == .tooWeak && !offers.contains(.server) }

    /// Where "Download" or "Use This Mac" stands, or the model is on its way: what it misses is said.
    var warnsOfTheModel: Bool { offersDownload || offersThisMac }

    var choiceTitle: String {
        if isOnlyClaude { return String(localized: ActionsWriterText.onlyClaudeTitle) }
        return switch localModel {
        case .tooWeak:
            String(
                localized: "This Mac can’t run the actions model",
                comment: "Settings → Meetings: the writer choice title on a Mac with too little memory")
        case .downloadable where offersDownload:
            String(localized: "Download the actions model?", comment: "Settings → Meetings: the writer choice title")
        case .downloadable, .downloading:
            String(
                localized: "The actions model isn’t on this Mac",
                comment: "Settings → Meetings: the writer choice title when the model cannot be downloaded here")
        // The choice stored for actions cannot be used, although the model is here.
        case .installed:
            String(localized: "Actions are paused", comment: "Settings → Meetings: the quiet bar after Not now")
        case .notReleased:
            String(localized: ActionsWriterText.onlyClaudeTitle)
        }
    }

    var choiceBody: String {
        if startsWithTheNotice { return String(localized: ActionsWriterText.startsWithTheNotice) }
        // Notes of this Mac are named only while it writes them.
        let namesNotes = notesOnThisMac && notesEnabled
        if isOnlyClaude {
            return String(localized: ActionsWriterText.onlyClaude(notesOnThisMac: namesNotes))
        }
        if offersDownload {
            let size = MeetingActionsChoice.gigabytes(modelBytes)
            return String(
                localized:
                    "Lintel finds actions with a larger model that runs on this Mac and works without internet. It needs \(size). Or choose another way.",
                comment: "Settings → Meetings: why the actions model is offered; its size")
        }
        return namesNotes
            ? String(localized: ActionsWriterText.chooseWhileNotesAreLocal)
            : String(
                localized: "Choose how Lintel finds them.", comment: "Settings → Meetings: under Actions are paused")
    }
}

enum MeetingActionsSettingsIntent: Equatable, Sendable {
    case setFindsActions(Bool)
    case setInboxDays(Int)
    case setUsesCalendar(Bool)
    case download
    case cancelDownload
    /// "Check Again" after there was no room for the download.
    case checkSpace
    case showClaudeConsent
    case useClaude
    /// The one next step of the problem "Use Claude" found.
    case nextStep(ActionsAssistantProblemView.Step)
    case useThisMac
    case stopUsingClaude
    case showServerAddress
    case useServer(String)
    case back
    case notNow
    /// "Choose…" on the quiet bar.
    case choose
    /// "Change…" on the writer row.
    case change
}

/// The state and what its buttons do, as the pane takes them.
struct MeetingActionsSettings {
    var state: MeetingActionsSettingsState
    var perform: @MainActor (MeetingActionsSettingsIntent) -> Void = { _ in }
}

/// The rows of the card while actions are on and nothing can find them: the choice, the download, or the quiet
/// "Actions are paused" line after "Not now".
private struct MeetingActionsChoice: View {
    let actions: MeetingActionsSettings

    @Environment(\.lintelTextSize) private var textSize

    private var state: MeetingActionsSettingsState { actions.state }

    var body: some View {
        if state.saidNotNow, !state.isChanging {
            paused
        } else {
            choice
        }
    }

    private var paused: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                pausedText
                Spacer(minLength: 8)
                chooseButton
            }
            VStack(alignment: .leading, spacing: 8) {
                pausedText
                chooseButton
            }
        }
    }

    private var pausedText: some View {
        HStack(spacing: 10) {
            warning
            VStack(alignment: .leading, spacing: 2) {
                Text("Actions are paused", comment: "Settings → Meetings: the quiet bar after Not now")
                    .font(textSize.font(.body, weight: .semibold))
                Text(verbatim: pausedBody)
                    .settingsExplanation()
            }
        }
    }

    /// With no model on this Mac there is nothing to choose between: only Claude, and only as the user's choice.
    private var pausedBody: String {
        state.isOnlyClaude
            ? String(localized: ActionsWriterText.onlyClaudeCanFindThem)
            : String(
                localized: "Choose how Lintel finds them.", comment: "Settings → Meetings: under Actions are paused")
    }

    private var chooseButton: some View {
        MeetingActionsButton(
            title: state.isOnlyClaude
                ? String(localized: "Change…", comment: "Button that changes a choice")
                : String(localized: "Choose…", comment: "Settings → Meetings: opens the writer choice")
        ) { actions.perform(.choose) }
    }

    private var choice: some View {
        HStack(alignment: .top, spacing: 10) {
            warning
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: state.choiceTitle).font(textSize.font(.body, weight: .semibold))
                Text(verbatim: state.choiceBody)
                    .settingsExplanation()
                if state.localModel == .tooWeak {
                    Text(verbatim: String(localized: ActionsWriterText.memoryNeeded(state.memoryFloor >> 30)))
                        .settingsExplanation()
                }
                MeetingActionsSteps(actions: actions)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// In the type of the title it stands beside.
    private var warning: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(textSize.font(.body, weight: .semibold))
            .foregroundStyle(LintelBrand.statusAttention)
            .accessibilityHidden(true)
    }

    static func gigabytes(_ bytes: Int64) -> String {
        // The number and its unit stay on one line.
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            .replacingOccurrences(of: " ", with: "\u{00A0}")
    }
}

/// The downloaded model is here and another writer is still chosen: one sentence, with the button it names. While the
/// choices are open the button is the one among them.
private struct MeetingActionsModelReady: View {
    let writer: String
    let actions: MeetingActionsSettings

    /// A download started among the choices leaves them open, and with the model here there may be nothing in them.
    private var showsChoices: Bool { actions.state.isChanging && actions.state.offersAChange }
    private var buttonIsAmongTheChoices: Bool { showsChoices && actions.state.choiceStep == .options }

    var body: some View {
        let button = MeetingActionsSteps.useThisMacTitle
        VStack(alignment: .leading, spacing: 8) {
            Text(
                "The model is ready, but \(writer) still finds the actions. To change that, click “\(button)”.",
                comment:
                    "Settings → Meetings: the downloaded actions model is here and another writer is still chosen; the writer's name, then the title of the button that chooses This Mac"
            )
            .settingsExplanation()
            if !buttonIsAmongTheChoices {
                MeetingActionsModelWarning()
                MeetingActionsButton(title: button) { actions.perform(.useThisMac) }
            }
            if showsChoices { MeetingActionsSteps(actions: actions) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The buttons of the choice, or the step one of them opened.
private struct MeetingActionsSteps: View {
    let actions: MeetingActionsSettings

    @Environment(\.lintelTextSize) private var textSize

    private var state: MeetingActionsSettingsState { actions.state }

    static var useThisMacTitle: String {
        String(localized: "Use This Mac", comment: "Writer choice: chooses the model on this Mac")
    }

    var body: some View {
        switch state.choiceStep {
        case .options: options
        case .claudeConsent: claudeConsent
        case .serverAddress(let address, let found):
            ServerChoice(address: address, found: found, actions: actions)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state.warnsOfTheModel { MeetingActionsModelWarning() }
            if state.offersDownload, let problem = downloadProblem {
                Label {
                    Text(verbatim: problem).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                }
                // The type of the description above it, triangle and all.
                .font(textSize.lintelFont(.explanation))
                .foregroundStyle(LintelBrand.statusAttention)
            }
            choices
        }
    }

    private var downloadProblem: String? {
        state.spaceShortage.map(MeetingActionsSettingsState.spaceSentence) ?? state.downloadFailure
    }

    @ViewBuilder private var downloadButton: some View {
        if state.spaceShortage != nil {
            button(
                String(
                    localized: "Check Again",
                    comment:
                        "Button that reads a permission's or an AI provider’s state again (Full Disk Access, Permissions, Meetings, Dictation)"
                )
            ) { actions.perform(.checkSpace) }
        } else {
            button(downloadTitle, primary: true) { actions.perform(.download) }
        }
    }

    private var downloadTitle: String {
        if state.downloadFailure != nil {
            return String(
                localized: "Try Again",
                comment: "Meetings onboarding: continues the notes model download where it stopped")
        }
        if let remaining = state.remainingBytes {
            let left = MeetingActionsChoice.gigabytes(remaining)
            return String(
                localized: "Continue Download (\(left) left)",
                comment: "Meetings onboarding: resumes a notes model download that stopped part of the way")
        }
        let size = MeetingActionsChoice.gigabytes(state.modelBytes)
        return String(localized: "Download (\(size))", comment: "Button that downloads a model; its size")
    }

    private var choices: some View {
        line {
            if state.offersDownload { downloadButton }
            if state.writer != .claude, state.writer != .claudeForNotes {
                button(String(localized: "Use Claude…", comment: "Writer choice: opens Claude's consent")) {
                    actions.perform(.showClaudeConsent)
                }
            }
            if state.offersThisMac {
                button(Self.useThisMacTitle) { actions.perform(.useThisMac) }
            }
            if state.offersStoppingClaude {
                button(
                    String(localized: "Stop Using Claude", comment: "Writer choice: takes back the choice of Claude")
                ) {
                    actions.perform(.stopUsingClaude)
                }
            }
            if state.offers.contains(.server) {
                button(String(localized: "Use My Server…", comment: "Writer choice: opens the server address")) {
                    actions.perform(.showServerAddress)
                }
            }
            if state.writer == nil {
                button(String(localized: "Not now", comment: "Button that postpones a choice")) {
                    actions.perform(.notNow)
                }
            } else {
                button(String(localized: "Back", comment: "Onboarding button to the previous step")) {
                    actions.perform(.back)
                }
            }
        }
    }

    private var claudeConsent: some View {
        VStack(alignment: .leading, spacing: 8) {
            // No dictionary terms: ADR 0013 sends none with the actions request (spec, open question 1).
            ActionsClaudeConsent(startsExpanded: state.consentStartsExpanded)
            if let problem = state.problem {
                ActionsAssistantProblemView(problem: problem) { actions.perform(.nextStep($0)) }
            }
            line {
                button(String(localized: "Back", comment: "Onboarding button to the previous step")) {
                    actions.perform(.back)
                }
                button(
                    state.isChecking
                        ? String(localized: "Checking…", comment: "Settings → Meetings status while the CLI is probed")
                        : String(localized: "Use Claude", comment: "Writer choice: consents and chooses Claude"),
                    primary: true
                ) { actions.perform(.useClaude) }
                .disabled(state.isChecking)
            }
        }
    }

    /// The buttons in one line, or one under the other when the line is too narrow for their words.
    private func line(@ViewBuilder _ buttons: () -> some View) -> some View {
        let content = buttons()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 6) { content }
        }
    }

    private func button(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        MeetingActionsButton(title: title, primary: primary, action: action)
    }
}

private struct MeetingActionsButton: View {
    let title: String
    var primary = false
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            Text(verbatim: title).frame(minHeight: 18)
        }
        if primary {
            button.buttonStyle(LintelPrimaryButtonStyle())
        } else {
            button.buttonStyle(LintelSecondaryButtonStyle())
        }
    }
}

/// "My server": the address, what the probe found and the warning that quality is the server's.
private struct ServerChoice: View {
    let found: Int?
    let actions: MeetingActionsSettings

    @State private var address: String
    @Environment(\.lintelTextSize) private var textSize

    init(address: String, found: Int?, actions: MeetingActionsSettings) {
        self.found = found
        self.actions = actions
        _address = State(initialValue: address)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Address", comment: "Dictation settings label of the formatting server address")
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .accessibilityHidden(true)
                TextField(text: $address) {
                    Text("Address", comment: "Dictation settings label of the formatting server address")
                }
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(textSize.font(.body))
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(LintelBrand.hairline))
            }
            if let found {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(LintelBrand.statusOk)
                        .accessibilityHidden(true)
                    Text(
                        "Found a server on this Mac · \(found) models",
                        comment: "Writer choice: the server probe worked; how many models it has")
                }
                .font(textSize.font(.callout))
            }
            Text(
                "Works only with a server on this Mac. The quality of the actions depends on the model you run, and Lintel can’t check it.",
                comment: "Writer choice: the limits of a user's own server"
            )
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                MeetingActionsButton(
                    title: String(localized: "Back", comment: "Onboarding button to the previous step")
                ) { actions.perform(.back) }
                MeetingActionsButton(
                    title: String(localized: "Use This Server", comment: "Writer choice: chooses the server"),
                    primary: true
                ) { actions.perform(.useServer(address)) }
            }
        }
    }
}

/// What the model on this Mac misses: plain grey words wherever it is chosen or downloaded, and under its row while it
/// finds the actions.
private struct MeetingActionsModelWarning: View {
    var body: some View {
        Text(verbatim: String(localized: ActionsWriterText.modelWarning))
            .settingsExplanation()
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The model on its way, with how far it is and Cancel.
private struct MeetingActionsDownloading: View {
    let done: Int64
    let actions: MeetingActionsSettings

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        let total = actions.state.modelBytes
        let fraction = total > 0 ? Double(done) / Double(total) : 0
        let percent = Int(fraction * 100)
        let loaded = MeetingActionsChoice.gigabytes(done)
        let size = MeetingActionsChoice.gigabytes(total)
        return HStack(spacing: 12) {
            LintelRing(.processing(progress: fraction), baseSize: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    "Downloading the actions model… \(percent)%",
                    comment: "Settings → Meetings: the actions model download, percent"
                )
                .font(textSize.font(.body, weight: .semibold))
                ProgressView(value: fraction).tint(LintelBrand.accent).accessibilityHidden(true)
                Text(
                    "\(loaded) of \(size). You can keep working.",
                    comment: "Settings → Meetings: downloaded and total size of the actions model"
                )
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.secondaryText)
                MeetingActionsModelWarning()
            }
            MeetingActionsButton(
                title: String(localized: "Cancel", comment: "Button that cancels the model download")
            ) { actions.perform(.cancelDownload) }
        }
    }
}

/// The "Actions" card of the pane.
struct MeetingActionsSection: View {
    let actions: MeetingActionsSettings

    @Environment(\.lintelTextSize) private var textSize

    private var state: MeetingActionsSettingsState { actions.state }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { state.findsActions }, set: { actions.perform(.setFindsActions($0)) })) {
                label(
                    Text("Find actions after each meeting", comment: "Settings → Meetings: the actions switch"),
                    help: state.takesTasks
                        ? Text(
                            "Lintel prepares emails, events and issues from what was agreed. Lintel carries out none of them until you approve it. Needs notes.",
                            comment: "Settings → Meetings: help under Find actions after each meeting")
                        : Text(
                            "Lintel prepares emails and events from what was agreed. Lintel carries out none of them until you approve it. Tasks stay in your notes. Needs notes.",
                            comment: "Settings → Meetings: the same help with no app that takes tasks"))
            }
            // "Open Settings" of the Actions tab ends on this card.
            .lintelSettingsAnchor(WorkspaceRoute.Kind.showActionsSettings)
            if state.findsActions, state.knowsWriter, !state.needsWriter {
                writerRow
                // A row of its own, as wide as the card.
                if state.writer == .thisMac { MeetingActionsModelWarning() }
                if let writer = state.findsActionsInsteadOfThisMac {
                    MeetingActionsModelReady(writer: writer, actions: actions)
                } else if state.isChanging, !isDownloading {
                    MeetingActionsSteps(actions: actions)
                }
            }
            // A download stays on the card, with its Cancel, whoever finds actions and also with the switch off.
            if case .downloading(let done) = state.localModel {
                MeetingActionsDownloading(done: done, actions: actions)
            } else if state.findsActions, state.knowsWriter, state.needsWriter {
                MeetingActionsChoice(actions: actions)
            }
            if state.offers.contains(.inboxRetention) {
                MenuPicker(
                    selection: Binding(get: { state.inboxDays }, set: { actions.perform(.setInboxDays($0)) }),
                    title: Text("Keep done actions in the inbox for", comment: "Settings → Meetings: inbox retention")
                ) {
                    ForEach(MeetingActionsSettingsState.inboxChoices, id: \.self) { days in
                        Text(verbatim: Self.daysTitle(days)).font(textSize.font(.body)).tag(days)
                    }
                } label: {
                    label(
                        Text("Keep done actions in the inbox for", comment: "Settings → Meetings: inbox retention"),
                        help: Text(
                            "They stay in the meeting’s Actions tab. Waiting actions never leave the inbox.",
                            comment: "Settings → Meetings: help under the inbox retention"))
                }
            }
            if state.offers.contains(.calendar) {
                Toggle(isOn: Binding(get: { state.usesCalendar }, set: { actions.perform(.setUsesCalendar($0)) })) {
                    label(
                        Text("Use my calendar for meetings", comment: "Settings → Meetings: the calendar switch"),
                        help: Text(
                            "Lintel reads the guests of the invite for this meeting to fill addresses on cards and to name speakers. It never reads your other events. macOS asks for calendar access when you turn this on.",
                            comment: "Settings → Meetings: help under Use my calendar for meetings"))
                }
            }
        } header: {
            Text("Actions", comment: "Settings → Meetings: title of the group about actions after a meeting")
                .settingsSectionHeader()
        } footer: {
            if state.offers.contains(.calendar) {
                Text(
                    "Off by default: “Use my calendar for meetings”. Without it, addresses are typed on the card.",
                    comment: "Settings → Meetings: footer of the actions group"
                )
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var isDownloading: Bool {
        if case .downloading = state.localModel { true } else { false }
    }

    private var writerRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                // Only the model on this Mac is checked (its file is there); Claude and a server are not asked here.
                if state.writer == .thisMac {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(LintelBrand.statusOk)
                            .accessibilityHidden(true)
                        Text(
                            verbatim: String(
                                localized: "Ready (writer)", defaultValue: "Ready",
                                comment: "Settings → Meetings: the writer of actions can be used"))
                    }
                    .settingsValue()
                    .fixedSize()
                }
                if state.offersAChange, !state.isChanging {
                    MeetingActionsButton(
                        title: String(localized: "Change…", comment: "Button that changes a choice")
                    ) { actions.perform(.change) }
                }
            }
        } label: {
            label(
                Text("Actions are found by", comment: "Settings → Meetings: the row that says who finds actions"),
                help: Text(verbatim: writerLine))
        }
    }

    private var writerLine: String {
        switch state.writer {
        // "For actions only" would not be true while Claude writes the notes as well.
        case .claude where state.notesOnThisMac:
            return String(
                localized: "Claude (for actions only)",
                comment: "Settings → Meetings: Claude finds the actions")
        case .claude, .claudeForNotes:
            return String(
                localized: "Claude (also writes your notes)",
                comment: "Settings → Meetings: Claude finds the actions because it writes the notes")
        case .server(let address):
            return String(
                localized: "My server · \(address)",
                comment: "Settings → Meetings: the user's server finds the actions; host and port")
        case .thisMac:
            let name = state.modelName
            return String(
                localized: "This Mac · \(name)", comment: "Settings → Meetings: the built-in model; its name")
        case nil:
            return String(localized: "Not chosen yet", comment: "Settings → Meetings: nobody finds the actions yet")
        }
    }

    static func daysTitle(_ days: Int) -> String {
        days == 0
            ? String(localized: "Forever", comment: "Settings → Meetings: done actions stay in the inbox")
            : String(localized: "\(days) days", comment: "Clipboard retention choice, a number of days")
    }

    private func label(_ title: Text, help: Text) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title.font(textSize.font(.body))
            help.settingsExplanation()
        }
    }
}
