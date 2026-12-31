import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// The action Lintel prepared for a task, shown when the pointer or the keyboard focus is on the task.
struct TaskActionPopover: View {
    let presentation: ActionCardPresentation
    var showInActions: @MainActor () -> Void = {}
    @Environment(\.lintelTextSize) private var textSize

    static let width: CGFloat = 340

    private var note: (symbol: String, text: String)? {
        let speaker = presentation.item.speaker
        if presentation.item.state == .needsYou, speaker?.role == .other, presentation.item.kind == .mail {
            return ("shield", ActionStrings.guardTitle(speaker?.name ?? ""))
        }
        if speaker?.awaitsChoice == true {
            return ("questionmark.circle", ActionStrings.unsureTitle)
        }
        return nil
    }

    var body: some View {
        let key = presentation.keyLines
        VStack(alignment: .leading, spacing: 8 * textSize.scale) {
            HStack(alignment: .top, spacing: 8) {
                ActionIcon(symbol: presentation.symbol, size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: presentation.title)
                        .font(textSize.font(.callout, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: presentation.typeName)
                        .font(textSize.lintelFont(.supporting))
                        .foregroundStyle(LintelBrand.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ActionStatusBadge(status: presentation.status)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(key.lines, id: \.label) { line in
                    Text(
                        "\(Text(verbatim: line.label).foregroundStyle(LintelBrand.secondaryText))  \(Text(verbatim: line.value))"
                    )
                    .font(textSize.font(.callout))
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let preview = key.preview {
                    Text(verbatim: preview)
                        .font(textSize.font(.callout))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .lineLimit(2)
                }
            }
            if let note {
                ActionFootnote(symbol: note.symbol, text: note.text, tone: .attention)
            }
            Button(action: showInActions) {
                HStack(spacing: 4) {
                    Text(verbatim: ActionStrings.buttonShowInActions)
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }
                .frame(minHeight: 18 * textSize.scale)
            }
            .buttonStyle(LintelSecondaryButtonStyle())
        }
        .padding(LintelSpacing.l * textSize.scale)
        .frame(width: Self.width * min(textSize.scale, 1.15), alignment: .leading)
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: LintelRadius.card).strokeBorder(LintelBrand.hairline, lineWidth: 1))
    }
}
