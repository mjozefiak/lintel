#if DEBUG
import AppKit
import Foundation
import LintelUI
import Testing

@testable import NotesPlugin

/// Beside the list the preview's header has little room: no word of the title or of Open and Copy breaks, and the
/// buttons stay inside the window (LIN-144, the wider capsule buttons made them break mid-word). The test process
/// has no string catalog, so it draws "Open" and "Copy"; the gallery draws the longer Polish ones.
@MainActor
@Suite(.serialized)
struct NotesPreviewHeaderTests {
    /// The width the section gets: the smallest window at Extra Large, and windows a tiling window manager makes
    /// 600 pt (the sidebar is a rail) and 720 pt wide at Medium.
    struct Window: Sendable, CustomTestStringConvertible {
        let section: CGFloat
        let textSize: TextSize
        var testDescription: String { "\(Int(section)) pt, \(textSize.rawValue)" }
    }

    private nonisolated static let windows = [
        Window(section: 594, textSize: .extraLarge), Window(section: 544, textSize: .medium),
        Window(section: 500, textSize: .medium),
    ]
    private nonisolated static let titles = [
        "Orchard weekly sync", "Podsumowanie kwartalne",
        "Podsumowanie kwartalne zespołu produktowego i plan na następny rok",
    ]

    @Test(arguments: windows, titles)
    func noWordBreaks(window: Window, title: String) async throws {
        let picture = try await Self.picture(title: title, width: window.section, textSize: window.textSize)
        let scale = window.textSize.scale
        let buttons = picture.buttons
        let line = LintelButtonMetrics.height(window.textSize)
        try #require(buttons.count == 2, "\(buttons)")
        #expect(buttons.allSatisfy { abs($0.height - line) <= 2 }, "\(buttons), one line is \(line)")
        #expect(buttons.allSatisfy { $0.maxX <= window.section - 8 }, "\(buttons)")

        // What the title gets, from the picture: the preview without its margins, less the buttons when they share
        // its row (under the title they start at its left edge).
        var room = window.section - picture.previewLeft - 2 * 24 * scale
        if buttons[0].minX >= picture.previewLeft + 40 * scale {
            room -= buttons[1].maxX - buttons[0].minX + 2 * 8 * scale
        }
        let font = NSFont.systemFont(
            ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize * scale, weight: .semibold)
        for word in title.split(separator: " ") {
            let needed = (String(word) as NSString).size(withAttributes: [.font: font]).width
            #expect(needed <= room, "\(word) needs \(needed) pt, the title gets \(room)")
        }
    }

    @Test(
        "the buttons go under the title just below the threshold and share its row just above it",
        arguments: [TextSize.medium, .extraLarge])
    func threshold(textSize: TextSize) async throws {
        let limit = NotePreviewView.headerRowMinimumWidth * textSize.scale
        for (width, under) in [(limit - 2, true), (limit + 2, false)] {
            // The longest title: beside it the buttons are pressed hardest.
            let picture = try await Self.picture(
                title: Self.titles[2], width: width.rounded(), textSize: textSize, previewOnly: true)
            let first = try #require(picture.buttons.first)
            // Under the title they start at its left edge; in its row they end at the right margin.
            #expect((first.minX < 40 * textSize.scale) == under, "\(width): \(picture.buttons)")
            let line = LintelButtonMetrics.height(textSize)
            #expect(picture.buttons.allSatisfy { abs($0.height - line) <= 2 }, "\(width): \(picture.buttons)")
        }
    }

    // MARK: Reading the picture

    private static func picture(
        title: String, width: CGFloat, textSize: TextSize, previewOnly: Bool = false
    ) async throws -> (buttons: [CGRect], previewLeft: CGFloat) {
        // The note is read before the first layout: the renderer takes two equal pictures for a settled one, and on a
        // busy machine those can both be the loading state.
        let model = galleryModel(NotesExplorerGallery.headerCase(title: title))
        await model.refresh()
        let id = NoteItemID.live(NotesQAFixtures.meetingID)
        model.select(row: id)
        await model.loadPreview(id)
        let state = NotesExplorerGallery.headerState(
            title: title, width: width, textSize: textSize, previewOnly: previewOnly, model: model)
        let variant = GalleryVariant(appearance: .light, textSize: textSize, language: "en")
        let bitmap = try await GalleryRenderer.render(state, variant)
        let divider = previewOnly ? 0 : try #require(dividerX(bitmap), "no divider beside the list")
        return (capsules(bitmap, from: divider), previewOnly ? 0 : divider + 1)
    }

    /// The hairline between the list and the preview, read above the first text.
    private static func dividerX(_ bitmap: NSBitmapImageRep) -> CGFloat? {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let y = Int(4 * scale)
        let background = rgb(bitmap, Int(140 * scale), y)
        return (Int(150 * scale)..<Int(320 * scale)).first { rgb(bitmap, $0, y) != background }
            .map { CGFloat($0) / scale }
    }

    /// The white capsules of the header, in points: the only pure white right of `left` above the text.
    private static func capsules(_ bitmap: NSBitmapImageRep, from left: CGFloat) -> [CGRect] {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        var boxes: [CGRect] = []
        for y in 0..<Int(200 * scale) {
            for x in Int(left * scale)..<bitmap.pixelsWide where rgb(bitmap, x, y) == [255, 255, 255] {
                let pixel = CGRect(x: x, y: y, width: 1, height: 1)
                let near = boxes.indices.filter { boxes[$0].insetBy(dx: -4, dy: -4).intersects(pixel) }
                if let first = near.first {
                    boxes[first] = near.dropFirst().reduce(boxes[first].union(pixel)) { $0.union(boxes[$1]) }
                    for index in near.dropFirst().reversed() { boxes.remove(at: index) }
                } else {
                    boxes.append(pixel)
                }
            }
        }
        return boxes.filter { $0.width > 20 * scale }
            .map { CGRect(x: $0.minX / scale, y: $0.minY / scale, width: $0.width / scale, height: $0.height / scale) }
            .sorted { $0.minX < $1.minX }
    }

    private static func rgb(_ bitmap: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return [] }
        return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
    }
}
#endif
