import AppKit
import SwiftUI

/// Settings → General → Text Size. macOS has no Dynamic Type, so this scales the panel's text styles. Hosts pass
/// it down with `.lintelTextSize(_:)`; views read it from the environment value `lintelTextSize`.
public nonisolated enum TextSize: String, CaseIterable, Identifiable, Sendable {
    case small = "s"
    case medium = "m"
    case large = "l"
    case extraLarge = "xl"

    public var id: String { rawValue }

    public static let `default` = TextSize.medium

    public init(setting: String?) {
        self = setting.flatMap(TextSize.init(rawValue:)) ?? .default
    }

    public var title: LocalizedStringResource {
        switch self {
        case .small: LocalizedStringResource("S", comment: "Text size option: small")
        case .medium: LocalizedStringResource("M", comment: "Text size option: medium")
        case .large: LocalizedStringResource("L", comment: "Text size option: large")
        case .extraLarge: LocalizedStringResource("XL", comment: "Text size option: extra large")
        }
    }

    public var accessibilityName: LocalizedStringResource {
        switch self {
        case .small: LocalizedStringResource("Small", comment: "Text size option, spoken")
        case .medium: LocalizedStringResource("Medium", comment: "Text size option, spoken")
        case .large: LocalizedStringResource("Large", comment: "Text size option, spoken")
        case .extraLarge: LocalizedStringResource("Extra Large", comment: "Text size option, spoken")
        }
    }

    /// Factor applied to every text style and to the row metrics.
    public var scale: CGFloat {
        switch self {
        case .small: 0.9
        case .medium: 1
        case .large: 1.15
        case .extraLarge: 1.3
        }
    }

    public var dynamicTypeSize: DynamicTypeSize {
        switch self {
        case .small: .medium
        case .medium: .large
        case .large: .xLarge
        case .extraLarge: .xxLarge
        }
    }

    /// A system text style scaled for this size: still the system font and the style's weight, never a
    /// fixed point size.
    @MainActor public func font(_ style: NSFont.TextStyle, weight: NSFont.Weight? = nil) -> Font {
        let base = NSFont.preferredFont(forTextStyle: style)
        var font = base.withSize(base.pointSize * scale)
        if let weight {
            font = NSFont.systemFont(ofSize: font.pointSize, weight: weight)
        }
        return Font(font)
    }

    /// The size in points of a named style at this text size: the system style it is built on, times the style's
    /// ratio, times `scale`, rounded.
    @MainActor public func pointSize(_ style: LintelTextStyle) -> CGFloat {
        let base = NSFont.preferredFont(forTextStyle: style.baseStyle)
        return (base.pointSize * style.ratio * scale).rounded()
    }

    /// A named style of the type scale, in the system font.
    @MainActor public func lintelFont(_ style: LintelTextStyle) -> Font {
        Font(NSFont.systemFont(ofSize: pointSize(style), weight: style.weight))
    }

    /// The title above a Settings pane in the main window.
    @MainActor public var paneTitleFont: Font { lintelFont(.screenTitle) }

    @MainActor public func nsFont(_ style: NSFont.TextStyle) -> NSFont {
        let base = NSFont.preferredFont(forTextStyle: style)
        return base.withSize(base.pointSize * scale)
    }
}

/// The named styles of the type scale (LIN-144, design tokens `typography`). Each one is a system text style and a
/// ratio, so it keeps the system font; `TextSize.lintelFont(_:)` draws it. Line height stays the system's.
public nonisolated enum LintelTextStyle: CaseIterable, Sendable {
    case screenTitle
    case columnTitle
    case contentHeading
    case sectionTitle
    case noteBody
    case body
    case bodyMedium
    case bodyStrong
    /// The second line of text (`secondary` in the design tokens). Not named after it: the source scan for system
    /// greys reads `.secondary` as the system colour.
    case supporting
    case supportingStrong
    case caption
    /// An explanation under a label or a row (`settingsExplanation()`, decision D1 of LIN-147).
    case explanation

    /// Points at Medium.
    public var size: CGFloat {
        switch self {
        case .screenTitle: 25
        case .columnTitle: 17
        case .contentHeading: 16
        case .sectionTitle, .noteBody: 14
        case .body, .bodyMedium, .bodyStrong: 13
        case .supporting, .supportingStrong: 12
        case .caption, .explanation: 11
        }
    }

    public var weight: NSFont.Weight {
        switch self {
        case .screenTitle, .columnTitle, .contentHeading, .sectionTitle, .bodyStrong, .supportingStrong, .caption:
            .semibold
        case .bodyMedium: .medium
        case .noteBody, .body, .supporting, .explanation: .regular
        }
    }

    var baseStyle: NSFont.TextStyle {
        switch self {
        case .screenTitle: .title1
        case .columnTitle: .title2
        case .contentHeading: .title3
        case .sectionTitle, .noteBody, .body, .bodyMedium, .bodyStrong: .body
        case .supporting, .supportingStrong: .callout
        case .caption, .explanation: .subheadline
        }
    }

    /// `size` over the points macOS gives `baseStyle`.
    var ratio: CGFloat {
        let systemSize: CGFloat =
            switch baseStyle {
            case .title1: 22
            case .title2: 17
            case .title3: 15
            case .callout: 12
            case .subheadline: 11
            default: 13
            }
        return size / systemSize
    }
}
