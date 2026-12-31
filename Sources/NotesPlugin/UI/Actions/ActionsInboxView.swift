import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// What the inbox draws: the actions of every meeting, grouped, and the one picked on the right.
struct ActionsInboxContent: Sendable, Equatable {
    struct Group: Sendable, Equatable, Identifiable {
        var id: NoteKey
        /// The meeting and when it was.
        var title: String
        var items: [ActionItem]
    }

    var groups: [Group] = []
    var contexts: [ActionKey: ActionCardContext] = [:]
    var selected: ActionKey?
    /// Days done and dismissed actions stay listed; `nil` keeps them.
    var keptDays: Int?
    /// How the read of the sources stands: only a finished one may say that there is nothing to review.
    var read: Read = .done

    enum Read: Sendable, Equatable {
        case reading, done, failed
    }

    func presentation(of item: ActionItem) -> ActionCardPresentation {
        ActionCardPresentation(item, contexts[item.key] ?? ActionCardContext(appName: ""))
    }

    var picked: (item: ActionItem, group: Group)? {
        for group in groups {
            if let item = group.items.first(where: { $0.key == selected }) { return (item, group) }
        }
        return nil
    }

    var footer: String {
        switch keptDays {
        case nil: ActionStrings.inboxKeptForever
        case 1: ActionStrings.inboxKeptOneDay
        case let days?: ActionStrings.inboxKeptDays(days)
        }
    }
}

/// Everything Lintel prepared after the meetings, in one place.
struct ActionsInboxView: View {
    let content: ActionsInboxContent
    var select: @MainActor (ActionKey) -> Void = { _ in }
    var handlers: (ActionKey) -> ActionCardHandlers = { _ in ActionCardHandlers() }
    /// A click on the meeting over the picked card.
    var showMeeting: @MainActor (NoteKey) -> Void = { _ in }
    var retry: @MainActor () -> Void = {}
    /// The window scrolls the list and the card; `false` draws both at their own height, for the gallery.
    var scrolls = false
    @Environment(\.lintelTextSize) private var textSize
    /// The width as laid out (unmeasured: wide).
    @State private var width = CGFloat.infinity
    @State private var isOverMeeting = false

    /// The narrowest card beside the list, times the text scale; a narrower view puts the card under the list.
    private static let cardMinimumWidth: CGFloat = 300

    private var listWidth: CGFloat { 300 * min(textSize.scale, 1.15) }

    private var isStacked: Bool { width < listWidth + Self.cardMinimumWidth * textSize.scale }

    var body: some View {
        Group {
            if isStacked {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
                            listHeading
                            groups
                            footer
                        }
                        .padding(LintelSpacing.l * textSize.scale)
                        LintelDivider()
                        detail
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    list.frame(width: listWidth)
                    LintelBrand.hairline.frame(width: 1)
                    if scrolls {
                        ScrollView { detail.frame(maxWidth: .infinity, alignment: .topLeading) }
                            .scrollBounceBehavior(.basedOnSize)
                            // Another card is read from its top.
                            .id(content.selected)
                    } else {
                        detail.frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .background(LintelBrand.windowBackground)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
            if scrolls {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10 * textSize.scale) {
                        listHeading
                        groups
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                listHeading
                groups
            }
            Spacer(minLength: 0)
            footer
        }
        .padding(LintelSpacing.l * textSize.scale)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var listHeading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: ActionStrings.tabTitle)
                .font(textSize.lintelFont(.columnTitle))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: ActionStrings.inboxSub)
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var groups: some View {
        ForEach(content.groups) { group in
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: group.title)
                    .font(textSize.lintelFont(.caption))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                ForEach(group.items) { item in
                    row(content.presentation(of: item))
                }
            }
        }
    }

    private var footer: some View {
        Text(verbatim: content.footer)
            .font(textSize.lintelFont(.supporting))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ presentation: ActionCardPresentation) -> some View {
        let isSelected = content.selected == presentation.item.key
        let showsStatus =
            switch presentation.item.state {
            case .done, .dismissed: true
            default: [.attention, .error].contains(presentation.status.tone)
            }
        return Button {
            select(presentation.item.key)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                ActionIcon(symbol: presentation.symbol, size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: presentation.title)
                        .font(textSize.lintelFont(.bodyMedium))
                        .fixedSize(horizontal: false, vertical: true)
                    if showsStatus {
                        ActionStatusBadge(status: presentation.status)
                    } else {
                        // Grey is under 4.5:1 on the selected row's tint.
                        Text(verbatim: presentation.subline)
                            .font(textSize.lintelFont(.supporting))
                            .foregroundStyle(isSelected ? LintelBrand.ink : LintelBrand.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(
                isSelected ? LintelBrand.windowSelectionTint : Color.clear,
                in: RoundedRectangle(cornerRadius: LintelRadius.row)
            )
            .environment(\.actionRowIsSelected, isSelected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityRow))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var detail: some View {
        if let picked = content.picked {
            let presentation = content.presentation(of: picked.item)
            VStack(alignment: .leading, spacing: 10 * textSize.scale) {
                VStack(alignment: .leading, spacing: 10 * textSize.scale) {
                    ActionCardHeader(presentation: presentation, isOpen: true)
                    Button {
                        showMeeting(picked.group.id)
                    } label: {
                        Text(verbatim: picked.group.title)
                            .font(textSize.lintelFont(.supporting))
                            .underline(isOverMeeting)
                            .foregroundStyle(LintelBrand.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .onHover { isOverMeeting = $0 }
                    // What is typed in one card's fields never shows up in the next one picked.
                    ActionCardBody(presentation: presentation, handlers: handlers(picked.item.key))
                        .id(picked.item.key)
                        .modifier(ActionCardIndent(item: picked.item))
                }
                .padding(LintelSpacing.l * textSize.scale)
                .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.card))
                .overlay(
                    RoundedRectangle(cornerRadius: LintelRadius.card)
                        .strokeBorder(LintelBrand.hairline, lineWidth: 1))
                if ActionTrustLine.applies(to: content.groups.flatMap(\.items)) { ActionTrustLine() }
            }
            .padding(LintelSpacing.l * textSize.scale)
        } else if content.read == .done {
            ActionsMessage(ring: .idle, title: ActionStrings.inboxEmpty, text: nil) {}
                .padding(.top, 40)
        } else if content.read == .failed {
            StartFailedBlock(
                message: Text("Couldn’t read your actions.", comment: "Start: the actions did not answer"),
                retry: retry
            )
            .padding(LintelSpacing.l * textSize.scale)
        }
    }
}
