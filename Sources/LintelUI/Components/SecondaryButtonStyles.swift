import SwiftUI

/// The secondary button: a card-coloured capsule with a hairline border and ink text. The main window's host applies
/// it to every button that sets no style of its own, so the host's accent tint (toggles, links, primary actions) no
/// longer reaches secondary buttons. A button with the `.destructive` role draws as `LintelDestructiveButtonStyle`.
public struct LintelSecondaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        LintelCapsuleButton(
            configuration: configuration,
            appearance: .bordered(
                text: configuration.role == .destructive ? LintelBrand.statusError : LintelBrand.ink))
    }
}

/// The secondary button with `status.error` text, for the actions that delete data (Clear History, Erase Data,
/// Reset Ranking).
public struct LintelDestructiveButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        LintelCapsuleButton(configuration: configuration, appearance: .bordered(text: LintelBrand.statusError))
    }
}

/// The confirm button of a destructive `ConfirmSheet`: a `status.error` capsule with `onStatus` text (4.5:1 in both
/// appearances, asserted in `BrandContrastTests`).
public struct LintelDestructiveProminentButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        LintelCapsuleButton(
            configuration: configuration,
            appearance: LintelCapsuleAppearance(
                text: LintelBrand.onStatus, fill: LintelBrand.statusError, hoverOpacity: 0.9))
    }
}

extension LintelCapsuleAppearance {
    @MainActor static func bordered(text: Color) -> LintelCapsuleAppearance {
        LintelCapsuleAppearance(
            text: text, fill: LintelBrand.card, border: LintelBrand.hairline, hoverFill: LintelBrand.fill)
    }
}

extension View {
    /// The red destructive button (`LintelDestructiveButtonStyle`).
    public func lintelDestructiveButton() -> some View { buttonStyle(LintelDestructiveButtonStyle()) }

    /// Ink instead of the accent for a control's value (menu pickers).
    public func lintelSecondaryTint() -> some View { tint(LintelBrand.ink) }

    /// The ring of the button Return presses in a sheet, around a capsule button.
    public func lintelDefaultButtonRing() -> some View {
        overlay {
            LintelButtonMetrics.capsule
                .stroke(LintelBrand.accent, lineWidth: 2)
                .padding(-1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
