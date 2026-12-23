import Foundation
import LintelUI
import SwiftUI

/// What a toast says: a countdown with Undo, or what just happened.
struct ActionToastContent: Sendable, Equatable {
    var symbol: String
    var text: String
    var canUndo: Bool
}

/// The short line at the bottom of the window after a click. Esc closes it.
struct ActionToast: View {
    let content: ActionToastContent
    var undo: @MainActor () -> Void = {}
    var close: @MainActor () -> Void = {}
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: content.symbol)
                .foregroundStyle(LintelBrand.secondaryText)
                .accessibilityHidden(true)
            Text(verbatim: content.text)
                .font(textSize.font(.callout, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if content.canUndo {
                Button(action: undo) {
                    Text(verbatim: ActionStrings.buttonUndo)
                        .font(textSize.font(.callout, weight: .semibold))
                        .frame(minWidth: 24, minHeight: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ActionLinkStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8 * textSize.scale)
        .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(LintelBrand.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .onExitCommand(perform: close)
        // Said once, as it appears: it is gone before VoiceOver would reach it.
        .onAppear {
            let spoken = content.canUndo ? ActionStrings.holdAnnounce(content.text) : content.text
            AccessibilityNotification.Announcement(spoken).post()
        }
    }
}
