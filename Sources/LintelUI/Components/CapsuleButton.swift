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

    /// The side padding of every button in a column marked with `lintelCompactButtons()`, at every text size.
    static let compactPadding = LintelSpacing.m

    /// One dimming rule for every button: 0.45 disabled, 0.8 pressed, `hovered` under the pointer (0.9 for a
    /// filled button, 1 for one that shows the pointer with `LintelBrand.fill` instead).
    static func opacity(isEnabled: Bool, isPressed: Bool, isHovered: Bool, hovered: Double = 1) -> Double {
        if !isEnabled { return 0.45 }
        if isPressed { return 0.8 }
        return isHovered ? hovered : 1
    }
}

extension EnvironmentValues {
    @Entry var lintelCompactButtons = false
    @Entry var lintelReadableDisabledButtons = false
}

extension View {
    /// Buttons in here take the smaller side padding, all of them alike: for a column too narrow for two full ones,
    /// where a word would break.
    public func lintelCompactButtons() -> some View { environment(\.lintelCompactButtons, true) }

    /// A switched-off button with a background keeps words that can be read (at least 4.5:1) instead of fading: the
    /// neutral `fill`, `secondaryText` and a hairline, whatever its style. For a button a person waits to press.
    public func lintelReadableDisabledButtons() -> some View {
        environment(\.lintelReadableDisabledButtons, true)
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
    /// `false` for a disabled button that reports what is going on and has to stay readable (the sidebar's
    /// "Recording").
    var dimsWhenDisabled = true
}

/// The body of the capsule styles. The whole capsule takes the click and gives the keyboard focus ring its shape. A
/// label that sets its own font (the banner's buttons) keeps it.
struct LintelCapsuleButton: View {
    let configuration: ButtonStyleConfiguration
    let appearance: LintelCapsuleAppearance

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.lintelCompactButtons) private var isCompact
    @Environment(\.lintelReadableDisabledButtons) private var readableDisabled
    @State private var isHovered = false

    private var appearanceNow: LintelCapsuleAppearance {
        guard !isEnabled, readableDisabled, appearance.fill != nil else { return appearance }
        return LintelCapsuleAppearance(
            text: LintelBrand.secondaryText, fill: LintelBrand.fill, border: LintelBrand.hairline)
    }

    var body: some View {
        let shown = appearanceNow
        let staysSolid = !isEnabled && readableDisabled && appearance.fill != nil
        return configuration.label
            .font(textSize.lintelFont(.bodyStrong))
            .fontWeight(.semibold)
            .foregroundStyle(shown.text)
            .multilineTextAlignment(.center)
            .padding(
                .horizontal,
                isCompact ? LintelButtonMetrics.compactPadding : LintelButtonMetrics.horizontalPadding(textSize)
            )
            .padding(.vertical, LintelSpacing.xs)
            .frame(minHeight: LintelButtonMetrics.height(textSize))
            // Never stretched by a taller row: the least height, or the text's when it wraps.
            .fixedSize(horizontal: false, vertical: true)
            .background {
                if let fill = shown.fill { LintelButtonMetrics.capsule.fill(fill) }
                if isHovered, isEnabled, let hover = shown.hoverFill { LintelButtonMetrics.capsule.fill(hover) }
            }
            .overlay {
                if let border = shown.border {
                    LintelButtonMetrics.capsule.strokeBorder(border, lineWidth: 1)
                }
            }
            .contentShape([.interaction, .focusEffect], LintelButtonMetrics.capsule)
            .opacity(
                staysSolid
                    ? 1
                    : LintelButtonMetrics.opacity(
                        isEnabled: isEnabled || !appearance.dimsWhenDisabled, isPressed: configuration.isPressed,
                        isHovered: isHovered, hovered: shown.hoverOpacity)
            )
            .onHover { isHovered = $0 }
    }
}
