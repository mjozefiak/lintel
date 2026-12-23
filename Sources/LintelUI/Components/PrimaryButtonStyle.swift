import SwiftUI

/// The primary button: an accent capsule with `onAccent` text. Used for the one action the user has to take
/// (Download on a needed model); every other action takes `LintelSecondaryButtonStyle`.
public struct LintelPrimaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        LintelCapsuleButton(
            configuration: configuration,
            appearance: LintelCapsuleAppearance(
                text: LintelBrand.onAccent, fill: LintelBrand.accent, hoverOpacity: 0.9))
    }
}
