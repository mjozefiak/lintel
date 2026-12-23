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
    private let accessibilityLabel: Text

    public init(accessibilityLabel: Text) {
        self.accessibilityLabel = accessibilityLabel
    }

    public func makeBody(configuration: Configuration) -> some View {
        LintelCircleButton(configuration: configuration, accessibilityLabel: accessibilityLabel)
    }
}

private struct LintelCircleButton: View {
    let configuration: ButtonStyleConfiguration
    let accessibilityLabel: Text

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.lintelTextSize) private var textSize
    @State private var isHovered = false

    var body: some View {
        let side = LintelButtonMetrics.height(textSize)
        configuration.label
            .labelStyle(.iconOnly)
            .font(textSize.lintelFont(.bodyStrong))
            .foregroundStyle(LintelBrand.ink)
            .accessibilityLabel(accessibilityLabel)
            .frame(width: side, height: side)
            .background {
                Circle().fill(LintelBrand.fill)
                // A second layer of the same tint under the pointer.
                if isHovered, isEnabled { Circle().fill(LintelBrand.fill) }
            }
            .contentShape([.interaction, .focusEffect], Circle())
            .opacity(
                LintelButtonMetrics.opacity(
                    isEnabled: isEnabled, isPressed: configuration.isPressed, isHovered: isHovered)
            )
            .onHover { isHovered = $0 }
    }
}
