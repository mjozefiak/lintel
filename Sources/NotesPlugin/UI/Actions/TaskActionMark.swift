import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// The mark after a task that has an action: the kind, a check once it is done, amber while it waits for the user.
/// The symbol changes with the state, so the colour never says it alone.
struct TaskActionMark: View {
    let presentation: ActionCardPresentation
    var open: @MainActor () -> Void = {}
    @Environment(\.lintelTextSize) private var textSize

    private var needsYou: Bool { [.attention, .error].contains(presentation.status.tone) }

    private var symbol: String {
        if case .done = presentation.item.state { return "checkmark" }
        return needsYou ? "exclamationmark.circle.fill" : presentation.symbol
    }

    var body: some View {
        Button(action: open) {
            Image(systemName: symbol)
                .font(textSize.font(.footnote, weight: .semibold))
                .foregroundStyle(needsYou ? LintelBrand.statusAttention : LintelBrand.ink)
                .frame(width: 24 * textSize.scale, height: 24 * textSize.scale)
                .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            Text(
                verbatim: ActionStrings.markLabel(
                    title: presentation.item.title, status: presentation.status.text)))
    }
}
