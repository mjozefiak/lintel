import SwiftUI

/// The measures every Lintel button shares (LIN-144): the least height and the horizontal padding, both growing with
/// the text size.
public nonisolated enum LintelButtonMetrics {
    /// The least height of a button, and the diameter of a round one, at Medium.
    public static let height: CGFloat = 28

    /// The one capsule, with circular ends (the design's `999px` radius). The default, continuous capsule leaves stray
    /// vertical lines beside a hairline border when a view is drawn off screen (snapshots, golden images).
    public static let capsule = Capsule(style: .circular)

    public static func height(_ textSize: TextSize) -> CGFloat { (height * textSize.scale).rounded() }

    public static func horizontalPadding(_ textSize: TextSize) -> CGFloat {
        (LintelSpacing.l * textSize.scale).rounded()
    }

    /// The side padding of a label that would otherwise break: a narrow column keeps its word on one line.
    static let squeezedPadding = LintelSpacing.s

    /// One dimming rule for every button: 0.45 disabled, 0.8 pressed, `hovered` under the pointer (0.9 for a
    /// filled button, 1 for one that shows the pointer with `LintelBrand.fill` instead).
    static func opacity(isEnabled: Bool, isPressed: Bool, isHovered: Bool, hovered: Double = 1) -> Double {
        if !isEnabled { return 0.45 }
        if isPressed { return 0.8 }
        return isHovered ? hovered : 1
    }
}

/// What tells the capsule styles apart; each style names its own brand tokens.
struct LintelCapsuleAppearance {
    var text: Color
    /// `nil`: no background of its own.
    var fill: Color?
    var border: Color?
    /// Drawn over the fill while the pointer is on the button.
    var hoverFill: Color?
    var hoverOpacity: Double = 1
}

/// The body of the capsule styles. The whole capsule takes the click and gives the keyboard focus ring its shape. A
/// label that sets its own font (the banner's buttons) keeps it.
struct LintelCapsuleButton: View {
    let configuration: ButtonStyleConfiguration
    let appearance: LintelCapsuleAppearance

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.lintelTextSize) private var textSize
    @State private var isHovered = false

    /// The label with its full side padding; with less of it when only that keeps it on one line; else wrapped.
    private var label: some View {
        let full = LintelButtonMetrics.horizontalPadding(textSize)
        return ViewThatFits(in: .horizontal) {
            configuration.label.padding(.horizontal, full)
            configuration.label.padding(.horizontal, LintelButtonMetrics.squeezedPadding)
            // Nothing fits on one line: the last choice is taken, and it wraps inside the full padding.
            configuration.label.padding(.horizontal, full)
        }
    }

    var body: some View {
        label
            .font(textSize.lintelFont(.bodyStrong))
            .fontWeight(.semibold)
            .foregroundStyle(appearance.text)
            .multilineTextAlignment(.center)
            .padding(.vertical, LintelSpacing.xs)
            .frame(minHeight: LintelButtonMetrics.height(textSize))
            // Never stretched by a taller row: the least height, or the text's when it wraps.
            .fixedSize(horizontal: false, vertical: true)
            .background {
                if let fill = appearance.fill { LintelButtonMetrics.capsule.fill(fill) }
                if isHovered, isEnabled, let hover = appearance.hoverFill { LintelButtonMetrics.capsule.fill(hover) }
            }
            .overlay {
                if let border = appearance.border {
                    LintelButtonMetrics.capsule.strokeBorder(border, lineWidth: 1)
                }
            }
            .contentShape([.interaction, .focusEffect], LintelButtonMetrics.capsule)
            .opacity(
                LintelButtonMetrics.opacity(
                    isEnabled: isEnabled, isPressed: configuration.isPressed, isHovered: isHovered,
                    hovered: appearance.hoverOpacity)
            )
            .onHover { isHovered = $0 }
    }
}
