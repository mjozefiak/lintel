import AppKit
import Testing

@testable import LintelUI

/// The type scale of LIN-144: the named styles at S, M, L and XL, built on the system's text styles.
@MainActor @Suite("Type scale")
struct TypeScaleTests {
    /// Points at S (0.9), M (1), L (1.15) and XL (1.3).
    private static let expected: [(style: LintelTextStyle, points: [CGFloat], weight: NSFont.Weight)] = [
        (.screenTitle, [23, 25, 29, 33], .semibold),
        (.columnTitle, [15, 17, 20, 22], .semibold),
        (.contentHeading, [14, 16, 18, 21], .semibold),
        (.sectionTitle, [13, 14, 16, 18], .semibold),
        (.noteBody, [13, 14, 16, 18], .regular),
        (.body, [12, 13, 15, 17], .regular),
        (.bodyMedium, [12, 13, 15, 17], .medium),
        (.bodyStrong, [12, 13, 15, 17], .semibold),
        (.supporting, [11, 12, 14, 16], .regular),
        (.supportingStrong, [11, 12, 14, 16], .semibold),
        (.caption, [10, 11, 13, 14], .semibold),
        (.explanation, [10, 11, 13, 14], .regular),
    ]

    @Test func everyStyleHasItsSizeAtEveryTextSize() {
        #expect(Self.expected.map(\.style) == LintelTextStyle.allCases)
        for row in Self.expected {
            let points = TextSize.allCases.map { $0.pointSize(row.style) }
            #expect(points == row.points, "\(row.style)")
            #expect(row.style.size == points[1], "\(row.style) at M")
            #expect(row.style.weight == row.weight, "\(row.style)")
        }
    }

    /// The ratios divide by the points macOS gives each system style; a system that changes them shows up here.
    @Test func theBaseStylesHaveThePointsTheRatiosAssume() {
        for style in LintelTextStyle.allCases {
            let base = NSFont.preferredFont(forTextStyle: style.baseStyle)
            #expect(abs(base.pointSize * style.ratio - style.size) < 0.001, "\(style)")
        }
    }
}
