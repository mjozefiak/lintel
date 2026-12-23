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
            if showsHeader { ActionCardHeader(presentation: presentation) }
            ActionCardBody(presentation: presentation, handlers: handlers)
                .id(item.key)
        }
        .padding(showsBox ? 14 * textSize.scale : 0)
        .background(showsBox ? LintelBrand.card : .clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            if showsBox {
                RoundedRectangle(cornerRadius: 12).strokeBorder(LintelBrand.hairline, lineWidth: 1)
            }
        }
    }
}

/// The type's symbol in a round well.
struct ActionIcon: View {
    let symbol: String
    var size: CGFloat = 28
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
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: status.symbol)
                .foregroundStyle(Self.color(status.tone))
                .accessibilityHidden(true)
            Text(verbatim: status.text)
                .foregroundStyle(status.tone == .neutral ? LintelBrand.secondaryText : LintelBrand.ink)
        }
        .font(textSize.font(.callout, weight: .medium))
        .fixedSize()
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

struct ActionCardHeader: View {
    let presentation: ActionCardPresentation
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ActionIcon(symbol: presentation.symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: presentation.item.title)
                    .font(textSize.font(.headline))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: presentation.subline)
                        .font(textSize.font(.callout))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if presentation.item.isEdited { ActionEditedTag() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ActionStatusBadge(status: presentation.status)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What is under the header: the whole form while the card waits, one line once it left the user's hands.
struct ActionCardBody: View {
    private let given: ActionCardPresentation
    var handlers: ActionCardHandlers
    /// What the form holds and cannot read: it lives as long as the fields that show it.
    @State private var unreadable: Set<ActionFieldID> = []
    @Environment(\.lintelTextSize) private var textSize

    init(presentation: ActionCardPresentation, handlers: ActionCardHandlers) {
        self.given = presentation
        self.handlers = handlers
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
            ActionResultLine(receipt: receipt, format: context.format, handlers: handlers)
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
            ActionFieldsForm(presentation: presentation, handlers: handlers) { field, isUnreadable in
                if isUnreadable { unreadable.insert(field) } else { unreadable.remove(field) }
            }
            via
            ActionButtonsRow(presentation: presentation, handlers: handlers)
        }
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
                .fixedSize()
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if case .zapierSuggestion = item.layout {
                    ActionFootnote(symbol: "bolt", text: ActionStrings.zapierHead)
                        .padding(.bottom, 4)
                }
                ActionFootnote(symbol: "arrow.turn.down.right", text: presentation.viaText)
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
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "\(Text(verbatim: label).fontWeight(.semibold)) \(Text(verbatim: ActionStrings.evidenceQuote(quote.text)))"
                )
                .font(textSize.font(.callout))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                if quote.startMs != nil {
                    Button(ActionStrings.evidenceShowInTranscript, action: handlers.showInTranscript)
                        .buttonStyle(ActionLinkStyle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
                LintelBrand.hairline.frame(width: 2)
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
                Text(verbatim: notice.title)
                    .font(textSize.font(.callout, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let text = notice.text {
                    Text(verbatim: text)
                        .font(textSize.font(.callout))
                        .fixedSize(horizontal: false, vertical: true)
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
                            .font(textSize.font(.caption1))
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

/// The primary button, the others and the keys, on as many lines as they need.
struct ActionButtonsRow: View {
    let presentation: ActionCardPresentation
    var handlers: ActionCardHandlers
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WrappingRow(spacing: 8, lineSpacing: 8) {
                let buttons = presentation.buttons
                ForEach(buttons.filter { $0.id != .dismiss }) { button($0) }
                webhooks
                ForEach(buttons.filter { $0.id == .dismiss }) { button($0) }
            }
            if presentation.buttons.contains(where: { $0.id == .approve }) {
                Text(
                    verbatim:
                        "⌘↩ \(ActionStrings.keysApprove) · ⌘⌫ \(ActionStrings.keysDismiss)"
                )
                .font(textSize.font(.caption1))
                .foregroundStyle(LintelBrand.secondaryText)
            }
        }
    }

    @ViewBuilder private func button(_ button: ActionButton) -> some View {
        let label = Button(action: action(button.id)) {
            HStack(spacing: 5) {
                if let symbol = button.symbol {
                    Image(systemName: symbol).accessibilityHidden(true)
                }
                Text(verbatim: button.title)
            }
            .frame(minHeight: 18 * textSize.scale)
        }
        if button.isPrimary {
            label.buttonStyle(LintelPrimaryButtonStyle()).disabled(!button.isEnabled)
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

    private func action(_ id: ActionButton.ID) -> () -> Void {
        switch id {
        case .approve: handlers.approve
        case .openAsDraft: handlers.openAsDraft
        case .dismiss: handlers.dismiss
        case .tryAgain: handlers.tryAgain
        case .openApp: handlers.openApp
        case .copyText: handlers.copyText
        case .connect: handlers.connect
        case .signIn: handlers.signIn
        case .openSystemSettings: handlers.openSystemSettings
        }
    }
}

/// The secondary button's look for a menu, which a button style does not reach.
private struct ActionSecondaryLook: ViewModifier {
    @Environment(\.lintelTextSize) private var textSize

    func body(content: Content) -> some View {
        content
            .font(textSize.font(.body, weight: .semibold))
            .foregroundStyle(LintelBrand.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(
                LintelBrand.card,
                in: RoundedRectangle(cornerRadius: LintelPrimaryButtonStyle.cornerRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: LintelPrimaryButtonStyle.cornerRadius)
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
                Text(verbatim: ActionStrings.buttonUndo).frame(minHeight: 18 * textSize.scale)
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
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        WrappingRow(spacing: 8, lineSpacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "checkmark").foregroundStyle(LintelBrand.statusOk).accessibilityHidden(true)
                Text(receipt.line).fixedSize(horizontal: false, vertical: true)
            }
            .font(textSize.font(.callout))
            .frame(minHeight: 24)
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
}
