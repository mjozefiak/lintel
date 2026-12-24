import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// The answer to "was the list cut off?": Lintel kept the complete tasks and can look again.
enum ActionMissingTasks: Sendable, Equatable {
    case offered
    case searching
    case nothingMore
}

/// How actions can be found when nothing that finds them is chosen yet.
struct ActionWriterChoice: Sendable, Equatable {
    enum Step: Sendable, Equatable {
        case options
        case consent
        case server(address: String, models: Int?)
        case downloading(percent: Int, done: String, total: String)
    }

    /// The size of the actions model; `nil` on a Mac that cannot run it.
    var downloadSize: String?
    var step: Step = .options
}

/// What the Actions tab of a meeting draws. `ActionContract` has no place for `missingTasks` and `writer` yet.
struct ActionsTabContent: Sendable, Equatable {
    var status: ActionDetectionStatus
    var items: [ActionItem] = []
    var contexts: [ActionKey: ActionCardContext] = [:]
    /// The one card that is open.
    var openKey: ActionKey?
    var missingTasks: ActionMissingTasks?
    var writer: ActionWriterChoice?

    func context(of item: ActionItem) -> ActionCardContext {
        contexts[item.key] ?? ActionCardContext(appName: "")
    }

    func presentation(of item: ActionItem) -> ActionCardPresentation {
        ActionCardPresentation(item, context(of: item))
    }

    /// Actions neither done nor dismissed.
    var waiting: [ActionItem] {
        items.filter {
            switch $0.state {
            case .done, .dismissed: false
            default: true
            }
        }
    }

    var needingYou: Int {
        waiting.filter { [.attention, .error].contains(presentation(of: $0).status.tone) }.count
    }

    var doneCount: Int {
        items.filter { if case .done = $0.state { true } else { false } }.count
    }

    var dismissedCount: Int {
        items.filter { $0.state == .dismissed }.count
    }
}

/// The clicks of the tab. A view never changes anything by itself.
@MainActor
struct ActionsHandlers {
    var card: (ActionKey) -> ActionCardHandlers = { _ in ActionCardHandlers() }
    var toggle: (ActionKey) -> Void = { _ in }
    var showNotes: () -> Void = {}
    var retryDetection: () -> Void = {}
    var searchAgain: () -> Void = {}
    var openSettings: () -> Void = {}
    var downloadActionsModel: () -> Void = {}
    var cancelDownload: () -> Void = {}
    var chooseWriter: (ActionWriterChoice.Step) -> Void = { _ in }
    var useClaude: () -> Void = {}
    var useServer: (String) -> Void = { _ in }
    var notNow: () -> Void = {}
}

/// The Actions tab of a meeting: the list with one open card, or why there is no list.
struct ActionsTabView: View {
    let content: ActionsTabContent
    var handlers = ActionsHandlers()
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
            switch content.status {
            case .none:
                EmptyView()
            case .finding:
                finding
            case .empty:
                ActionsMessage(
                    ring: .idle, title: ActionStrings.noneTitle, text: ActionStrings.noneText
                ) {
                    showNotesButton
                }
            case .failed:
                ActionsMessage(
                    ring: .idle, title: ActionStrings.detectFailedTitle, text: ActionStrings.detectFailedText
                ) {
                    Button(action: handlers.retryDetection) {
                        Text(verbatim: ActionStrings.buttonTryAgain).frame(minHeight: 18 * textSize.scale)
                    }
                    .buttonStyle(LintelPrimaryButtonStyle())
                    showNotesButton
                }
            case .needsWriter(let asked):
                needsWriter(asked: asked)
            case .ready:
                list
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var showNotesButton: some View {
        Button(action: handlers.showNotes) {
            Text(verbatim: ActionStrings.buttonShowNotes).frame(minHeight: 18 * textSize.scale)
        }
        .buttonStyle(LintelSecondaryButtonStyle())
    }

    private var finding: some View {
        VStack(spacing: 10 * textSize.scale) {
            ActionsMessage(
                ring: .processing(progress: nil), title: ActionStrings.findingTitle, text: ActionStrings.findingText
            ) {}
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 10) {
                    Circle().fill(LintelBrand.fill).frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().fill(LintelBrand.fill).frame(width: 220, height: 9)
                        Capsule().fill(LintelBrand.fill).frame(width: 140, height: 8)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14 * textSize.scale)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(LintelBrand.hairline, lineWidth: 1))
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private func needsWriter(asked: Bool) -> some View {
        if asked {
            ActionsMessage(ring: .idle, title: ActionStrings.detectNotYetTitle, text: ActionStrings.detectNotNowText) {
                Button(action: handlers.openSettings) {
                    Text(verbatim: ActionStrings.buttonOpenSettings).frame(minHeight: 18 * textSize.scale)
                }
                .buttonStyle(LintelPrimaryButtonStyle())
            }
        } else {
            ActionsMessage(ring: .idle, title: ActionStrings.detectNotYetTitle, text: nil) {}
            if let writer = content.writer {
                ActionWriterChoiceView(choice: writer, handlers: handlers)
            }
        }
    }

    @ViewBuilder private var list: some View {
        if let missing = content.missingTasks {
            ActionMissingTasksBox(missing: missing, handlers: handlers)
        }
        VStack(alignment: .leading, spacing: 2) {
            if content.waiting.isEmpty {
                Label(ActionStrings.allDoneTitle, systemImage: "checkmark")
                    .font(textSize.font(.headline))
                Text(verbatim: ActionStrings.allDoneSub(done: content.doneCount, dismissed: content.dismissedCount))
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: header)
                    .font(textSize.font(.headline))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: ActionStrings.headerSub)
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        ForEach(content.items) { item in
            ActionRow(
                presentation: content.presentation(of: item), isOpen: content.openKey == item.key,
                handlers: handlers.card(item.key)
            ) {
                handlers.toggle(item.key)
            }
        }
        ActionTrustLine()
    }

    private var header: String {
        var parts = [ActionStrings.headerCount(content.items.count)]
        if content.needingYou > 0 { parts.append(ActionStrings.headerNeedsYou(content.needingYou)) }
        return parts.joined(separator: " · ")
    }
}

/// "Nothing is sent, booked or created until you click."
struct ActionTrustLine: View {
    var body: some View {
        ActionFootnote(symbol: "lock", text: ActionStrings.trust)
    }
}

/// One action of the list: the header, and under it the card when the row is open, or one line once the action left
/// the user's hands.
struct ActionRow: View {
    let presentation: ActionCardPresentation
    let isOpen: Bool
    var handlers: ActionCardHandlers
    var toggle: () -> Void
    @Environment(\.lintelTextSize) private var textSize

    private var canOpen: Bool {
        switch presentation.item.state {
        case .holding, .running, .done, .dismissed: false
        default: true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
            // A row that cannot open is not a disabled button: its title and state stay as readable as any other.
            if canOpen {
                Button(action: toggle) {
                    ActionCardHeader(presentation: presentation)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: presentation.accessibilityRow))
                .accessibilityAddTraits(isOpen ? .isSelected : [])
            } else {
                ActionCardHeader(presentation: presentation)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: presentation.accessibilityRow))
            }
            if isOpen || !canOpen {
                ActionCardBody(presentation: presentation, handlers: handlers)
            }
        }
        .padding(14 * textSize.scale)
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(LintelBrand.hairline, lineWidth: 1))
    }
}

/// A ring, one sentence about it and what can be done, in the middle of the tab.
struct ActionsMessage<Actions: View>: View {
    let ring: LintelRingState
    let title: String
    let text: String?
    @ViewBuilder var actions: Actions
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(spacing: 8 * textSize.scale) {
            // The title under it says what the ring means.
            LintelRing(ring, mark: .meeting, baseSize: 40 * textSize.scale)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(textSize.font(.headline))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let text {
                Text(verbatim: text)
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 20 * textSize.scale)
    }
}

/// "Some tasks may be missing".
private struct ActionMissingTasksBox: View {
    let missing: ActionMissingTasks
    var handlers: ActionsHandlers
    @Environment(\.lintelTextSize) private var textSize

    private var text: String {
        switch missing {
        case .offered: ActionStrings.missingIdle
        case .searching: ActionStrings.missingSearching
        case .nothingMore: ActionStrings.missingFailed
        }
    }

    var body: some View {
        ActionNoticeBox(
            notice: ActionNotice(
                id: "missing", symbol: "exclamationmark.circle", title: ActionStrings.missingTitle, text: text,
                tone: .attention)
        ) {
            if missing != .nothingMore {
                ActionFootnote(symbol: "info.circle", text: ActionStrings.missingKeep)
            }
            WrappingRow(spacing: 8, lineSpacing: 8) {
                switch missing {
                case .offered:
                    button(ActionStrings.missingSearchAgain, action: handlers.searchAgain)
                case .searching:
                    LintelRing(.processing(progress: nil), mark: .meeting, baseSize: 18 * textSize.scale)
                case .nothingMore:
                    button(ActionStrings.buttonShowNotes, action: handlers.showNotes)
                }
            }
            .padding(.top, 2)
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title).frame(minHeight: 18 * textSize.scale)
        }
        .buttonStyle(LintelSecondaryButtonStyle())
    }
}

/// The choice of who finds actions, inline in the tab.
struct ActionWriterChoiceView: View {
    let choice: ActionWriterChoice
    var handlers: ActionsHandlers
    @State private var address: String
    @Environment(\.lintelTextSize) private var textSize

    init(choice: ActionWriterChoice, handlers: ActionsHandlers) {
        self.choice = choice
        self.handlers = handlers
        var address = ""
        if case .server(let current, _) = choice.step { address = current }
        _address = State(initialValue: address)
    }

    var body: some View {
        if case .downloading(let percent, let done, let total) = choice.step {
            downloading(percent: percent, done: done, total: total)
        } else {
            ActionNoticeBox(
                notice: ActionNotice(
                    id: "writer", symbol: "exclamationmark.triangle",
                    title: choice.downloadSize == nil
                        ? ActionStrings.writerWeakTitle : ActionStrings.writerDownloadTitle,
                    text: choice.downloadSize.map(ActionStrings.writerDownloadText) ?? ActionStrings.writerWeakText,
                    tone: .attention)
            ) {
                switch choice.step {
                case .options: options
                case .consent: consent
                case .server(_, let models): server(models: models)
                case .downloading: EmptyView()
                }
            }
        }
    }

    private var options: some View {
        WrappingRow(spacing: 8, lineSpacing: 8) {
            if let size = choice.downloadSize {
                primary(ActionStrings.writerDownload(size), action: handlers.downloadActionsModel)
            }
            secondary(ActionStrings.writerUseClaude) { handlers.chooseWriter(.consent) }
            secondary(ActionStrings.writerUseServer) {
                handlers.chooseWriter(.server(address: "", models: nil))
            }
            secondary(ActionStrings.writerNotNow, action: handlers.notNow)
        }
        .padding(.top, 6)
    }

    private var consent: some View {
        panel {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "lock").accessibilityHidden(true)
                Text(verbatim: ActionStrings.writerConsentTitle)
                    .font(textSize.font(.callout, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            body(ActionStrings.writerConsentText)
            WrappingRow(spacing: 8, lineSpacing: 8) {
                secondary(ActionStrings.writerBack) { handlers.chooseWriter(.options) }
                primary(ActionStrings.writerConfirmClaude, action: handlers.useClaude)
            }
        }
    }

    private func server(models: Int?) -> some View {
        panel {
            Text(verbatim: ActionStrings.writerAddress).font(textSize.font(.callout, weight: .semibold))
            TextField(ActionStrings.writerAddress, text: $address)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(textSize.font(.body))
                .modifier(ActionBox(isInvalid: false))
            if let models {
                ActionFootnote(symbol: "checkmark", text: ActionStrings.writerServerFound(models))
            }
            body(ActionStrings.writerServerHelp)
            WrappingRow(spacing: 8, lineSpacing: 8) {
                secondary(ActionStrings.writerBack) { handlers.chooseWriter(.options) }
                primary(ActionStrings.writerUseThisServer) { handlers.useServer(address) }
            }
        }
    }

    private func downloading(percent: Int, done: String, total: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            LintelRing(
                .processing(progress: Double(percent) / 100), mark: .meeting, baseSize: 22 * textSize.scale)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: ActionStrings.writerDownloading(percent))
                    .font(textSize.font(.callout, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                ProgressView(value: Double(percent), total: 100)
                    .labelsHidden()
                    .tint(LintelBrand.accent)
                body(ActionStrings.writerDownloaded(done: done, total: total))
            }
            secondary(ActionStrings.writerCancel, action: handlers.cancelDownload)
        }
        .padding(12)
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(LintelBrand.hairline, lineWidth: 1))
    }

    private func panel(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 8))
            .padding(.top, 6)
    }

    private func body(_ text: String) -> some View {
        Text(verbatim: text)
            .font(textSize.font(.callout))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(verbatim: title).frame(minHeight: 18 * textSize.scale) }
            .buttonStyle(LintelPrimaryButtonStyle())
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(verbatim: title).frame(minHeight: 18 * textSize.scale) }
            .buttonStyle(LintelSecondaryButtonStyle())
    }
}
