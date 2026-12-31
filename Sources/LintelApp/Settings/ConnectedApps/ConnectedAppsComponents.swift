import LintelUI
import SwiftUI

/// The square with an app's symbol. Brand neutrals only: no vendor colours or logos.
struct ConnectedAppTile: View {
    enum Content {
        case symbol(String)
        /// A symbol that warns, in the error colour.
        case alert(String)
    }

    static let side: CGFloat = 32

    let content: Content

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Group {
            switch content {
            case .symbol(let name):
                Image(systemName: name).font(textSize.font(.callout)).foregroundStyle(LintelBrand.ink)
            case .alert(let name):
                Image(systemName: name).font(textSize.font(.callout)).foregroundStyle(LintelBrand.statusError)
            }
        }
        .frame(width: Self.side * textSize.scale, height: Self.side * textSize.scale)
        .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: LintelRadius.field))
        .accessibilityHidden(true)
    }
}

/// A state in words with a symbol next to them, so the state is never told by colour alone.
struct ConnectedAppStatusLabel: View {
    enum Tone {
        case ok, attention, neutral
    }

    let tone: Tone
    let text: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(verbatim: text)
        }
        .settingsValue()
        .fixedSize()
    }

    private var symbol: String {
        switch tone {
        case .ok: "checkmark"
        case .attention: "exclamationmark.triangle.fill"
        case .neutral: "circle"
        }
    }

    private var color: Color {
        switch tone {
        case .ok: LintelBrand.statusOk
        case .attention: LintelBrand.statusAttention
        case .neutral: LintelBrand.secondaryText
        }
    }
}

/// A button of the page or of a sheet: the label is at least 24 pt high with the style's padding.
struct ConnectedAppsButton: View {
    enum Kind {
        /// `plain` draws no background until the pointer is over it.
        case bordered, primary, destructive, plain
    }

    let title: String
    var kind = Kind.bordered
    var symbol: String?
    /// After the title: the chevrons of a button that opens a choice.
    var trailingSymbol: String?
    /// The app of the button's row, read after the title: a page of "Connect…" buttons says which one is which.
    var app: String?
    /// Return and Esc in a sheet.
    var shortcut: KeyboardShortcut?
    let action: () -> Void

    var body: some View {
        switch kind {
        case .bordered: button.buttonStyle(LintelSecondaryButtonStyle())
        case .primary: button.buttonStyle(LintelPrimaryButtonStyle())
        case .destructive: button.buttonStyle(LintelDestructiveProminentButtonStyle())
        case .plain: button.buttonStyle(LintelPlainButtonStyle())
        }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text(verbatim: title)
                if let trailingSymbol { Image(systemName: trailingSymbol).accessibilityHidden(true) }
            }
            .frame(minHeight: 18)
        }
        .keyboardShortcut(shortcut)
        .accessibilityLabel(Text(verbatim: app.map { "\(title), \($0)" } ?? title))
    }
}

/// A link: words in the accent's text colour, underlined under the pointer, at least 24 pt high.
struct ConnectedAppsLink: View {
    let title: String
    let action: () -> Void

    @Environment(\.lintelTextSize) private var textSize
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .underline(isHovered)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(textSize.lintelFont(.supportingStrong))
        .foregroundStyle(LintelBrand.accentText)
        .onHover { isHovered = $0 }
    }
}

/// One app's row: its tile, name and a line under them, the state and buttons beside, and what goes below.
struct ConnectedAppRow<Trailing: View, Below: View>: View {
    let tile: ConnectedAppTile.Content
    let name: String
    let help: String?
    /// What did not work, under the line, with a warning symbol.
    var warning: String?
    /// What VoiceOver reads for the tile, the name and the lines as one element; `nil` reads them one by one. The
    /// buttons beside stay their own elements.
    var spoken: String?
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let below: Below

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsRowLayout(textSize: textSize) {
                label.settingsRowLabel()
                trailing
            }
            below
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var label: some View {
        let stack = HStack(alignment: .center, spacing: LintelSpacing.m * textSize.scale) {
            ConnectedAppTile(content: tile)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).font(textSize.lintelFont(.body))
                if let help {
                    Text(verbatim: help).settingsExplanation()
                }
                if let warning {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(LintelBrand.statusAttention)
                        Text(verbatim: warning).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(textSize.lintelFont(.explanation))
                }
            }
        }
        if let spoken {
            stack.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: spoken))
        } else {
            stack
        }
    }
}

extension ConnectedAppRow where Below == EmptyView {
    init(
        tile: ConnectedAppTile.Content, name: String, help: String?, warning: String? = nil, spoken: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            tile: tile, name: name, help: help, warning: warning, spoken: spoken, trailing: trailing,
            below: { EmptyView() })
    }
}
