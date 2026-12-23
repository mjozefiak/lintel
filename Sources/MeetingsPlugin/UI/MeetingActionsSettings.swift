import LintelUI
import SwiftUI

/// What the "Actions" rows of Settings → Meetings show (spec `2026-12-09-post-meeting-actions`: D4, D8, R1, I7, I22,
/// D23; prototype iteration 5 `v5-settings.js`). A plain value: nothing in the running app builds one yet, so the pane
/// shows no actions rows; the design gallery draws it.
struct MeetingActionsSettingsState: Equatable, Sendable {
    /// The built-in actions model on this Mac.
    enum LocalModel: Equatable, Sendable {
        case installed
        /// The Mac can run it, nobody has downloaded it (R1: the download is offered first).
        case downloadable
        case downloading(done: Int64)
        /// Below the memory floor (D8).
        case tooWeak
    }

    /// The writer the user chose instead of the built-in model.
    enum Writer: Equatable, Sendable {
        case claude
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

    var findsActions = true
    var localModel = LocalModel.installed
    /// The size of the built-in actions model, in bytes.
    var modelBytes: Int64 = 0
    var modelName = ""
    var writer: Writer?
    /// "Not now" was pressed once (I7): only the quiet bar remains.
    var saidNotNow = false
    var choiceStep = ChoiceStep.options
    /// 0 = forever.
    var inboxDays = 7
    var usesCalendar = false

    /// No writer can find actions yet.
    var needsWriter: Bool { writer == nil && localModel != .installed }

    static let inboxChoices = [1, 7, 30, 0]
}

enum MeetingActionsSettingsIntent: Equatable, Sendable {
    case setFindsActions(Bool)
    case setInboxDays(Int)
    case setUsesCalendar(Bool)
    case download
    case cancelDownload
    case showClaudeConsent
    case useClaude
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

/// The banner over the pane while actions are on and nothing can find them: the choice, the download, or the quiet
/// "Actions are paused" bar after "Not now".
struct MeetingActionsBanner: View {
    let actions: MeetingActionsSettings

    @Environment(\.lintelTextSize) private var textSize

    private var state: MeetingActionsSettingsState { actions.state }

    var body: some View {
        if state.findsActions, state.needsWriter {
            Section {
                if case .downloading(let done) = state.localModel {
                    downloading(done: done)
                } else if state.saidNotNow {
                    paused
                } else {
                    choice
                }
            }
        }
    }

    private var paused: some View {
        HStack(spacing: 10) {
            warning
            VStack(alignment: .leading, spacing: 2) {
                Text("Actions are paused", comment: "Settings → Meetings: the quiet bar after Not now")
                    .font(textSize.font(.body, weight: .semibold))
                Text("Choose how Lintel finds them.", comment: "Settings → Meetings: under Actions are paused")
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
            }
            Spacer(minLength: 8)
            button(String(localized: "Choose…", comment: "Settings → Meetings: opens the writer choice")) {
                actions.perform(.choose)
            }
        }
    }

    private func downloading(done: Int64) -> some View {
        let fraction = state.modelBytes > 0 ? Double(done) / Double(state.modelBytes) : 0
        let percent = Int(fraction * 100)
        let loaded = Self.gigabytes(done)
        let size = Self.gigabytes(state.modelBytes)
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
            }
            button(String(localized: "Cancel", comment: "Button that cancels the model download")) {
                actions.perform(.cancelDownload)
            }
        }
    }

    private var choice: some View {
        HStack(alignment: .top, spacing: 10) {
            warning
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: choiceTitle).font(textSize.font(.body, weight: .semibold))
                Text(verbatim: choiceBody)
                    .font(textSize.font(.callout))
                    .fixedSize(horizontal: false, vertical: true)
                switch state.choiceStep {
                case .options: options
                case .claudeConsent: claudeConsent
                case .serverAddress(let address, let found):
                    ServerChoice(address: address, found: found, actions: actions)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var warning: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(LintelBrand.statusAttention)
            .accessibilityHidden(true)
    }

    private var choiceTitle: String {
        state.localModel == .downloadable
            ? String(localized: "Download the actions model?", comment: "Settings → Meetings: the writer choice title")
            : String(
                localized: "This Mac can’t run the actions model",
                comment: "Settings → Meetings: the writer choice title on a Mac with too little memory")
    }

    private var choiceBody: String {
        guard state.localModel == .downloadable else {
            return String(
                localized: "Choose how Lintel finds actions. Your notes stay on this Mac either way.",
                comment: "Settings → Meetings: the writer choice on a Mac with too little memory")
        }
        let size = Self.gigabytes(state.modelBytes)
        return String(
            localized:
                "Lintel finds actions with a larger model that runs on this Mac and works without internet. It needs \(size). Or choose another way.",
            comment: "Settings → Meetings: why the actions model is offered; its size")
    }

    @ViewBuilder private var options: some View {
        let buttons = Group {
            if state.localModel == .downloadable {
                let size = Self.gigabytes(state.modelBytes)
                button(
                    String(localized: "Download (\(size))", comment: "Button that downloads a model; its size"),
                    primary: true
                ) { actions.perform(.download) }
            }
            button(String(localized: "Use Claude…", comment: "Writer choice: opens Claude's consent")) {
                actions.perform(.showClaudeConsent)
            }
            button(String(localized: "Use My Server…", comment: "Writer choice: opens the server address")) {
                actions.perform(.showServerAddress)
            }
            button(String(localized: "Not now", comment: "Button that postpones a choice")) {
                actions.perform(.notNow)
            }
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }
            VStack(alignment: .leading, spacing: 6) { buttons }
        }
    }

    private var claudeConsent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(LintelBrand.secondaryText)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        "Your meeting’s transcript goes to Anthropic",
                        comment: "Writer choice: what choosing Claude sends, title"
                    )
                    .fontWeight(.semibold)
                    // No dictionary terms: ADR 0013 sends none with the actions request (spec, open question 1).
                    Text(
                        "Meeting transcripts and speaker names leave this Mac and go to Anthropic to find actions. Your notes stay on this Mac. Choosing this is your consent.",
                        comment: "Writer choice: what choosing Claude sends"
                    )
                    .foregroundStyle(LintelBrand.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(textSize.font(.callout))
            HStack(spacing: 8) {
                button(String(localized: "Back", comment: "Onboarding button to the previous step")) {
                    actions.perform(.back)
                }
                button(
                    String(localized: "Use Claude", comment: "Writer choice: consents and chooses Claude"),
                    primary: true
                ) { actions.perform(.useClaude) }
            }
        }
    }

    private func button(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        MeetingActionsButton(title: title, primary: primary, action: action)
    }

    static func gigabytes(_ bytes: Int64) -> String {
        // The number and its unit stay on one line.
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            .replacingOccurrences(of: " ", with: "\u{00A0}")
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

/// The "Actions" group of the pane.
struct MeetingActionsSection: View {
    let actions: MeetingActionsSettings

    @Environment(\.lintelTextSize) private var textSize

    private var state: MeetingActionsSettingsState { actions.state }

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { state.findsActions }, set: { actions.perform(.setFindsActions($0)) })) {
                label(
                    Text("Find actions after each meeting", comment: "Settings → Meetings: the actions switch"),
                    help: Text(
                        "Lintel prepares emails, invites and tickets from what was agreed. Nothing is sent until you approve it. Needs notes.",
                        comment: "Settings → Meetings: help under Find actions after each meeting"))
            }
            .toggleStyle(.switch)
            writerRow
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
            Toggle(isOn: Binding(get: { state.usesCalendar }, set: { actions.perform(.setUsesCalendar($0)) })) {
                label(
                    Text("Use my calendar for meetings", comment: "Settings → Meetings: the calendar switch"),
                    help: Text(
                        "Lintel reads the guests of the invite for this meeting to fill addresses on cards and to name speakers. It never reads your other events. macOS asks for calendar access when you turn this on.",
                        comment: "Settings → Meetings: help under Use my calendar for meetings"))
            }
            .toggleStyle(.switch)
        } header: {
            Text("Actions", comment: "Settings → Meetings: title of the group about actions after a meeting")
                .settingsSectionHeader()
        } footer: {
            Text(
                "Off by default: “Use my calendar for meetings”. Without it, addresses are typed on the card.",
                comment: "Settings → Meetings: footer of the actions group"
            )
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var writerRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: state.needsWriter ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(state.needsWriter ? LintelBrand.statusAttention : LintelBrand.statusOk)
                        .accessibilityHidden(true)
                    Text(
                        verbatim: state.needsWriter
                            ? String(localized: "Choose", comment: "Settings → Meetings: no writer is chosen (status)")
                            : String(
                                localized: "Ready (writer)", defaultValue: "Ready",
                                comment: "Settings → Meetings: the writer of actions can be used")
                    )
                    .foregroundStyle(LintelBrand.secondaryText)
                }
                .font(textSize.font(.callout))
                .fixedSize()
                MeetingActionsButton(title: String(localized: "Change…", comment: "Button that changes a choice")) {
                    actions.perform(.change)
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
        case .claude:
            return String(
                localized: "Claude (your notes stay on this Mac)",
                comment: "Settings → Meetings: Claude finds the actions")
        case .server(let address):
            return String(
                localized: "My server · \(address)",
                comment: "Settings → Meetings: the user's server finds the actions; host and port")
        case nil where state.localModel == .installed:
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
            help.font(textSize.font(.callout)).foregroundStyle(LintelBrand.secondaryText)
        }
    }
}
