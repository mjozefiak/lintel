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
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            list.frame(width: 300 * min(textSize.scale, 1.15))
            LintelBrand.hairline.frame(width: 1)
            detail.frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(LintelBrand.windowBackground)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10 * textSize.scale) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: ActionStrings.tabTitle)
                    .font(textSize.font(.title2, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: ActionStrings.inboxSub)
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(content.groups) { group in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: group.title)
                        .font(textSize.font(.footnote, weight: .semibold))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(group.items) { item in
                        row(content.presentation(of: item))
                    }
                }
            }
            Spacer(minLength: 0)
            Text(verbatim: content.footer)
                .font(textSize.font(.footnote))
                .foregroundStyle(LintelBrand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14 * textSize.scale)
        .frame(maxHeight: .infinity, alignment: .top)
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
                    Text(verbatim: presentation.item.title)
                        .font(textSize.font(.callout, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if showsStatus {
                        ActionStatusBadge(status: presentation.status)
                    } else {
                        Text(verbatim: presentation.subline)
                            .font(textSize.font(.footnote))
                            .foregroundStyle(LintelBrand.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(
                isSelected ? LintelBrand.windowSelectionTint : Color.clear, in: RoundedRectangle(cornerRadius: 8)
            )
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
                    ActionCardHeader(presentation: presentation)
                    Text(verbatim: picked.group.title)
                        .font(textSize.font(.footnote))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    // What is typed in one card's fields never shows up in the next one picked.
                    ActionCardBody(presentation: presentation, handlers: handlers(picked.item.key))
                        .id(picked.item.key)
                }
                .padding(14 * textSize.scale)
                .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(LintelBrand.hairline, lineWidth: 1))
                ActionTrustLine()
            }
            .padding(14 * textSize.scale)
        } else {
            ActionsMessage(ring: .idle, title: ActionStrings.inboxEmpty, text: nil) {}
                .padding(.top, 40)
        }
    }
}
