import LintelKit
import LintelUI
import SwiftUI

/// "Waiting for you" (mockup `.ac`): the waiting actions, one card each, with the full card's own icon, line and words
/// of a state. A card and its "Review…" open that action. The one button that hands something over is "Open as Draft"
/// on a mail that `StartActions.opensDraft` names; nothing here approves or changes an action. Titles and the lines
/// under them are drawn through `shown`, so Hide content masks them on screen and for VoiceOver; the sentence about
/// an address is not there at all then (`StartModel.addressNote`).
struct StartActionsView: View {
    let block: StartModel.Block<StartActions.Waiting?>
    let items: [ActionItem]
    /// The meeting the column is filtered to, as it is named on the line of the day.
    let filtered: StartDayItem?
    /// A narrow window: "Review…" stands under the words, so they keep the width.
    let isNarrow: Bool
    let presentation: (ActionItem) -> ActionCardPresentation
    let shown: (String) -> String
    let way: (ActionItem) -> StartActions.Way
    /// Who of a mail's "To" has no address, as `StartModel.addressNote` says it.
    let addressNote: (ActionItem) -> String?
    let open: (ActionItem) -> Void
    let openDraft: (ActionItem) -> Void
    let showAll: () -> Void
    /// Opens the list of all actions; `nil` where the column lists all of them or there is no such list.
    let openInbox: (() -> Void)?
    let retry: () -> Void

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.bottom, LintelSpacing.s * textSize.scale)
            if case .loading = block {
                skeleton
            } else {
                VStack(alignment: .leading, spacing: LintelSpacing.s * textSize.scale) {
                    ForEach(items) { card($0) }
                    if items.isEmpty, !block.isFailed {
                        Text("Nothing waits here.", comment: "Start: no action waits in this column")
                            .font(textSize.lintelFont(.supporting))
                            .foregroundStyle(LintelBrand.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if block.isFailed {
                        StartFailedBlock(
                            message: Text(
                                "Couldn’t read your actions.", comment: "Start: the actions did not answer"),
                            retry: retry)
                    }
                }
            }
        }
    }

    @ViewBuilder private var header: some View {
        if let openInbox {
            // Under the heading where the two do not fit side by side, so no word of either is broken.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: LintelSpacing.s) {
                    heading
                    Spacer(minLength: 0)
                    inboxButton(openInbox)
                }
                VStack(alignment: .leading, spacing: LintelSpacing.xs * textSize.scale) {
                    heading
                    inboxButton(openInbox)
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: LintelSpacing.s) {
                heading
                Spacer(minLength: 0)
                if filtered != nil {
                    Button(action: showAll) {
                        Text("Show all", comment: "Start: shows every waiting action again, not one meeting’s")
                    }
                    .buttonStyle(ActionLinkStyle())
                    .fixedSize()
                }
            }
        }
    }

    private var heading: some View {
        Group {
            if let item = filtered {
                Text(
                    "From the meeting: \(shown(item.title))", comment: "Start: heading over the actions of one meeting")
            } else {
                Text("Waiting for you", comment: "Start: heading over the actions that wait")
            }
        }
        .font(textSize.lintelFont(.sectionTitle))
        .foregroundStyle(LintelBrand.ink)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
    }

    /// The words of the filter's button, which stands in the same place; VoiceOver hears which of the two it is.
    private func inboxButton(_ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            Text("Show all", comment: "Start: shows every waiting action again, not one meeting’s")
        }
        .buttonStyle(ActionLinkStyle())
        .fixedSize()
        .accessibilityLabel(Text("Show all actions", comment: "Start: what VoiceOver calls the way to every action"))
        // Voice Control also answers to the words on the button.
        .accessibilityInputLabels([
            Text("Show all", comment: "Start: shows every waiting action again, not one meeting’s"),
            Text("Show all actions", comment: "Start: what VoiceOver calls the way to every action"),
        ])
    }

    private func card(_ item: ActionItem) -> some View {
        let card = presentation(item)
        let title = shown(card.title)
        let line = card.subline.isEmpty ? nil : shown(card.subline)
        let spoken = line.map { _ in shown(card.spokenSubline) }
        // "Ready" says nothing the card does not: a state is written when something is in the way.
        let state = card.status.tone == .neutral ? nil : card.status
        let way = self.way(item)
        let failure = way == .draftFailed ? ActionStrings.draftFailed : nil
        let note = addressNote(item)
        let shape = RoundedRectangle(cornerRadius: LintelRadius.card)
        // In a narrow window the icon, the words and "Review…" stand one under another: a state is not wrapped, so
        // beside the icon it would push the card out of the window.
        let gap = LintelSpacing.m * textSize.scale
        let edge = isNarrow ? LintelSpacing.m : LintelSpacing.l
        let row =
            isNarrow
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: LintelSpacing.s * textSize.scale))
            : AnyLayout(HStackLayout(spacing: gap))
        let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : row
        return layout {
            Button {
                open(item)
            } label: {
                row {
                    ActionIcon(symbol: card.symbol)
                    VStack(alignment: .leading, spacing: LintelSpacing.xxs) {
                        Text(verbatim: title)
                            .font(textSize.lintelFont(.bodyMedium))
                            .foregroundStyle(LintelBrand.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if let line {
                            Text(verbatim: line)
                                .font(textSize.lintelFont(.supporting))
                                .foregroundStyle(LintelBrand.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let note { ActionFootnote(symbol: "info.circle", text: note) }
                        if let state { ActionStatusBadge(status: state) }
                        if let failure {
                            Text(verbatim: failure)
                                .font(textSize.lintelFont(.supporting))
                                .foregroundStyle(LintelBrand.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, gap)
                .padding(.leading, edge)
                .padding(.trailing, isNarrow || way == .opened ? edge : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text(
                    verbatim: [card.typeName, title, spoken, note, state?.text, failure].compactMap { $0 }
                        .joined(separator: ", ")))
            Group {
                switch way {
                case .review, .draftFailed: reviewButton(item)
                case .draft(let isEnabled):
                    draftButton(item, title: title, note: note).disabled(!isEnabled)
                case .opened: EmptyView()
                }
            }
            .padding(isNarrow ? .leading : .trailing, way == .opened ? 0 : edge)
            .padding(.bottom, isNarrow && way != .opened ? gap : 0)
        }
        .background(LintelBrand.card, in: shape)
        .overlay { shape.strokeBorder(LintelBrand.hairline, lineWidth: 1) }
    }

    private func reviewButton(_ item: ActionItem) -> some View {
        Button {
            open(item)
        } label: {
            Text("Review…", comment: "Start: opens a waiting action so it can be checked")
        }
        .buttonStyle(LintelSecondaryButtonStyle())
        .fixedSize()
        // The same press as the card's, which names the action; VoiceOver hears it once.
        .accessibilityHidden(true)
    }

    /// Its own element for VoiceOver: it does another thing than the card, and says of which mail, and who the draft
    /// will be without.
    private func draftButton(_ item: ActionItem, title: String, note: String?) -> some View {
        Button {
            openDraft(item)
        } label: {
            Text(verbatim: ActionStrings.buttonOpenAsDraft)
        }
        .buttonStyle(LintelSecondaryButtonStyle())
        .fixedSize()
        .accessibilityLabel(
            Text(
                verbatim: [ActionStrings.buttonOpenAsDraft, title, note].compactMap { $0 }
                    .joined(separator: ", "))
        )
        // Voice Control also answers to the words on the button.
        .accessibilityInputLabels([Text(verbatim: ActionStrings.buttonOpenAsDraft)])
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 0) {
            NoteSkeletonBar(width: 0.6)
            NoteSkeletonBar(width: 0.35)
        }
        .accessibilityElement(children: .ignore)  // static: nothing to press
        .accessibilityLabel(Text("Loading actions", comment: "Start: what VoiceOver says while actions are read"))
    }
}
