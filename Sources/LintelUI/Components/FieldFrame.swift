import SwiftUI

/// The box of a field in a window of Lintel's: a card with a hairline, the accent with a tint ring while it has the
/// keyboard, the error colour with a ring after a problem. The field inside is plain (`.textFieldStyle(.plain)`).
public struct LintelFieldFrame: ViewModifier {
    private let focused: Bool
    private let failed: Bool
    private let minHeight: CGFloat

    public init(focused: Bool, failed: Bool = false, minHeight: CGFloat = 28) {
        self.focused = focused
        self.failed = failed
        self.minHeight = minHeight
    }

    public func body(content: Content) -> some View {
        content
            .padding(.horizontal, LintelSpacing.s)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(LintelBrand.card, in: RoundedRectangle(cornerRadius: LintelRadius.field))
            .overlay {
                RoundedRectangle(cornerRadius: LintelRadius.field)
                    .strokeBorder(
                        failed ? LintelBrand.statusError : focused ? LintelBrand.accent : LintelBrand.hairline,
                        lineWidth: failed || focused ? 1.5 : 1)
            }
            .background {
                if failed || focused {
                    RoundedRectangle(cornerRadius: LintelRadius.field + 2)
                        .fill(failed ? LintelBrand.statusError.opacity(0.15) : LintelBrand.windowSelectionTint)
                        .padding(-2)
                }
            }
    }
}

extension View {
    public func lintelFieldFrame(focused: Bool, failed: Bool = false, minHeight: CGFloat = 28) -> some View {
        modifier(LintelFieldFrame(focused: focused, failed: failed, minHeight: minHeight))
    }
}
