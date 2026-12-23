import LintelKit
import LintelUI
import SwiftUI

/// The one status banner above a Settings pane in the main window (spec step 2.2), drawn by `SettingsHost`.
/// The glyph takes its colour from the `status.*` tokens; the text stays in the label colours. The icon, title
/// and detail are announced as one unit; the buttons (at most two, the first is primary) follow it.
struct StatusBanner: View {
    let banner: StatusDerivation.Banner
    /// True while an action runs: the buttons are disabled.
    let isBusy: Bool
    let onAction: (SettingsStatusAction) -> Void

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        // The first that fits. `ViewThatFits` compares ideal widths, so the text column states one (the least it
        // needs) instead of the width of its text on one line.
        ViewThatFits(in: .horizontal) {
            beside
            under(HStackLayout(spacing: 8), .below)
            under(VStackLayout(alignment: .leading, spacing: 8), .stacked)
        }
        .padding(.vertical, Self.verticalPadding)
        .padding(.horizontal, 14)
        .background(Self.cardFill, in: RoundedRectangle(cornerRadius: Self.cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius).strokeBorder(Self.hairline, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.banner")
    }

    private var textColumnWidth: CGFloat { (Self.textColumnMinimum * textSize.scale).rounded() }

    private var beside: some View {
        HStack(alignment: .center, spacing: 12) {
            announced(
                HStack(alignment: .center, spacing: 12) {
                    Self.glyph(banner.level, textSize: textSize)
                    text.frame(
                        minWidth: textColumnWidth, idealWidth: textColumnWidth, maxWidth: .infinity,
                        alignment: .leading)
                })
            buttons(HStackLayout(spacing: 8))
        }
        .preference(key: ArrangementKey.self, value: .beside)
    }

    /// The buttons under the text, on the text's leading edge.
    private func under(_ layout: some Layout, _ arrangement: Arrangement) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Self.glyph(banner.level, textSize: textSize)
            VStack(alignment: .leading, spacing: 8) {
                announced(text.frame(idealWidth: textColumnWidth, maxWidth: .infinity, alignment: .leading))
                buttons(layout)
            }
        }
        .preference(key: ArrangementKey.self, value: arrangement)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: banner.title)
                .font(textSize.font(.body, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let detail = banner.detail {
                Text(verbatim: detail)
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The text (and the glyph beside it, which is hidden from VoiceOver) is spoken as one unit.
    private func announced(_ view: some View) -> some View {
        view
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: banner.accessibilityLabel))
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("settings.banner.text")
    }

    private func buttons(_ layout: some Layout) -> some View {
        let actions = Array(banner.actions.prefix(StatusDerivation.maximumActions))
        return layout {
            ForEach(actions.indices, id: \.self) { index in
                button(actions[index], primary: index == 0)
            }
        }
    }

    /// Which layout is on screen; only the layout test reads it.
    nonisolated enum Arrangement: Equatable, Sendable {
        /// The buttons beside the text.
        case beside
        /// The buttons under the text, in a row.
        case below
        /// The buttons under the text, one under another.
        case stacked
    }

    nonisolated struct ArrangementKey: PreferenceKey {
        static let defaultValue: Arrangement? = nil
        static func reduce(value: inout Arrangement?, nextValue: () -> Arrangement?) {
            value = value ?? nextValue()
        }
    }

    /// The prototype's `.bn`: a card like the grouped form's sections, with a hairline border.
    static let cornerRadius: CGFloat = 10
    /// The least width of the text beside the buttons at Medium (it grows with the text size); with less, the
    /// buttons go under the text.
    static let textColumnMinimum: CGFloat = 160
    /// Padding 10 plus the prototype's 1.45 line height, which the system text styles do not have.
    static let verticalPadding: CGFloat = 13
    /// The filled circle behind the glyph at Medium (prototype `.bn .g`, 1.9 em of 13 pt).
    static let glyphDiameter: CGFloat = 25
    /// The glyph's size against the circle (prototype `.ic`, 1.15 em in a 1.9 em circle, drawn with a thin
    /// 1.4 stroke: semibold at a little over half the circle reads the same).
    static let glyphScale: CGFloat = 0.52
    /// The prototype's `--card` with a `--hair` border, like the grouped form's cards.
    static let cardFill = LintelBrand.card
    static let hairline = LintelBrand.hairline

    /// The level's colour as a filled circle with the glyph cut out in `onStatus`.
    static func glyph(_ level: SettingsStatus.Level, textSize: TextSize) -> some View {
        let diameter = (glyphDiameter * textSize.scale).rounded()
        return Circle()
            .fill(color(level))
            .frame(width: diameter, height: diameter)
            .overlay {
                Image(systemName: symbolName(level))
                    .font(.system(size: diameter * glyphScale, weight: .semibold))
                    .foregroundStyle(LintelBrand.onStatus)
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func button(_ action: SettingsStatusAction, primary: Bool) -> some View {
        let label = Text(action.title).font(textSize.font(.callout)).lineLimit(1).fixedSize()
        if primary {
            Button {
                onAction(action)
            } label: {
                label
            }
            .buttonStyle(LintelPrimaryButtonStyle())
            .disabled(isBusy)
        } else {
            Button {
                onAction(action)
            } label: {
                label
            }
            .buttonStyle(LintelSecondaryButtonStyle())
            .disabled(isBusy)
        }
    }

    static func symbolName(_ level: SettingsStatus.Level) -> String {
        switch level {
        case .ok: "checkmark"
        // The prototype's `warn` for attention and error (the colour tells them apart) and `info`, a ringed i.
        case .attention, .error: "exclamationmark.triangle"
        case .neutral: "info.circle"
        }
    }

    static func color(_ level: SettingsStatus.Level) -> Color {
        switch level {
        case .ok: LintelBrand.statusOk
        case .attention: LintelBrand.statusAttention
        case .error: LintelBrand.statusError
        // The prototype's `.bn .g` default: `--sec`.
        case .neutral: LintelBrand.secondaryText
        }
    }
}
