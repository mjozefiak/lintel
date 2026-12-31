import AppKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import LintelUI

/// Spike F of LIN-147 step 1a: the row styles and the fonts of the settings form do not reach a sheet or a popover
/// opened from one of its rows, so their content looks as it did before, to the pixel, and no modifier has to reset
/// anything there. At XL too: at Medium a font of the form and the system's are both 13 pt.
@MainActor @Suite("Settings row styles and sheets", .serialized)
struct SettingsSheetStyleTests {
    enum Presentation: CaseIterable {
        case sheet
        case popover
    }

    /// What the sheet or popover hangs on: a row of its own, or a control of a labelled row (a "Manage…" button).
    enum Anchor: CaseIterable {
        case row
        case control
    }

    private enum Presenter {
        /// No settings form anywhere: the look before this step.
        case plain
        case settingsForm
        /// The row styles written into the content itself: what a leak would look like.
        case stylesInTheContent
        /// The rows' font written into the content itself.
        case fontInTheContent
    }

    private struct Rows: View {
        var body: some View {
            VStack(alignment: .leading) {
                // Names no font of its own.
                Text(verbatim: "Plain text")
                LabeledContent {
                    Text(verbatim: "Value")
                } label: {
                    Text(verbatim: "Label")
                }
                Toggle(isOn: .constant(true)) { Text(verbatim: "Switch") }
            }
            .padding()
            .frame(width: 280, height: 140, alignment: .topLeading)
        }
    }

    private struct Root: View {
        let presentation: Presentation
        let presenter: Presenter
        let anchor: Anchor
        let textSize: TextSize

        var body: some View {
            form.environment(\.lintelTextSize, textSize)
        }

        @ViewBuilder private var form: some View {
            switch presenter {
            case .plain, .stylesInTheContent, .fontInTheContent:
                VStack { row }
            case .settingsForm:
                Form {
                    Section { row }
                }
                .formStyle(LintelFormStyle())
            }
        }

        @ViewBuilder private var row: some View {
            switch anchor {
            case .row:
                presenting(Text(verbatim: "Row"))
            case .control:
                LabeledContent {
                    presenting(Text(verbatim: "Manage"))
                } label: {
                    Text(verbatim: "Row")
                }
            }
        }

        @ViewBuilder private func presenting(_ view: Text) -> some View {
            switch presentation {
            case .sheet:
                view.sheet(isPresented: .constant(true)) { content }
            case .popover:
                view.popover(isPresented: .constant(true)) { content }
            }
        }

        @ViewBuilder private var content: some View {
            switch presenter {
            case .stylesInTheContent:
                Rows()
                    .labeledContentStyle(SettingsLabeledContentStyle())
                    .toggleStyle(SettingsToggleStyle())
            case .fontInTheContent:
                Rows().font(textSize.lintelFont(.body))
            case .plain, .settingsForm:
                Rows()
            }
        }
    }

    /// The pixels of the sheet's or popover's own window, once two pictures in a row are the same.
    private func picture(
        _ presentation: Presentation, _ presenter: Presenter, _ anchor: Anchor, _ textSize: TextSize
    ) async throws -> Data {
        _ = NSApplication.shared
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 420, height: 320), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.alphaValue = 0
        window.contentView = NSHostingView(
            rootView: Root(presentation: presentation, presenter: presenter, anchor: anchor, textSize: textSize))
        window.show()
        var presented: NSWindow?
        defer {
            if let presented, presented.sheetParent != nil { window.endSheet(presented) }
            presented?.close()
            window.contentView = nil
            window.close()
        }
        await pollUntil("the \(presentation) to be shown", guard: .seconds(20)) {
            presented = window.attachedSheet ?? window.childWindows?.first
            return presented?.contentView != nil
        }
        let view = try #require(presented?.contentView)
        var previous: Data?
        var same = 0
        var latest = Data()
        await pollUntil("the \(presentation) to settle", guard: .seconds(20), every: .milliseconds(50)) {
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let bytes = bitmap.bitmapData else { return false }
            latest = Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
            same = latest == previous ? same + 1 : 0
            previous = latest
            return same >= 3
        }
        return latest
    }

    @Test(arguments: Presentation.allCases, Anchor.allCases)
    func theFormReachesNeitherASheetNorAPopover(_ presentation: Presentation, _ anchor: Anchor) async throws {
        for textSize in [TextSize.medium, .extraLarge] {
            let before = try await picture(presentation, .plain, anchor, textSize)
            let fromTheForm = try await picture(presentation, .settingsForm, anchor, textSize)
            let styled = try await picture(presentation, .stylesInTheContent, anchor, textSize)
            #expect(styled != before, "the picture cannot tell the styles apart, so it cannot see a leak")
            if textSize == .extraLarge {
                let larger = try await picture(presentation, .fontInTheContent, anchor, textSize)
                #expect(larger != before, "the picture cannot tell the fonts apart, so it cannot see a leak")
            }
            #expect(fromTheForm == before, "\(textSize)")
        }
    }
}
