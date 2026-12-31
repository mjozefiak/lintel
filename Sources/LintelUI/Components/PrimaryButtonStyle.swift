import SwiftUI

/// The primary button: an accent capsule with `onAccent` text. Used for the one action the user has to take
/// (Download on a needed model); every other action takes `LintelSecondaryButtonStyle`.
///
/// `isTinted` is the same capsule while its press starts nothing yet (a card that still asks): `accentText` on the
/// selection tint. It is a look only, never `.disabled`: the press answers with the question.
public struct LintelPrimaryButtonStyle: ButtonStyle {
    let isTinted: Bool

    public init(isTinted: Bool = false) { self.isTinted = isTinted }

    var appearance: LintelCapsuleAppearance {
        LintelCapsuleAppearance(
            text: isTinted ? LintelBrand.accentText : LintelBrand.onAccent,
            fill: isTinted ? LintelBrand.windowSelectionTint : LintelBrand.accent, hoverOpacity: 0.9)
    }

    public func makeBody(configuration: Configuration) -> some View {
        LintelCapsuleButton(configuration: configuration, appearance: appearance)
    }
}
