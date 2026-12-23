import AppKit
import Foundation
import SwiftUI
import Testing

@testable import LintelUI

/// The capsule buttons of LIN-144: one shape, one height that grows with the text size, one dimming rule.
@MainActor @Suite("Button shape")
struct ButtonShapeTests {
    private static let styleFiles = [
        "CapsuleButton.swift", "PrimaryButtonStyle.swift", "SecondaryButtonStyles.swift",
        "PlainAndCircleButtonStyles.swift",
    ]

    @Test func noRoundedRectangleIsBackInAButton() throws {
        let components = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/LintelUI/Components")
        var shapes = 0
        for file in Self.styleFiles {
            let text = try String(contentsOf: components.appending(path: file), encoding: .utf8)
            #expect(!text.contains("RoundedRectangle"), "\(file)")
            #expect(!text.contains("cornerRadius"), "\(file)")
            // The default capsule is continuous and leaves stray lines off screen: `LintelButtonMetrics.capsule`.
            #expect(!text.contains("Capsule()"), "\(file)")
            shapes +=
                text.components(separatedBy: "LintelButtonMetrics.capsule").count
                + text.components(separatedBy: "Circle()").count - 2
        }
        #expect(shapes > 0, "the scan read the wrong files")
    }

    @Test func theMeasuresGrowWithTheTextSize() {
        #expect(TextSize.allCases.map(LintelButtonMetrics.height) == [25, 28, 32, 36])
        #expect(TextSize.allCases.map(LintelButtonMetrics.horizontalPadding) == [14, 16, 18, 21])
    }

    @Test func oneDimmingRule() {
        func opacity(_ enabled: Bool, _ pressed: Bool, _ hovered: Bool, _ value: Double = 1) -> Double {
            LintelButtonMetrics.opacity(isEnabled: enabled, isPressed: pressed, isHovered: hovered, hovered: value)
        }
        #expect(opacity(true, false, false, 0.9) == 1)
        #expect(opacity(true, false, true, 0.9) == 0.9)
        #expect(opacity(true, false, true) == 1)
        #expect(opacity(true, true, true, 0.9) == 0.8)
        #expect(opacity(false, true, true, 0.9) == 0.45)
    }

    private func size(_ view: some View, _ textSize: TextSize) -> CGSize {
        let hosting = NSHostingView(rootView: view.environment(\.lintelTextSize, textSize).fixedSize())
        return hosting.fittingSize
    }

    @Test func everyCapsuleStyleIsTheSameHeightAndPadding() {
        for textSize in TextSize.allCases {
            let button = Button {
            } label: {
                Color.clear.frame(width: 40, height: 8)
            }
            let sizes = [
                size(button.buttonStyle(LintelPrimaryButtonStyle()), textSize),
                size(button.buttonStyle(LintelSecondaryButtonStyle()), textSize),
                size(button.buttonStyle(LintelDestructiveButtonStyle()), textSize),
                size(button.buttonStyle(LintelDestructiveProminentButtonStyle()), textSize),
                size(button.buttonStyle(LintelPlainButtonStyle()), textSize),
            ]
            let expected = CGSize(
                width: 40 + 2 * LintelButtonMetrics.horizontalPadding(textSize),
                height: LintelButtonMetrics.height(textSize))
            #expect(sizes.allSatisfy { $0 == expected }, "\(textSize): \(sizes), expected \(expected)")
        }
    }

    @Test func theRoundButtonIsASquareOfTheSameHeight() {
        for textSize in TextSize.allCases {
            let button = Button {
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(LintelCircleButtonStyle(accessibilityLabel: Text(verbatim: "Add")))
            let side = LintelButtonMetrics.height(textSize)
            #expect(size(button, textSize) == CGSize(width: side, height: side), "\(textSize)")
        }
    }

    @Test func aLabelThatNearlyFitsGivesUpSidePaddingBeforeItBreaks() {
        for textSize in TextSize.allCases {
            let button = Button {
            } label: {
                Text(verbatim: "Otwórz").fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(LintelSecondaryButtonStyle())
            let oneLine = size(button, textSize)
            // Narrower than the full padding needs, wider than the label with the least padding.
            let width = oneLine.width - 2 * LintelButtonMetrics.horizontalPadding(textSize) + 2 * LintelSpacing.s + 1
            let hosting = NSHostingController(rootView: button.environment(\.lintelTextSize, textSize))
            let squeezed = hosting.sizeThatFits(in: CGSize(width: width, height: 1000))
            #expect(squeezed.height == oneLine.height, "\(textSize): \(squeezed) in \(width), one line is \(oneLine)")
            #expect(squeezed.width <= width, "\(textSize): \(squeezed) in \(width)")
        }
    }

    @Test func aLongLabelGrowsTheCapsuleInsteadOfBeingCut() {
        let button = Button("Otwórz szkic wiadomości i sprawdź wszystkie załączniki przed wysłaniem") {}
            .buttonStyle(LintelSecondaryButtonStyle())
        let hosting = NSHostingView(rootView: button.frame(width: 200).fixedSize(horizontal: false, vertical: true))
        #expect(hosting.fittingSize.height > 2 * LintelButtonMetrics.height(.medium) - 8)
    }
}
