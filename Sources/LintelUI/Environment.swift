import SwiftUI

extension EnvironmentValues {
    /// The app's text size (`app.textSize`), set by every host through `.lintelTextSize(_:)`.
    @Entry public var lintelTextSize: TextSize = .default

    /// How much of the window's title strip lies above a section of the main window, set by the shell. 0 where there
    /// is none (a gallery scene, another window).
    @Entry public var lintelTitleStrip: CGFloat = 0

    /// How much of the top of a section lies in the window's title bar, set by the shell. A drag handle stays below
    /// it, and so does anything with its own fill or that scrolls, or a press there would move the window.
    @Entry public var lintelTitleBarOverlap: CGFloat = 0
}

/// Draws a background or a line up to the top of the window: it reaches into the title strip, and nothing moves.
private struct UnderTitleStrip: ViewModifier {
    @Environment(\.lintelTitleStrip) private var strip

    func body(content: Content) -> some View { content.padding(.top, -strip) }
}

extension View {
    /// For a background or a line at the top of a section only, never for content or a control: the strip is above
    /// the section.
    public func lintelUnderTitleStrip() -> some View { modifier(UnderTitleStrip()) }

    /// The window colour behind a column at the top of a section. It takes no hits: a fill that does, lying under the
    /// title bar, keeps a press there for itself and for what is on it, so neither would the empty space drag the
    /// window nor a button on it be pressed.
    public func lintelColumnFill() -> some View {
        background { LintelBrand.windowBackground.ignoresSafeArea().allowsHitTesting(false) }
    }

    /// Sets the text size for everything below: the `lintelTextSize` environment value, which views read their
    /// sizes through, and the matching `dynamicTypeSize`, so the system text styles follow too.
    public func lintelTextSize(_ size: TextSize) -> some View {
        environment(\.lintelTextSize, size).dynamicTypeSize(size.dynamicTypeSize)
    }
}

/// The app's text size (`app.textSize`) for windows a plugin opens itself (the meeting window), which no shell
/// host wraps. `LintelApp` sets it once at start to a closure over its observed setting; a plugin window reads it
/// through `LintelTextSizeScope`, so a change applies at once.
@MainActor public enum AppTextSize {
    public static var current: () -> TextSize = { .default }
}

/// A host's root view that reads the text size while SwiftUI renders it, so a size read from an `@Observable`
/// setting (`AppSettings.textSize`) is tracked and the content follows a change at once.
public struct LintelTextSizeScope<Content: View>: View {
    private let size: () -> TextSize
    private let content: Content

    public init(size: @escaping () -> TextSize, @ViewBuilder content: () -> Content) {
        self.size = size
        self.content = content()
    }

    public var body: some View {
        content.lintelTextSize(size())
    }
}
