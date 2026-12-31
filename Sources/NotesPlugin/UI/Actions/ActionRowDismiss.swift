import LintelKit
import LintelUI
import SwiftUI

/// A closed row that waits for the user: the header opens it, and behind a line "Dismiss" takes the card away without
/// opening it (LIN-144). Where the two do not fit side by side, "Dismiss" goes on a line of its own, to the right.
struct ActionClosedRow: View {
    let presentation: ActionCardPresentation
    var dismiss: () -> Void = {}
    var open: () -> Void = {}
    @Environment(\.lintelTextSize) private var textSize

    private var padding: CGFloat { LintelSpacing.l * textSize.scale }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                openButton.frame(maxHeight: .infinity)
                LintelDivider(axis: .vertical)
                    .padding(.vertical, LintelSpacing.s * textSize.scale)
                    .allowsHitTesting(false)
                dismissButton(isBeside: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .trailing, spacing: 0) {
                openButton
                LintelDivider()
                    .padding(.horizontal, padding)
                    .allowsHitTesting(false)
                dismissButton(isBeside: false)
            }
        }
        // What neither button covers opens the card, as the rest of it does.
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: open)
                .accessibilityHidden(true)
        }
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: LintelRadius.card).strokeBorder(LintelBrand.hairline, lineWidth: 1))
    }

    private var openButton: some View {
        Button(action: open) {
            ActionCardHeader(presentation: presentation)
                .padding(padding)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityRow))
    }

    private func dismissButton(isBeside: Bool) -> some View {
        Button(ActionStrings.buttonDismiss, action: dismiss)
            .buttonStyle(ActionRowDismissStyle(isBeside: isBeside))
            .accessibilityLabel(Text(verbatim: "\(ActionStrings.buttonDismiss), \(presentation.title)"))
    }
}

/// The words of a plain button in a click target that leaves no dead room around them: beside the header it is as
/// high as the row, on its own line as high as that line.
private struct ActionRowDismissStyle: ButtonStyle {
    let isBeside: Bool

    func makeBody(configuration: Configuration) -> some View {
        ActionRowDismissLabel(configuration: configuration, isBeside: isBeside)
    }
}

private struct ActionRowDismissLabel: View {
    let configuration: ButtonStyleConfiguration
    let isBeside: Bool
    @Environment(\.lintelTextSize) private var textSize
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(textSize.lintelFont(.bodyStrong))
            .foregroundStyle(isHovered ? LintelBrand.ink : LintelBrand.secondaryText)
            .fixedSize()
            .padding(.horizontal, LintelButtonMetrics.horizontalPadding(textSize))
            .frame(minHeight: LintelButtonMetrics.height(textSize))
            .background(isHovered ? LintelBrand.fill : .clear, in: LintelButtonMetrics.capsule)
            .padding(.horizontal, LintelSpacing.xs * textSize.scale)
            .padding(.vertical, isBeside ? 0 : LintelSpacing.s * textSize.scale)
            .frame(maxHeight: isBeside ? .infinity : nil)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.8 : 1)
            .onHover { isHovered = $0 }
    }
}

/// What a row dismissed from its closed shape leaves: one line, as high as the row was, so no other row moves. "Undo"
/// stands at the left, away from where "Dismiss" was, so a second click there does nothing.
struct ActionDismissedRow<Row: View>: View {
    /// The card's title, for VoiceOver.
    let title: String
    var restore: () -> Void
    /// The row as it was: it is not shown and takes nothing, it only gives the line its size.
    @ViewBuilder var row: Row
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        row
            .hidden()
            .disabled(true)
            .accessibilityHidden(true)
            .overlay(alignment: .leading) {
                WrappingRow(spacing: LintelSpacing.m * textSize.scale, lineSpacing: 0) {
                    Text(verbatim: ActionStrings.toastDismissed)
                        .font(textSize.font(.callout))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 24)
                    Button(ActionStrings.buttonUndo, action: restore)
                        .buttonStyle(ActionLinkStyle())
                        .accessibilityLabel(Text(verbatim: "\(ActionStrings.buttonUndo), \(title)"))
                }
                .padding(.horizontal, LintelSpacing.l * textSize.scale)
            }
            .overlay(
                RoundedRectangle(cornerRadius: LintelRadius.card)
                    .strokeBorder(LintelBrand.hairline, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .allowsHitTesting(false))
    }
}
