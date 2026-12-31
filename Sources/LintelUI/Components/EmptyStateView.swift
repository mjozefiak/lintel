import SwiftUI

/// The empty state of a list or a pane (spec `2026-11-24-notes-explorer-main-window`, C13; the figures, spec
/// `2026-12-23-settings-welcome`, "Empty places"): a figure, one sentence, optionally one line of help, one action
/// and under it one quiet action. The action is a bordered button, never filled: the window's filled button is Record
/// (C3, at most one per card or group), and links stay neutral (owner decision 4). The figure is decoration; the
/// words carry the meaning, and the group reads as one element for VoiceOver.
public struct EmptyStateView: View {
    public enum Figure: Equatable, Sendable {
        case none
        /// A problem, in the error colour. Hum never stands beside one.
        case symbol(String)
        case ring
        /// Hum asleep: there is nothing to do here yet. Its place stays when Hum may not be drawn
        /// (`lintelHumAllowed`), so nothing moves.
        case hum
    }

    public static let humSize: CGFloat = 84

    let figure: Figure
    private let message: Text
    private let hint: Text?
    private let actionTitle: Text?
    private let secondaryTitle: Text?
    private let secondaryAction: () -> Void
    private let action: () -> Void
    @Environment(\.lintelTextSize) private var textSize

    public init(
        figure: Figure = .ring, message: Text, hint: Text? = nil, actionTitle: Text? = nil,
        secondaryTitle: Text? = nil, secondaryAction: @escaping () -> Void = {},
        action: @escaping () -> Void = {}
    ) {
        self.figure = figure
        self.message = message
        self.hint = hint
        self.actionTitle = actionTitle
        self.secondaryTitle = secondaryTitle
        self.secondaryAction = secondaryAction
        self.action = action
    }

    public var body: some View {
        // The words keep this margin; a button has nearly the whole column, the narrowest list included.
        let margin = 18 * textSize.scale - LintelSpacing.xxs
        VStack(spacing: 10 * textSize.scale) {
            drawnFigure
                .accessibilityHidden(true)
            message
                .font(textSize.lintelFont(.bodyStrong))
                .foregroundStyle(LintelBrand.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, margin)
            if let hint {
                hint
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, margin)
            }
            if let actionTitle {
                Button(action: action) { actionTitle }
                    .buttonStyle(LintelSecondaryButtonStyle())
                    .padding(.top, 2 * textSize.scale)
            }
            if let secondaryTitle {
                Button(action: secondaryAction) { secondaryTitle }
                    .buttonStyle(LintelPlainButtonStyle())
                    .lintelCompactButtons()
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, LintelSpacing.xxs)
        .padding(.vertical, 24 * textSize.scale)
        .frame(maxWidth: 320 * textSize.scale)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var drawnFigure: some View {
        switch figure {
        case .none:
            EmptyView()
        case .symbol(let name):
            Image(systemName: name)
                .font(textSize.lintelFont(.columnTitle))
                .foregroundStyle(LintelBrand.statusError)
        case .ring:
            LintelRing(.idle, mark: .meeting, baseSize: 40)
        case .hum:
            HumView(.sleeping, size: Self.humSize)
        }
    }
}
