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
    /// The running app: no server is offered (there is none yet; the design gallery draws it). Without `model` only
    /// Claude and "Not now" are, and nothing is said about a model on this Mac.
    var isClaudeOnly = false
    /// The model on this Mac as a way beside Claude.
    var model: ActionModelChoice?
    /// Claude is the only assistant there is: the title and the words under it say so.
    var only: ActionOnlyAssistant?

    var title: String {
        if only != nil { return String(localized: ActionsWriterText.onlyClaudeTitle) }
        // The words of the card of Settings.
        switch model?.state {
        case .download, .noSpace: return ActionStrings.writerDownloadTitle
        case .downloaded:
            return String(localized: "Actions are paused", comment: "Settings → Meetings: the quiet bar after Not now")
        case .downloading, nil: break
        }
        if isClaudeOnly { return ActionStrings.writerChooseTitle }
        return downloadSize == nil ? ActionStrings.writerWeakTitle : ActionStrings.writerDownloadTitle
    }

    var text: String {
        if let only {
            return String(localized: ActionsWriterText.onlyClaude(notesOnThisMac: only.notesOnThisMac))
        }
        switch model?.state {
        case .download, .noSpace:
            return downloadSize.map(ActionStrings.writerDownloadText) ?? ActionStrings.writerWeakText
        case .downloaded:
            return model?.notesOnThisMac == true
                ? String(localized: ActionsWriterText.chooseWhileNotesAreLocal)
                : String(
                    localized: "Choose how Lintel finds them.", comment: "Settings → Meetings: under Actions are paused"
                )
        case .downloading, nil: break
        }
        if isClaudeOnly { return ActionStrings.writerChooseText }
        return downloadSize.map(ActionStrings.writerDownloadText) ?? ActionStrings.writerWeakText
    }

    /// Why this Mac has no model to choose, under the words above.
    var memoryLine: String? {
        only?.memoryNeeded.map { String(localized: ActionsWriterText.memoryNeeded($0)) }
    }

    /// What the model on this Mac misses, wherever it can be downloaded or chosen.
    var warning: String? {
        model == nil && downloadSize == nil ? nil : String(localized: ActionsWriterText.modelWarning)
    }

    /// The button that downloads, continues or looks for room again.
    var downloadTitle: String? {
        guard let model else { return downloadSize.map(ActionStrings.writerDownload) }
        switch model.state {
        case .noSpace:
            return String(
                localized: "Check Again",
                comment:
                    "Button that reads a permission's or an AI provider’s state again (Full Disk Access, Permissions, Meetings, Dictation)"
            )
        case .download(_, let remaining):
            if model.problem != nil {
                return String(
                    localized: "Try Again",
                    comment: "Meetings onboarding: continues the notes model download where it stopped")
            }
            if let remaining {
                let left = ActionWriterChoice.gigabytes(remaining)
                return String(
                    localized: "Continue Download (\(left) left)",
                    comment: "Meetings onboarding: resumes a notes model download that stopped part of the way")
            }
            return downloadSize.map(ActionStrings.writerDownload)
        case .downloading, .downloaded:
            return nil
        }
    }

    static func gigabytes(_ bytes: Int64) -> String {
        // The number and its unit stay on one line.
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            .replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// The choice as `model` makes it: its size, or the bar of its download.
    static func of(
        step: Step, only: ActionOnlyAssistant?, model: ActionModelChoice?
    ) -> ActionWriterChoice {
        var choice = ActionWriterChoice(step: step, isClaudeOnly: true, model: model, only: only)
        switch model?.state {
        case .download(let bytes, _): choice.downloadSize = gigabytes(bytes)
        case .downloading(let done, let total):
            choice.step = .downloading(
                percent: total > 0 ? Int(done * 100 / total) : 0, done: gigabytes(done), total: gigabytes(total))
        case .noSpace(let bytes): choice.downloadSize = gigabytes(bytes)
        case .downloaded, nil: break
        }
        return choice
    }
}

/// What the Actions tab of a meeting draws. `ActionContract` has no place for `missingTasks` and `writer` yet.
struct ActionsTabContent: Sendable, Equatable {
    var status: ActionDetectionStatus
    /// `status` is `none` because a search was cut off before its end.
    var isInterrupted = false
    var items: [ActionItem] = []
    var contexts: [ActionKey: ActionCardContext] = [:]
    /// The one card that is open.
    var openKey: ActionKey?
    /// Cards dismissed from their closed row, as they were then (`ActionsModel.dismissedInPlace`).
    var dismissedInPlace: [ActionKey: ActionItem] = [:]
    var missingTasks: ActionMissingTasks?
    var writer: ActionWriterChoice?
    /// An assistant is chosen and this meeting waits for the user to ask it.
    var searchOffer: ActionAssistant?
    /// Why the meeting waits for that click, where its age is the reason.
    var searchWait: ActionSearchWait?
    /// Nobody looked at this meeting (`status` is `none`) and the user may ask.
    var firstSearch: ActionFirstSearch?
    /// The assistant that wrote the notes and waits for the user's yes to find actions too.
    var consentOffer: ActionAssistant?
    /// A click that chooses Claude is looking at its program.
    var isCheckingAssistant = false
    /// Why that click stored nothing, or why the meeting's search failed.
    var assistantProblem: ActionAssistantProblem?
    /// An app that takes a task is connected.
    var takesTasks = false
    /// This meeting's notes have a task now.
    var hasNoteTasks = false
    /// Set while Claude is the only assistant there is.
    var onlyAssistant: ActionOnlyAssistant?
    /// The model on this Mac looked for this meeting's actions.
    var searchedOnThisMac = false

    /// The click that looks for this meeting's actions is always "Find Actions", whoever it sends to: "Use Claude"
    /// and "Use This Server" name a choice of model.
    @MainActor func searchButton(for _: ActionAssistant) -> String { ActionStrings.buttonFindActions }

    /// What the empty tab says: of tickets only with an app for them, of tasks in Notes only when there are some.
    var emptyText: String {
        [
            takesTasks ? ActionStrings.noneText : ActionStrings.noneTextNoTasks,
            hasNoteTasks ? ActionStrings.noneTasksInNotes : nil,
        ].compactMap(\.self).joined(separator: " ")
    }

    /// No assistant to find actions with, and no choice of one to offer here: Settings is where it is made.
    var sendsToSettings: Bool {
        guard case .needsWriter(let asked) = status else { return false }
        // A download under way is shown, also after "Not now".
        if case .downloading = writer?.step { return false }
        // Somebody is chosen and this meeting has its own click.
        if firstSearch != nil { return false }
        return asked || writer == nil
    }

    /// What the tab says above its button to Settings. After "Not now" with only Claude to choose, it names it.
    var settingsText: String {
        if case .needsWriter(asked: true) = status, onlyAssistant != nil {
            return ActionStrings.detectNotNowOnlyClaudeText
        }
        return ActionStrings.detectNotNowText
    }

    /// The tab's words already send the user to the actions' card with a button of their own, so the quiet link to
    /// the same card would say it twice.
    var hasSettingsButton: Bool { sendsToSettings && consentOffer == nil && searchOffer == nil }

    /// The link lines up with the cards' left edge; under a state in the middle of the tab it stands in the middle.
    var listsCards: Bool {
        if case .ready = status { true } else { false }
    }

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

    /// The list as it read before its rows were dismissed where they stand; `nil` while none was.
    var beforeRowDismissals: ActionsTabContent? {
        guard !dismissedInPlace.isEmpty else { return nil }
        var before = self
        before.items = items.map { dismissedInPlace[$0.key] ?? $0 }
        before.dismissedInPlace = [:]
        return before
    }
}

/// The clicks of the tab. A view never changes anything by itself.
@MainActor
struct ActionsHandlers {
    var card: (ActionKey) -> ActionCardHandlers = { _ in ActionCardHandlers() }
    var toggle: (ActionKey) -> Void = { _ in }
    /// "Dismiss" and "Undo" of a closed row.
    var dismissRow: (ActionKey) -> Void = { _ in }
    var restoreRow: (ActionKey) -> Void = { _ in }
    var showNotes: () -> Void = {}
    var retryDetection: () -> Void = {}
    var findActions: (ActionAssistant) -> Void = { _ in }
    var findFirstActions: (ActionAssistant?) -> Void = { _ in }
    var allowActions: (ActionAssistant) -> Void = { _ in }
    var searchAgain: () -> Void = {}
    var openSettings: () -> Void = {}
    var downloadActionsModel: () -> Void = {}
    var useThisMac: () -> Void = {}
    var cancelDownload: () -> Void = {}
    var chooseWriter: (ActionWriterChoice.Step) -> Void = { _ in }
    var useClaude: () -> Void = {}
    var takeStep: (ActionsAssistantProblemView.Step) -> Void = { _ in }
    var useServer: (String) -> Void = { _ in }
    var notNow: () -> Void = {}
}

/// The Actions tab of a meeting: the list with one open card, or why there is no list.
struct ActionsTabView: View {
    let content: ActionsTabContent
    var handlers = ActionsHandlers()
    @Environment(\.notesContentHidden) private var isHidden
    @Environment(\.lintelTextSize) private var textSize

    /// While the content is hidden nothing here does anything, "Use Claude" included. A card's own clicks are
    /// held back by the card (`ActionCardBody`).
    private var clicks: ActionsHandlers {
        guard isHidden else { return handlers }
        var none = ActionsHandlers()
        none.card = handlers.card
        return none
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.l * textSize.scale) {
            state
            if !content.hasSettingsButton { settingsLink }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var state: some View {
        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
            switch content.status {
            case .none:
                if content.isInterrupted {
                    ActionsMessage(ring: .idle, title: ActionStrings.detectInterruptedTitle, text: nil) {
                        Button(action: clicks.retryDetection) {
                            Text(verbatim: ActionStrings.buttonFindActions).frame(minHeight: 18 * textSize.scale)
                        }
                        .buttonStyle(LintelPrimaryButtonStyle())
                        showNotesButton
                    }
                } else if let search = content.firstSearch {
                    if search.isUnderWay {
                        finding
                    } else {
                        notYetSearched(ActionStrings.buttonFindActions) { clicks.findFirstActions(search.assistant) }
                    }
                }
            case .finding:
                finding
            case .empty:
                ActionsMessage(
                    ring: .idle, title: ActionStrings.noneTitle, text: content.emptyText
                ) {
                    // No card here would say it.
                    if content.searchedOnThisMac {
                        Text(verbatim: String(localized: ActionsWriterText.modelMissesSome))
                            .font(textSize.font(.callout))
                            .foregroundStyle(LintelBrand.secondaryText)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    showNotesButton
                }
            case .failed:
                ActionsMessage(
                    ring: .idle, title: ActionStrings.detectFailedTitle,
                    text: content.assistantProblem == nil ? ActionStrings.detectFailedText : nil
                ) {
                    assistantProblem
                    Button(action: clicks.retryDetection) {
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
    }

    /// The way to the actions' card of Settings from every state, whatever it says. Its letters line up with the
    /// cards, so the capsule's side padding is taken back.
    private var settingsLink: some View {
        Button(action: clicks.openSettings) {
            Text(verbatim: ActionStrings.linkActionSettings).frame(minHeight: 18 * textSize.scale)
        }
        .buttonStyle(LintelPlainButtonStyle())
        // The same side padding in every layout (the narrow one marks its buttons compact anyway), taken back on the
        // left, so the letters start where the cards do.
        .lintelCompactButtons()
        .padding(.leading, content.listsCards ? -LintelSpacing.m : 0)
        .frame(maxWidth: .infinity, alignment: content.listsCards ? .leading : .center)
    }

    /// What keeps Claude from finding the actions, with the one next step.
    @ViewBuilder private var assistantProblem: some View {
        if let problem = content.assistantProblem {
            ActionsAssistantProblemView(problem: problem, perform: clicks.takeStep)
        }
    }

    /// A button that looks at Claude's program before it does anything.
    private func claudeButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: content.isCheckingAssistant ? ActionStrings.writerChecking : title)
                .frame(minHeight: 18 * textSize.scale)
        }
        .buttonStyle(LintelPrimaryButtonStyle())
        .disabled(content.isCheckingAssistant)
    }

    private var showNotesButton: some View {
        Button(action: clicks.showNotes) {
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
                HStack(spacing: LintelSpacing.m * textSize.scale) {
                    Circle().fill(LintelBrand.fill)
                        .frame(
                            width: ActionIcon.headerSize * textSize.scale,
                            height: ActionIcon.headerSize * textSize.scale)
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().fill(LintelBrand.fill).frame(width: 220, height: 9)
                        Capsule().fill(LintelBrand.fill).frame(width: 140, height: 8)
                    }
                    Spacer(minLength: 0)
                }
                .padding(LintelSpacing.l * textSize.scale)
                .overlay(
                    RoundedRectangle(cornerRadius: LintelRadius.card)
                        .strokeBorder(LintelBrand.hairline, lineWidth: 1)
                )
                .accessibilityHidden(true)
            }
        }
    }

    /// Nobody looked yet and one click does: why, where the meeting's age is the reason.
    private func notYetSearched(_ button: String, action: @escaping () -> Void) -> some View {
        ActionsMessage(
            ring: .idle, title: ActionStrings.detectNotYetTitle,
            text: content.searchWait.map(ActionStrings.detectOlderText)
        ) {
            assistantProblem
            claudeButton(button, action: action)
        }
    }

    @ViewBuilder private func needsWriter(asked: Bool) -> some View {
        if let assistant = content.consentOffer {
            ActionsMessage(
                ring: .idle, title: ActionStrings.detectNotYetTitle, text: ActionStrings.writerNotesQuestion
            ) {
                // The question says who and where to; the list of what goes is the one of every Claude consent.
                ActionsClaudeConsent(showsIntro: false)
                // The yes is for the next meetings too, so the way back is named beside it.
                Text(verbatim: ActionStrings.writerTurnOff)
                    .font(textSize.font(.footnote))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                assistantProblem
                claudeButton(ActionStrings.writerConfirmClaude) { clicks.allowActions(assistant) }
            }
        } else if let assistant = content.searchOffer {
            notYetSearched(content.searchButton(for: assistant)) { clicks.findActions(assistant) }
        } else if let search = content.firstSearch {
            if search.isUnderWay {
                finding
            } else {
                notYetSearched(ActionStrings.buttonFindActions) { clicks.findFirstActions(search.assistant) }
            }
        } else if content.sendsToSettings {
            ActionsMessage(ring: .idle, title: ActionStrings.detectNotYetTitle, text: content.settingsText) {
                Button(action: clicks.openSettings) {
                    Text(verbatim: ActionStrings.buttonOpenSettings).frame(minHeight: 18 * textSize.scale)
                }
                .buttonStyle(LintelPrimaryButtonStyle())
            }
        } else {
            ActionsMessage(ring: .idle, title: ActionStrings.detectNotYetTitle, text: nil) {}
            if let writer = content.writer {
                ActionWriterChoiceView(
                    choice: writer, handlers: clicks, isChecking: content.isCheckingAssistant,
                    problem: content.assistantProblem)
            }
        }
    }

    @ViewBuilder private var list: some View {
        if let missing = content.missingTasks {
            ActionMissingTasksBox(missing: missing, handlers: clicks)
        }
        let before = content.beforeRowDismissals
        ZStack(alignment: .topLeading) {
            heading(content)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            // Room for the heading as it was before a row was dismissed: a shorter one would move the rows up.
            if let before { heading(before).hidden().accessibilityHidden(true) }
        }
        ForEach(content.items) { item in
            ActionRow(
                presentation: content.presentation(of: item), isOpen: content.openKey == item.key,
                handlers: clicks.card(item.key),
                before: content.dismissedInPlace[item.key].map {
                    ActionCardPresentation($0, content.context(of: item))
                },
                dismiss: { clicks.dismissRow(item.key) },
                restore: { clicks.restoreRow(item.key) }
            ) {
                clicks.toggle(item.key)
            }
        }
        // It also stays while a dismissed row can still be undone, so the list keeps its height.
        if ActionTrustLine.applies(to: (before ?? content).items) { ActionTrustLine() }
    }

    private func heading(_ content: ActionsTabContent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if content.waiting.isEmpty {
                Label(ActionStrings.allDoneTitle, systemImage: "checkmark")
                    .font(textSize.font(.headline))
                Text(verbatim: ActionStrings.allDoneSub(done: content.doneCount, dismissed: content.dismissedCount))
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: header(content))
                    .font(textSize.font(.headline))
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: ActionStrings.headerSub)
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func header(_ content: ActionsTabContent) -> String {
        var parts = [ActionStrings.headerCount(content.items.count)]
        if content.needingYou > 0 { parts.append(ActionStrings.headerNeedsYou(content.needingYou)) }
        return parts.joined(separator: " · ")
    }
}

/// "None of this is sent, booked or created until you click."
struct ActionTrustLine: View {
    /// Whether one of these actions still waits for the user's decision: a promise about the next click means nothing
    /// once none does.
    static func applies(to items: [ActionItem]) -> Bool {
        items.contains { item in
            switch item.state {
            case .holding, .running, .done, .dismissed: false
            default: true
            }
        }
    }

    var body: some View {
        ActionFootnote(symbol: "lock", text: ActionStrings.trust)
    }
}

/// One action of the list: the header, and under it the card when the row is open, or one line once the action left
/// the user's hands. A closed row that waits for the user also has "Dismiss" (`ActionClosedRow`), and once that was
/// used it says so in the same place (`ActionDismissedRow`).
struct ActionRow: View {
    let presentation: ActionCardPresentation
    let isOpen: Bool
    var handlers: ActionCardHandlers
    /// The card as its closed row showed it when that row's "Dismiss" was used; `nil` for any other.
    var before: ActionCardPresentation?
    var dismiss: () -> Void = {}
    var restore: () -> Void = {}
    var toggle: () -> Void
    @Environment(\.lintelTextSize) private var textSize

    private var canOpen: Bool {
        switch presentation.item.state {
        case .holding, .running, .done, .dismissed: false
        default: true
        }
    }

    var body: some View {
        if let before, presentation.item.state == .dismissed {
            ActionDismissedRow(title: presentation.title, restore: restore) {
                ActionClosedRow(presentation: before)
            }
        } else if canOpen, !isOpen, presentation.buttons.contains(where: { $0.id == .dismiss }) {
            ActionClosedRow(presentation: presentation, dismiss: dismiss, open: toggle)
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
            // A row that cannot open is not a disabled button: its title and state stay as readable as any other.
            if canOpen {
                Button(action: toggle) {
                    ActionCardHeader(presentation: presentation, isOpen: isOpen)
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
                    .modifier(ActionCardIndent(item: presentation.item))
            }
        }
        .padding(LintelSpacing.l * textSize.scale)
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: LintelRadius.card)
                .strokeBorder(
                    isOpen && canOpen ? LintelBrand.accent : LintelBrand.hairline,
                    lineWidth: isOpen && canOpen ? 2 : 1))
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
    var isChecking: Bool
    var problem: ActionAssistantProblem?
    @State private var address: String
    @Environment(\.lintelTextSize) private var textSize

    init(
        choice: ActionWriterChoice, handlers: ActionsHandlers, isChecking: Bool = false,
        problem: ActionAssistantProblem? = nil
    ) {
        self.choice = choice
        self.handlers = handlers
        self.isChecking = isChecking
        self.problem = problem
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
                    id: "writer", symbol: "exclamationmark.triangle", title: choice.title, text: choice.text,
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
        VStack(alignment: .leading, spacing: 8) {
            if let memory = choice.memoryLine { body(memory) }
            if let warning = choice.warning { quiet(warning) }
            if let reason = choice.model?.problem { body(reason) }
            buttons
        }
        .padding(.top, 6)
    }

    private var buttons: some View {
        WrappingRow(spacing: 8, lineSpacing: 8) {
            if let title = choice.downloadTitle {
                primary(title, action: handlers.downloadActionsModel)
            }
            secondary(ActionStrings.writerUseClaude) { handlers.chooseWriter(.consent) }
            if choice.model?.state == .downloaded {
                secondary(
                    String(localized: "Use This Mac", comment: "Writer choice: chooses the model on this Mac"),
                    action: handlers.useThisMac)
            }
            if !choice.isClaudeOnly {
                secondary(ActionStrings.writerUseServer) {
                    handlers.chooseWriter(.server(address: "", models: nil))
                }
            }
            secondary(ActionStrings.writerNotNow, action: handlers.notNow)
        }
    }

    private var consent: some View {
        panel {
            // The consent of Settings → Meetings: the words of what goes to Claude are in one place.
            ActionsClaudeConsent()
            if choice.isClaudeOnly { body(ActionStrings.writerCoversNext) }
            if let problem {
                ActionsAssistantProblemView(problem: problem, perform: handlers.takeStep)
            }
            WrappingRow(spacing: 8, lineSpacing: 8) {
                secondary(ActionStrings.writerBack) { handlers.chooseWriter(.options) }
                primary(
                    isChecking ? ActionStrings.writerChecking : ActionStrings.writerConfirmClaude,
                    action: handlers.useClaude
                )
                .disabled(isChecking)
            }
        }
    }

    private func server(models: Int?) -> some View {
        panel {
            Text(verbatim: ActionStrings.writerAddress).font(textSize.font(.callout, weight: .semibold))
            LintelLineField(ActionStrings.writerAddress, text: $address)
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
        HStack(alignment: .top, spacing: LintelSpacing.m * textSize.scale) {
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
                quiet(String(localized: ActionsWriterText.modelWarning))
            }
            secondary(ActionStrings.writerCancel, action: handlers.cancelDownload)
        }
        .padding(LintelSpacing.l * textSize.scale)
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: LintelRadius.card).strokeBorder(LintelBrand.hairline, lineWidth: 1))
    }

    private func panel(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 8))
            .padding(.top, 6)
    }

    private func quiet(_ text: String) -> some View {
        body(text).foregroundStyle(LintelBrand.secondaryText)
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
