import LintelUI
import SwiftUI

/// The square with an app's initial or symbol. Brand neutrals only: no vendor colours.
struct ConnectedAppTile: View {
    enum Content {
        case letters(String)
        case symbol(String)
    }

    let content: Content

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Group {
            switch content {
            case .letters(let letters):
                Text(verbatim: letters).font(textSize.font(.callout, weight: .bold))
            case .symbol(let name):
                Image(systemName: name).font(textSize.font(.callout))
            }
        }
        .foregroundStyle(LintelBrand.ink)
        .frame(width: 28 * textSize.scale, height: 28 * textSize.scale)
        .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: 7))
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

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .foregroundStyle(LintelBrand.secondaryText)
        }
        .font(textSize.font(.callout))
        .fixedSize()
    }

    private var symbol: String {
        switch tone {
        case .ok: "checkmark.circle.fill"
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
        case bordered, primary, destructive
    }

    let title: String
    var kind = Kind.bordered
    var symbol: String?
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
        }
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                Text(verbatim: title)
            }
            .frame(minHeight: 18)
        }
        .keyboardShortcut(shortcut)
        .accessibilityLabel(Text(verbatim: app.map { "\(title), \($0)" } ?? title))
    }
}

/// A neutral link (the prototype's links carry no accent colour): underlined ink, at least 24 pt high.
struct ConnectedAppsLink: View {
    let title: String
    let action: () -> Void

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .underline()
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(textSize.font(.callout))
        .foregroundStyle(LintelBrand.secondaryText)
    }
}
