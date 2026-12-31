import SwiftUI

/// The template of a plugin settings pane (spec `2026-11-04-lintel-main-window`, UI/UX): Basics on top, an
/// Advanced `DisclosureGroup` and a Data section. It has no banner slot: the host draws the one `StatusBanner`
/// above the pane. Text sizes come from `lintelTextSize`, colours from `LintelBrand`, and the form sits on the
/// prototype's warm neutrals (`windowBackground`, `card`; no glass).
public struct SettingsPane<Basics: View, Advanced: View, Data: View>: View {
    private let basics: Basics
    private let advanced: Advanced?
    private let data: Data?
    /// The Data section's header; `nil` is "Data". Dictation calls it "History" (prototype `set-dictation`).
    private let dataTitle: LocalizedStringResource?

    @Environment(\.lintelTextSize) private var textSize
    @State private var advancedExpanded = false

    public init(
        dataTitle: LocalizedStringResource? = nil,
        @ViewBuilder basics: () -> Basics,
        @ViewBuilder advanced: () -> Advanced,
        @ViewBuilder data: () -> Data
    ) {
        self.basics = basics()
        self.advanced = advanced()
        self.data = data()
        self.dataTitle = dataTitle
    }

    fileprivate init(basics: Basics, advanced: Advanced?, data: Data?, dataTitle: LocalizedStringResource? = nil) {
        self.basics = basics
        self.advanced = advanced
        self.data = data
        self.dataTitle = dataTitle
    }

    public var body: some View {
        form.formStyle(LintelFormStyle()).lintelFormSurfaces()
    }

    private var form: some View {
        Form {
            basics
            if let advanced {
                SettingsDisclosureSection(isExpanded: $advancedExpanded) {
                    advanced
                } label: {
                    Text("Advanced", comment: "Settings pane section title")
                }
            }
            if let data {
                Section {
                    data
                } header: {
                    Group {
                        if let dataTitle {
                            Text(dataTitle)
                        } else {
                            Text("Data", comment: "Settings pane section title for the data a feature keeps")
                        }
                    }
                    .settingsSectionHeader()
                }
            }
        }
    }
}

/// The prototype's neutrals on a settings form: the window's `windowBackground` shows through instead of a form
/// fill, and text is `ink` over `secondaryText` over `hairline` (prototype `--ink`, `--sec`: values, help lines).
public struct LintelFormSurfaces: ViewModifier {
    public init() {}

    public func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .foregroundStyle(LintelBrand.ink, LintelBrand.secondaryText, LintelBrand.hairline)
    }
}

extension View {
    /// The warm neutral surfaces of a settings form (`LintelFormSurfaces`).
    public func lintelFormSurfaces() -> some View { modifier(LintelFormSurfaces()) }
}

extension SettingsPane where Advanced == EmptyView, Data == EmptyView {
    public init(@ViewBuilder basics: () -> Basics) {
        self.init(basics: basics(), advanced: nil, data: nil)
    }
}

extension SettingsPane where Data == EmptyView {
    public init(@ViewBuilder basics: () -> Basics, @ViewBuilder advanced: () -> Advanced) {
        self.init(basics: basics(), advanced: advanced(), data: nil)
    }
}

extension SettingsPane where Advanced == EmptyView {
    public init(
        dataTitle: LocalizedStringResource? = nil, @ViewBuilder basics: () -> Basics, @ViewBuilder data: () -> Data
    ) {
        self.init(basics: basics(), advanced: nil, data: data(), dataTitle: dataTitle)
    }
}

/// The one-sentence footer under a setting: an explanation (`settingsExplanation()`). As a row it is a note of the
/// row above it (no hairline between them). Anything longer belongs in `.help` or a Learn more link; the source-scanning test `no-long-footer` rejects literals over `maxLength` characters.
public struct SettingsFooter: View {
    /// Longest footer literal the scanning test accepts.
    public static let maxLength = 140

    private let text: LocalizedStringResource

    public init(_ text: LocalizedStringResource) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .settingsExplanation()
            .settingsNote()
    }
}

/// The title of a section in a settings form: 13 pt semibold in `ink`, and the one heading of its header.
public struct SettingsSectionHeaderStyle: ViewModifier {
    @Environment(\.lintelTextSize) private var textSize

    public init() {}

    public func body(content: Content) -> some View {
        content
            .font(textSize.lintelFont(.bodyStrong))
            .foregroundStyle(LintelBrand.ink)
            .accessibilityAddTraits(.isHeader)
            .containerValue(\.lintelSettingsSectionTitle, true)
    }
}

extension View {
    /// Styles a settings section header (`SettingsSectionHeaderStyle`).
    public func settingsSectionHeader() -> some View { modifier(SettingsSectionHeaderStyle()) }
}

/// A collapsible settings section: Advanced in `SettingsPane`, Storage in Models. It is a plain line (prototype
/// `.disc`: a chevron and a secondary semibold label, no card) and the rows appear in a card under it when
/// expanded.
public struct SettingsDisclosureSection<Content: View, Label: View, Footer: View>: View {
    @Binding private var isExpanded: Bool
    private let content: Content
    private let label: Label
    private let footer: Footer

    @Environment(\.lintelTextSize) private var textSize

    public init(
        isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label,
        @ViewBuilder footer: () -> Footer
    ) {
        _isExpanded = isExpanded
        self.content = content()
        self.label = label()
        self.footer = footer()
    }

    public var body: some View {
        Section {
            if isExpanded { content }
        } header: {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(textSize.font(.caption1, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    label.font(textSize.font(.callout, weight: .semibold))
                }
                .foregroundStyle(LintelBrand.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(
                isExpanded
                    ? Text("Expanded", comment: "Disclosure state, spoken")
                    : Text("Collapsed", comment: "Disclosure state, spoken")
            )
            .accessibilityIdentifier("settings.disclosure")
        } footer: {
            footer
        }
        // Read by `LintelFormStyle`: the line stands nearer to the card above it.
        .containerValue(\.lintelSettingsNearPrevious, true)
    }
}

extension SettingsDisclosureSection where Footer == EmptyView {
    public init(
        isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label
    ) {
        self.init(isExpanded: isExpanded, content: content, label: label, footer: { EmptyView() })
    }
}
