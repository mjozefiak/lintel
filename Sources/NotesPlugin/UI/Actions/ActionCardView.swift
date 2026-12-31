import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// One action with everything the user checks before approving it. It draws the card it is given and calls
/// `handlers` for every click: it changes and sends nothing itself.
struct ActionCardView: View {
    let item: ActionItem
    let context: ActionCardContext
    var handlers = ActionCardHandlers()
    /// Off where a list row above the card already shows the icon, title and state.
    var showsHeader = true
    /// The card's own box; off inside a row or a pane that has one.
    var showsBox = true
    @Environment(\.lintelTextSize) private var textSize

    private var presentation: ActionCardPresentation { ActionCardPresentation(item, context) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
            if showsHeader { ActionCardHeader(presentation: presentation, isOpen: true) }
            ActionCardBody(presentation: presentation, handlers: handlers)
                .id(item.key)
                .modifier(ActionCardIndent(item: item, isOn: showsHeader))
        }
        .padding(showsBox ? LintelSpacing.l * textSize.scale : 0)
        .background(showsBox ? LintelBrand.card : .clear, in: RoundedRectangle(cornerRadius: LintelRadius.card))
        .overlay {
            if showsBox {
                RoundedRectangle(cornerRadius: LintelRadius.card).strokeBorder(LintelBrand.hairline, lineWidth: 1)
            }
        }
    }
}

/// Puts what is under the header at the icon's right edge (64 pt from the card's edge at Medium) where the card
/// shows no fields. A form keeps the whole width.
struct ActionCardIndent: ViewModifier {
    let item: ActionItem
    var isOn = true
    @Environment(\.lintelTextSize) private var textSize

    private var showsFields: Bool {
        switch item.state {
        case .holding, .running, .done, .dismissed: false
        default: !item.fields.isEmpty
        }
    }

    func body(content: Content) -> some View {
        content.padding(
            .leading, isOn && !showsFields ? (ActionIcon.headerSize + LintelSpacing.m) * textSize.scale : 0)
    }
}

/// The type's symbol in a round well.
struct ActionIcon: View {
    /// The well beside a card's title.
    static let headerSize: CGFloat = 36

    let symbol: String
    var size: CGFloat = ActionIcon.headerSize
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Image(systemName: symbol)
            .font(textSize.font(.body))
            .frame(width: size * textSize.scale, height: size * textSize.scale)
            .background(LintelBrand.fill, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The state of a card: a symbol and the word, so the colour never says it alone.
struct ActionStatusBadge: View {
    let status: ActionStatus
    /// On a line of its own the words may wrap; beside something else they never do.
    var wraps = false
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.actionRowIsSelected) private var isOnSelection

    var body: some View {
        HStack(spacing: 4) {
            if !status.symbol.isEmpty {
                Image(systemName: status.symbol)
                    .foregroundStyle(Self.color(status.tone))
                    .accessibilityHidden(true)
            }
            Text(verbatim: status.text)
                .foregroundStyle(
                    status.tone == .neutral && !isOnSelection ? LintelBrand.secondaryText : LintelBrand.ink)
        }
        .font(textSize.font(.callout, weight: .medium))
        .fixedSize(horizontal: !wraps, vertical: true)
    }

    static func color(_ tone: ActionTone) -> Color {
        switch tone {
        case .neutral: LintelBrand.secondaryText
        case .attention: LintelBrand.statusAttention
        case .error: LintelBrand.statusError
        case .ok: LintelBrand.statusOk
        }
    }
}

extension EnvironmentValues {
    /// The view is drawn on a selected row, where grey words are under 4.5:1.
    @Entry var actionRowIsSelected = false
}

struct ActionEditedTag: View {
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Text(verbatim: ActionStrings.edited)
            .font(textSize.font(.caption2, weight: .medium))
            .foregroundStyle(LintelBrand.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(LintelBrand.fill, in: Capsule())
            .fixedSize()
    }
}

/// Every guest by name, right above where the event goes and the button (LIN-57). It wraps as far as it needs.
struct ActionGuestsLine: View {
    let text: String
    let spoken: String
    var note: String?
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: text)
                .font(textSize.lintelFont(.bodyMedium))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: spoken))
            if let note {
                Text(verbatim: note)
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The icon, the title and the state. The state stands beside the title while the title keeps `leastTitleWidth`,
/// and under it in a narrower card.
struct ActionCardHeader: View {
    /// Under this width (at Medium) a title breaks inside its words.
    static let leastTitleWidth: CGFloat = 120

    let presentation: ActionCardPresentation
    /// The card's body stands under it.
    var isOpen = false
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(statusBeside: true)
            row(statusBeside: false)
        }
        .accessibilityElement(children: .combine)
    }

    private func row(statusBeside: Bool) -> some View {
        HStack(alignment: .center, spacing: LintelSpacing.m * textSize.scale) {
            ActionIcon(symbol: presentation.symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: presentation.title)
                    .font(textSize.font(.headline))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: presentation.subline(open: isOpen))
                        .font(textSize.font(.callout))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if presentation.item.isEdited { ActionEditedTag() }
                }
                if !statusBeside {
                    ActionStatusBadge(status: presentation.status, wraps: true).padding(.top, 2)
                }
            }
            .frame(
                minWidth: statusBeside ? Self.leastTitleWidth * textSize.scale : nil,
                idealWidth: Self.leastTitleWidth * textSize.scale, maxWidth: .infinity, alignment: .leading)
            if statusBeside { ActionStatusBadge(status: presentation.status) }
        }
    }
}

/// What is under the header: the whole form while the card waits, one line once it left the user's hands.
struct ActionCardBody: View {
    private let given: ActionCardPresentation
    private let clicks: ActionCardHandlers
    @Environment(\.notesContentHidden) private var isHidden
    /// What the form holds and cannot read: it lives as long as the fields that show it.
    @State private var unreadable: Set<ActionFieldID> = []
    @Environment(\.lintelTextSize) private var textSize

    init(presentation: ActionCardPresentation, handlers: ActionCardHandlers) {
        self.given = presentation
        self.clicks = handlers
    }

    /// While the content is hidden a card does nothing, whatever presses it: the blur stops the pointer and
    /// VoiceOver, not the keyboard. Only the Undo of a countdown that runs stays.
    private var handlers: ActionCardHandlers {
        guard isHidden else { return clicks }
        var none = ActionCardHandlers()
        if case .holding = item.state { none.undo = clicks.undo }
        // A box takes no text while hidden, so these only say what it holds: words composed at that moment.
        none.typeEntry = clicks.typeEntry
        none.typeAddress = clicks.typeAddress
        return none
    }

    private var presentation: ActionCardPresentation {
        var context = given.context
        context.unreadableFields.formUnion(unreadable)
        return ActionCardPresentation(given.item, context)
    }

    private var item: ActionItem { given.item }
    private var context: ActionCardContext { given.context }

    var body: some View {
        switch item.state {
        case .holding:
            ActionHoldLine(presentation: presentation, handlers: handlers)
        case .running:
            HStack(spacing: 8) {
                // The words beside the ring say it; the ring alone knows no progress.
                LintelRing(.processing(progress: nil), mark: .meeting, baseSize: 16 * textSize.scale)
                    .accessibilityHidden(true)
                Text(verbatim: presentation.status.text).font(textSize.font(.callout))
            }
        case .done(let receipt):
            ActionResultLine(
                receipt: receipt, format: context.format, handlers: handlers, guests: presentation.doneGuests)
            if let note = receipt.note {
                ActionWarning(String(localized: note))
            }
            if presentation.offersUndo {
                Button(ActionStrings.buttonUndo, action: handlers.undo)
                    .buttonStyle(ActionLinkStyle())
                    .disabled(context.isUndoing)
            }
            if let failure = context.undoFailure {
                ActionWarning(failure)
                    .onAppear { AccessibilityNotification.Announcement(failure).post() }
            }
        case .dismissed:
            HStack(spacing: 8) {
                Text(verbatim: ActionStrings.statusDismissed)
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                Button(ActionStrings.buttonRestore, action: handlers.restore)
                    .buttonStyle(ActionLinkStyle())
            }
        default:
            open
        }
    }

    private var open: some View {
        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
            ActionEvidence(presentation: presentation, handlers: handlers)
            ForEach(presentation.notices) { notice in
                ActionNoticeBox(notice: notice) {
                    if notice.id == "which", let choice = context.recipientChoice {
                        ActionRecipientButtons(choice: choice, handlers: handlers)
                    }
                    if ["withdrawn", "condition"].contains(notice.id) {
                        ActionAskedWords(presentation: presentation, handlers: handlers)
                        answer(ActionStrings.withdrawnConfirm, action: handlers.confirmPromise)
                    }
                    if notice.id == "model" {
                        answer(ActionStrings.modelConfirm, action: handlers.confirmChecked)
                    }
                    if notice.id == "matters" {
                        answer(ActionStrings.twoMattersConfirm, action: handlers.confirmMergedPeople)
                            .accessibilityLabel(
                                Text(verbatim: ActionStrings.twoMattersConfirmSpoken(presentation.twoMattersCard)))
                    }
                    if notice.id == "check", let field = context.checkField {
                        answer(ActionStrings.checkConfirm) { handlers.confirmField(field) }
                    }
                }
            }
            if let question = presentation.ownerQuestion {
                ActionOwnerQuestion(question: question, presentation: presentation, handlers: handlers)
            }
            if let review = context.speakerReview {
                ActionSpeakerReviewBox(review: review, handlers: handlers)
            }
            if let choice = context.recipientChoice, let person = choice.chosen {
                ActionFootnote(
                    symbol: "checkmark",
                    text: ActionStrings.whichChosen(name: person.name, address: person.address ?? ""))
            }
            ActionFieldsForm(presentation: presentation, handlers: handlers) { field, text in
                if text != nil { unreadable.insert(field) } else { unreadable.remove(field) }
                handlers.unreadable(field, text)
            }
            if let line = presentation.guestsLine {
                ActionGuestsLine(text: line, spoken: presentation.guestsSpoken ?? line, note: presentation.guestsNote)
            }
            via
            if let failure = context.saveFailure {
                ActionNoticeBox(
                    notice: ActionNotice(
                        id: "save", symbol: "exclamationmark.triangle.fill", title: failure, text: nil, tone: .error)
                ) { EmptyView() }
                // Said as it appears: the buttons under it are off and do not say why.
                .onAppear { AccessibilityNotification.Announcement(failure).post() }
            }
            if let notice = presentation.item.notice {
                let text = String(localized: notice)
                ActionNoticeBox(
                    notice: ActionNotice(
                        id: "account", symbol: "exclamationmark.circle.fill", title: text, text: nil, tone: .attention)
                ) { EmptyView() }
                .onAppear { AccessibilityNotification.Announcement(text).post() }
            }
            if let failure = context.draftFailure {
                ActionNoticeBox(
                    notice: ActionNotice(
                        id: "draft", symbol: "exclamationmark.triangle.fill", title: failure, text: nil, tone: .error)
                ) { EmptyView() }
                .onAppear { AccessibilityNotification.Announcement(failure).post() }
            }
            if let asked = context.askedClick {
                ActionWarning(ActionStrings.askedFirst)
                    // Said again with every click, so a click is never silent.
                    .onChange(of: asked.count, initial: true) {
                        AccessibilityNotification.Announcement(ActionStrings.askedFirst).post()
                    }
            }
            if let line = presentation.sharedCalendarLine {
                // A line of its own over the button; its words start where the words of the line above do.
                ActionFootnote(symbol: "arrow.turn.down.right", text: line, hidesSymbol: true)
            }
            ActionButtonsRow(presentation: presentation, handlers: handlers)
        }
    }

    private func answer(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title).frame(minHeight: 18)
        }
        .buttonStyle(LintelSecondaryButtonStyle())
        .padding(.top, 4)
    }

    @ViewBuilder private var via: some View {
        if item.accountChoices.count > 1, let account = context.account {
            HStack(spacing: 6) {
                ActionFootnote(symbol: "paperplane", text: ActionStrings.viaSendsFromLabel)
                Menu {
                    ForEach(item.accountChoices) { choice in
                        Button("\(choice.address) (\(choice.appName))") { handlers.chooseAccount(choice.id) }
                    }
                } label: {
                    ActionPopLabel(text: "\(account.address) (\(account.appName))")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if case .zapierSuggestion = item.layout {
                    ActionFootnote(symbol: "bolt", text: ActionStrings.zapierHead)
                        .padding(.bottom, 4)
                }
                if let text = presentation.viaText {
                    ActionFootnote(symbol: "arrow.turn.down.right", text: text)
                }
                if presentation.offersGoogle {
                    Button(action: handlers.connect) {
                        Label(ActionStrings.viaConnectGoogle, systemImage: "chevron.right")
                            .labelStyle(TrailingIconLabelStyle())
                    }
                    .buttonStyle(ActionLinkStyle())
                }
            }
        }
    }
}

/// The words before the symbol, for "… ›".
struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}

/// Who said the sentence the action came from, the sentence, and the way to it.
struct ActionEvidence: View {
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        if let label = presentation.evidenceLabel, let quote = presentation.item.quote {
            let words = Text(
                "\(Text(verbatim: label).fontWeight(.semibold)) \(Text(verbatim: ActionStrings.evidenceQuote(quote.text)))"
            )
            .font(textSize.font(.callout))
            .textSelection(.enabled)
            // The link sits at the right edge of the quote's line, and under the quote where one line has no room
            // for both: the quote is never cut.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: LintelSpacing.m * textSize.scale) {
                    words.lineLimit(1)
                    Spacer(minLength: 0)
                    link(quote)
                }
                VStack(alignment: .leading, spacing: 2) {
                    words.fixedSize(horizontal: false, vertical: true)
                    link(quote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, LintelSpacing.m * textSize.scale)
            .padding(.vertical, LintelSpacing.s * textSize.scale)
            .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: LintelRadius.field))
        }
    }

    @ViewBuilder private func link(_ quote: ActionQuote) -> some View {
        if quote.startMs != nil {
            Button(ActionStrings.evidenceShowInTranscript) { handlers.showInTranscript(quote) }
                .buttonStyle(ActionLinkStyle())
        }
    }
}

/// What the card's question is about: who said it, when and the words. Where the words are not known, only the way to
/// the transcript.
struct ActionAskedWords: View {
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let line = presentation.askedWordsLine {
                Text(verbatim: line)
                    .font(textSize.font(.callout))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if presentation.linksAskedWords {
                Button(ActionStrings.evidenceShowInTranscript) {
                    handlers.showInTranscript(presentation.askedQuote)
                }
                .buttonStyle(ActionLinkStyle())
            }
        }
    }
}

/// A notice above the form: the symbol in the tone's colour, the words in ink.
struct ActionNoticeBox<Extra: View>: View {
    let notice: ActionNotice
    @ViewBuilder var extra: Extra
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: notice.symbol)
                .foregroundStyle(ActionStatusBadge.color(notice.tone))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let spoken = notice.spoken {
                    words.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: spoken))
                } else {
                    words
                }
                extra
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    notice.tone == .neutral
                        ? LintelBrand.hairline : ActionStatusBadge.color(notice.tone).opacity(0.6),
                    lineWidth: 1))
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: notice.title)
                .font(textSize.font(.callout, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let text = notice.text {
                Text(verbatim: text)
                    .font(textSize.font(.callout))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// "Who will do it?": one button per person, and "No one".
private struct ActionOwnerQuestion: View {
    let question: String
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers

    var body: some View {
        ActionNoticeBox(
            notice: ActionNotice(
                id: "owner", symbol: "questionmark.circle", title: ActionStrings.unsureTitle, text: question,
                tone: .attention)
        ) {
            if let speaker = presentation.item.speaker {
                WrappingRow(spacing: 8, lineSpacing: 8) {
                    ForEach(speaker.candidates) { candidate in
                        let isChosen = speaker.chosenCandidateID == candidate.id
                        Button {
                            handlers.chooseOwner(candidate.id)
                        } label: {
                            HStack(spacing: 4) {
                                if isChosen { Image(systemName: "checkmark").accessibilityHidden(true) }
                                Text(verbatim: candidate.isSelf ? ActionStrings.unsureYou : candidate.name)
                            }
                            .frame(minHeight: 18)
                        }
                        .buttonStyle(LintelSecondaryButtonStyle())
                        .accessibilityAddTraits(isChosen ? .isSelected : [])
                    }
                    Button(action: handlers.dismiss) {
                        Text(verbatim: ActionStrings.unsureNotTask).frame(minHeight: 18)
                    }
                    .buttonStyle(LintelSecondaryButtonStyle())
                }
                .padding(.top, 4)
                if presentation.context.needsOwnerAnswer {
                    ActionWarning(ActionStrings.unsureNeedWho).padding(.top, 2)
                }
            }
        }
    }
}

/// The two people who carry the name, as two buttons with their addresses.
private struct ActionRecipientButtons: View {
    let choice: ActionRecipientChoice
    var handlers: ActionCardHandlers
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        WrappingRow(spacing: 8, lineSpacing: 8) {
            ForEach(choice.candidates, id: \.self) { person in
                Button {
                    handlers.chooseRecipient(person)
                } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: person.name)
                        Text(verbatim: person.address ?? "")
                            .font(textSize.lintelFont(.supporting))
                            .fontWeight(.regular)
                            .foregroundStyle(LintelBrand.secondaryText)
                    }
                }
                .buttonStyle(LintelSecondaryButtonStyle())
            }
        }
        .padding(.top, 4)
    }
}

/// Lintel assumed who promised it; the user confirms that, or changes the assignee below.
private struct ActionSpeakerReviewBox: View {
    let review: ActionSpeakerReview
    var handlers: ActionCardHandlers

    var body: some View {
        switch review {
        case .assumed(let assignee):
            ActionNoticeBox(
                notice: ActionNotice(
                    id: "assumed", symbol: "questionmark.circle", title: ActionStrings.ownerAssumedTitle,
                    text: ActionStrings.ownerAssumedText, tone: .attention)
            ) {
                ActionFootnote(symbol: "person", text: ActionStrings.ownerUsed(assignee))
                ActionFootnote(symbol: "info.circle", text: ActionStrings.ownerConfirm)
                Button(action: handlers.confirmSpeaker) {
                    Text(verbatim: ActionStrings.ownerAllRight).frame(minHeight: 18)
                }
                .buttonStyle(LintelSecondaryButtonStyle())
                .padding(.top, 2)
            }
        case .confirmed:
            ActionFootnote(symbol: "checkmark", text: ActionStrings.ownerConfirmed)
        }
    }
}

/// The primary button and the others at the left, "Dismiss" at the right end, away from the one that sends, and the
/// keys under them. Where they do not fit in one row, "Dismiss" goes under a line, on the right (LIN-144).
struct ActionButtonsRow: View {
    /// The least room between "Dismiss" and the buttons at the left, beside them or under them.
    static let dismissGap: CGFloat = 24

    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            buttonsAndDismiss
                // Approve may be off for a moment while a change is saved: it has to stay readable.
                .lintelReadableDisabledButtons()
            if let keys = presentation.keysLine {
                Text(verbatim: keys)
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
            }
        }
    }

    @ViewBuilder private var buttonsAndDismiss: some View {
        let buttons = presentation.buttons
        let others = buttons.filter { $0.id != .dismiss }
        if let dismiss = buttons.first(where: { $0.id == .dismiss }) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    HStack(spacing: 8) {
                        ForEach(others) { button($0) }
                        webhooks
                    }
                    Spacer(minLength: Self.dismissGap)
                    button(dismiss)
                }
                VStack(alignment: .leading, spacing: 0) {
                    WrappingRow(spacing: 8, lineSpacing: 8) {
                        ForEach(others) { button($0) }
                        webhooks
                    }
                    LintelDivider()
                        .padding(.vertical, Self.dismissGap / 2)
                    button(dismiss)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        } else {
            WrappingRow(spacing: 8, lineSpacing: 8) {
                ForEach(others) { button($0) }
                webhooks
            }
        }
    }

    @ViewBuilder private func button(_ button: ActionButton) -> some View {
        let label = Button(action: action(button)) {
            HStack(spacing: 5) {
                if let symbol = button.symbol {
                    Image(systemName: symbol).accessibilityHidden(true)
                }
                Text(verbatim: button.title)
            }
            .frame(minHeight: 18 * textSize.scale)
        }
        if button.isPrimary {
            let isTinted = presentation.isTinted(button)
            label.buttonStyle(LintelPrimaryButtonStyle(isTinted: isTinted)).disabled(!button.isEnabled)
                .accessibilityHint(Text(verbatim: isTinted ? presentation.waitsFor ?? "" : ""))
        } else if button.id == .dismiss {
            label.buttonStyle(LintelPlainButtonStyle()).disabled(!button.isEnabled)
        } else {
            label.buttonStyle(LintelSecondaryButtonStyle()).disabled(!button.isEnabled)
        }
    }

    @ViewBuilder private var webhooks: some View {
        let automations = presentation.webhooks
        if automations.count == 1, let only = automations.first {
            Button {
                handlers.sendToAutomation(only.id)
            } label: {
                webhookLabel(ActionStrings.buttonSendTo(only.name))
            }
            .buttonStyle(LintelSecondaryButtonStyle())
            .help(ActionStrings.webhookNote)
            .disabled(presentation.blocksSending)
        } else if automations.count > 1 {
            Menu {
                Section(ActionStrings.webhookNote) {
                    ForEach(automations) { automation in
                        Button(ActionStrings.buttonSendTo(automation.name)) {
                            handlers.sendToAutomation(automation.id)
                        }
                    }
                }
            } label: {
                webhookLabel(ActionStrings.buttonSendToMenu, isMenu: true)
                    .modifier(ActionSecondaryLook())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(presentation.blocksSending)
        }
    }

    private func webhookLabel(_ title: String, isMenu: Bool = false) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "paperplane").accessibilityHidden(true)
            Text(verbatim: title)
            if isMenu {
                Image(systemName: "chevron.down").font(textSize.font(.caption2)).accessibilityHidden(true)
            }
        }
        .frame(minHeight: 18 * textSize.scale)
    }

    private func action(_ button: ActionButton) -> () -> Void {
        if let field = button.confirms {
            return { handlers.confirmAndRun(field, button.id == .openAsDraft) }
        }
        return switch button.id {
        case .approve: handlers.approve
        case .openAsDraft: handlers.openAsDraft
        case .dismiss: handlers.dismiss
        case .tryAgain: handlers.tryAgain
        case .openApp: handlers.openApp
        case .copyText: handlers.copyText
        case .connect: handlers.connect
        case .signIn: handlers.signIn
        case .openSystemSettings: handlers.openSystemSettings
        case .confirmNotSent: handlers.confirmNotSent
        }
    }
}

/// The secondary button's look for a menu, which a button style does not reach.
private struct ActionSecondaryLook: ViewModifier {
    @Environment(\.lintelTextSize) private var textSize

    func body(content: Content) -> some View {
        content
            .font(textSize.lintelFont(.bodyStrong))
            .foregroundStyle(LintelBrand.ink)
            .padding(.horizontal, LintelButtonMetrics.horizontalPadding(textSize))
            .frame(minHeight: LintelButtonMetrics.height(textSize))
            .background(LintelBrand.card, in: LintelButtonMetrics.capsule)
            .overlay(
                LintelButtonMetrics.capsule
                    .strokeBorder(LintelBrand.hairline, lineWidth: 1))
    }
}

/// "Sending in 7 s · Undo". VoiceOver hears the countdown once, not every second.
struct ActionHoldLine: View {
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(spacing: 10) {
            LintelRing(.processing(progress: nil), mark: .meeting, baseSize: 16 * textSize.scale)
                .accessibilityHidden(true)
            Text(verbatim: presentation.holdText)
                .font(textSize.font(.callout))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: handlers.undo) {
                Text(verbatim: ActionStrings.buttonUndo).fixedSize().frame(minHeight: 18 * textSize.scale)
            }
            .buttonStyle(LintelSecondaryButtonStyle())
        }
        .onAppear {
            AccessibilityNotification.Announcement(ActionStrings.holdAnnounce(presentation.holdText)).post()
        }
    }
}

/// "Created SALES-142 · Open in Jira".
struct ActionResultLine: View {
    let receipt: ActionReceiptSummary
    let format: ActionFormatting
    var handlers: ActionCardHandlers
    /// `ActionCardPresentation.doneGuests`: with it the link stands last, under what is said of the guests.
    var guests: (names: String, invitation: String?)?
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        if let guests {
            VStack(alignment: .leading, spacing: 4 * textSize.scale) {
                result
                Text(verbatim: guests.names)
                    .font(textSize.font(.callout))
                    .fixedSize(horizontal: false, vertical: true)
                if let invitation = guests.invitation {
                    Text(verbatim: invitation)
                        .font(textSize.lintelFont(.supporting))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                link
            }
        } else {
            WrappingRow(spacing: 8, lineSpacing: 0) {
                result
                link
            }
        }
    }

    private var result: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "checkmark").foregroundStyle(LintelBrand.statusOk).accessibilityHidden(true)
            Text(receipt.line).fixedSize(horizontal: false, vertical: true)
        }
        .font(textSize.font(.callout))
        .frame(minHeight: 24)
    }

    @ViewBuilder private var link: some View {
        if let link = receipt.link {
            Button {
                handlers.openLink(link.url)
            } label: {
                Label {
                    Text(link.title)
                } icon: {
                    Image(systemName: "arrow.up.right.square")
                }
                .labelStyle(TrailingIconLabelStyle())
            }
            .buttonStyle(ActionLinkStyle())
        }
    }
}
