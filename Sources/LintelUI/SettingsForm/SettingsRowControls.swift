import SwiftUI

/// What a pane says about a control of a settings row (spec `2026-12-23-settings-welcome`, "The container").
private struct SettingsFieldWidth: ViewModifier {
    @Environment(\.lintelTextSize) private var textSize

    func body(content: Content) -> some View {
        let widest = (SettingsLayout.fieldWidth.upperBound * textSize.scale).rounded()
        content
            // The ideal width is named, so the typed text does not set it.
            .frame(minWidth: SettingsLayout.fieldWidth.lowerBound, idealWidth: widest, maxWidth: widest)
            .layoutValue(key: SettingsShrinkableKey.self, value: true)
    }
}

private struct SettingsValueStyle: ViewModifier {
    @Environment(\.lintelTextSize) private var textSize

    func body(content: Content) -> some View {
        content
            .font(textSize.lintelFont(.body))
            .foregroundStyle(LintelBrand.secondaryText)
    }
}

extension View {
    /// A text field of a row: 320 pt times the text scale where there is room, narrower down to 180 pt before it goes
    /// under its label. What is typed changes neither its width nor its place. The field has to be a control of the
    /// row itself: inside a stack it keeps its width and the stack moves as one.
    public func settingsField() -> some View { modifier(SettingsFieldWidth()) }

    /// A value in words ("Allowed", "3"): the body font in the secondary colour. Buttons, menus and fields are not
    /// marked. A font or a colour set on the view itself stays.
    public func settingsValue() -> some View { modifier(SettingsValueStyle()) }
}
