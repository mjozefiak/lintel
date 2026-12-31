import SwiftUI

/// `LabeledContent` in a settings form: the label and the content on one `SettingsRowLayout`. It gives no height and no
/// inset (`LintelFormStyle` does), so a row inside another layout does not get them twice. It gives the content no
/// colour and no font, so a button or a field never looks switched off: a value in words is marked `settingsValue()`.
public struct SettingsLabeledContentStyle: LabeledContentStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        SettingsLabeledRow(configuration: configuration)
    }
}

/// `Toggle` in a settings form: the label on the left and a switch on the right. For VoiceOver, Voice Control and Switch
/// Control the switch is one element named by the title of the label; the title and the explanation are also there as
/// texts, as in the system's form. A switch with a hidden label is an `AXToggle` without the press action (#289), so the
/// name and the press have to sit on one element.
public struct SettingsToggleStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        SettingsToggleRow(configuration: configuration)
    }
}

private struct SettingsLabeledRow: View {
    let configuration: LabeledContentStyleConfiguration

    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.labelsVisibility) private var labelsVisibility
    @Environment(\.lintelSettingsNestedRow) private var isNested
    @Namespace private var pair

    var body: some View {
        SettingsRowLayout(textSize: textSize, hugs: isNested) {
            if labelsVisibility != .hidden {
                VStack(alignment: .leading, spacing: LintelSpacing.xxs) { configuration.label }
                    .settingsRowLabelContent(textSize)
                    .accessibilityLabeledPair(role: .label, id: 0, in: pair)
                    .settingsRowLabel()
            }
            // One view per control, so that several buttons can stand in several lines.
            // The environment goes on the content before it is split: set on a resolved subview, it does not reach
            // the row style of a control.
            Group(subviews: configuration.content.environment(\.lintelSettingsNestedRow, true)) { controls in
                ForEach(controls) { control in
                    control
                        .accessibilityLabeledPair(role: .content, id: 0, in: pair)
                }
            }
        }
    }
}

private struct SettingsToggleRow: View {
    let configuration: ToggleStyleConfiguration

    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.labelsVisibility) private var labelsVisibility
    @Environment(\.lintelSettingsNestedRow) private var isNested

    var body: some View {
        SettingsRowLayout(textSize: textSize, hugs: isNested) {
            if labelsVisibility != .hidden {
                VStack(alignment: .leading, spacing: LintelSpacing.xxs) { configuration.label }
                    .settingsRowLabelContent(textSize)
                    .settingsRowLabel()
            }
            Toggle(configuration)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        // Explicitly the system switch: this style is in the environment and would call itself.
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

extension EnvironmentValues {
    /// Set on the content of a row, so that a row inside it takes only its own width.
    @Entry var lintelSettingsNestedRow = false
}

extension View {
    /// What a row gives its label: the rows' font (here and not on the whole form, from where it would reach the sheets
    /// and popovers opened from the rows) and the mark for a row inside it.
    fileprivate func settingsRowLabelContent(_ textSize: TextSize) -> some View {
        environment(\.lintelSettingsNestedRow, true).font(textSize.lintelFont(.body))
    }
}

/// An explanation under a label or under a row: 11 pt in the secondary colour (decision D1 of LIN-147). Errors and
/// states keep their own look.
public struct SettingsExplanationStyle: ViewModifier {
    @Environment(\.lintelTextSize) private var textSize

    public init() {}

    public func body(content: Content) -> some View {
        content
            .font(textSize.lintelFont(.explanation))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// Styles an explanation (`SettingsExplanationStyle`).
    public func settingsExplanation() -> some View { modifier(SettingsExplanationStyle()) }
}
