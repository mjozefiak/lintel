import SwiftUI

/// The button without a background, for dismissing and going back: `secondaryText`, `fill` under the pointer, with
/// the height and padding of the other capsules.
public struct LintelPlainButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        LintelCapsuleButton(
            configuration: configuration,
            appearance: LintelCapsuleAppearance(text: LintelBrand.secondaryText, hoverFill: LintelBrand.fill))
    }
}

/// The round icon button: an ink symbol on a `fill` circle. The label is only a picture, so the style cannot be made
/// without the words VoiceOver says.
public struct LintelCircleButtonStyle: ButtonStyle {
    /// The sidebar rail's Record has two looks of its own, so the public style stays one.
    enum Look {
        case plain
        /// An `onAccent` symbol on an accent circle.
        case accent
        /// An accent symbol on `fill`; readable while disabled ("Recording").
        case status
    }

    private let accessibilityLabel: Text
    private let look: Look

    public init(accessibilityLabel: Text) {
        self.init(accessibilityLabel: accessibilityLabel, look: .plain)
    }

    init(accessibilityLabel: Text, look: Look) {
        self.accessibilityLabel = accessibilityLabel
        self.look = look
    }

    public func makeBody(configuration: Configuration) -> some View {
        LintelCircleButton(configuration: configuration, accessibilityLabel: accessibilityLabel, look: look)
    }
}

private struct LintelCircleButton: View {
    let configuration: ButtonStyleConfiguration
    let accessibilityLabel: Text
    let look: LintelCircleButtonStyle.Look

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.lintelTextSize) private var textSize
    @State private var isHovered = false

    var body: some View {
        let side = LintelButtonMetrics.height(textSize)
        configuration.label
            .labelStyle(.iconOnly)
            .font(textSize.lintelFont(.bodyStrong))
            .foregroundStyle(symbol)
            .accessibilityLabel(accessibilityLabel)
            .frame(width: side, height: side)
            .background {
                Circle().fill(disc)
                // A second layer of the same tint under the pointer.
                if isHovered, isEnabled, look == .plain { Circle().fill(LintelBrand.fill) }
            }
            .contentShape([.interaction, .focusEffect], Circle())
            .opacity(
                LintelButtonMetrics.opacity(
                    isEnabled: isEnabled || look == .status, isPressed: configuration.isPressed,
                    isHovered: isHovered, hovered: look == .accent ? 0.9 : 1)
            )
            .onHover { isHovered = $0 }
    }

    private var symbol: Color {
        switch look {
        case .plain: LintelBrand.ink
        case .accent: LintelBrand.onAccent
        case .status: LintelBrand.accentText
        }
    }

    private var disc: Color {
        switch look {
        case .plain, .status: LintelBrand.fill
        case .accent: LintelBrand.accent
        }
    }
}
