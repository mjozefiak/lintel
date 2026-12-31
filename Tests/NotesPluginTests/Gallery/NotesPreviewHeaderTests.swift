#if DEBUG
import AppKit
import Foundation
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// Beside the list the preview's header has little room: no word of the title or of Open and Copy breaks, and the
/// buttons stay inside the window (LIN-144, the wider capsule buttons made them break mid-word). The test process
/// has no string catalog, so it draws "Open" and "Copy"; the gallery draws the longer Polish ones.
@MainActor
@Suite(.serialized)
struct NotesPreviewHeaderTests {
    /// The width the section gets: an 880 pt window at Extra Large, and windows a tiling window manager makes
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
        let shared = buttons[0].minX >= picture.previewLeft + 40 * scale
        // A narrow preview (the buttons under the title) has smaller margins and a smaller title.
        let width = window.section - picture.previewLeft
        let small = NotePreviewView.hasSmallTitle(width: width, compact: false, textScale: scale)
        var room = width - 2 * NotePreviewView.sideMargin(width: width, compact: false, textScale: scale) * scale
        if shared { room -= buttons[1].maxX - buttons[0].minX + (small ? 1 : 2) * 8 * scale }
        let style: LintelTextStyle = small ? .columnTitle : .screenTitle
        let font = NSFont.systemFont(ofSize: window.textSize.pointSize(style), weight: style.weight)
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

    /// The preview of an 880 pt window at Medium is 421 pt: an ordinary meeting title stands on one line there,
    /// beside the buttons. The test draws "Open" and "Copy", which leave 20 pt more than the Polish words.
    @Test(arguments: ["Spotkanie 25 gru o 19:00", "Spotkanie 30 paź o 23:59 i 1"])
    func anOrdinaryTitleIsOneLineInTheSmallestWindow(title: String) async throws {
        let picture = try await Self.picture(title: title, width: 421, textSize: .medium, previewOnly: true)
        let buttons = try #require(picture.buttons.first)
        // Beside the title, not under it.
        #expect(buttons.minX > 200, "\(picture.buttons)")
        // The tabs, the second thing left of the buttons, stand where a title of one word leaves them.
        let short = try await Self.picture(title: "Sync", width: 421, textSize: .medium, previewOnly: true)
        let tabs = try #require(short.lines(buttons.minX - 4).dropFirst().first)
        let second = try #require(picture.lines(buttons.minX - 4).dropFirst().first)
        #expect(abs(second.lowerBound - tabs.lowerBound) <= 2, "a second line of the title: \(second), tabs \(tabs)")
    }

    /// The widths the window leaves the preview: 421 pt at its smallest at Medium, and at 1180 pt 721, 676 and 643.
    @Test(
        "the title and margins are the smaller ones in an 880 pt window and not in a 1180 pt one",
        arguments: [
            (TextSize.medium, 421.0, true), (.medium, 721, false), (.large, 676, false), (.extraLarge, 643, false),
        ])
    func smallTitle(textSize: TextSize, width: CGFloat, small: Bool) {
        let scale = textSize.scale
        #expect(NotePreviewView.hasSmallTitle(width: width, compact: false, textScale: scale) == small)
        #expect(
            NotePreviewView.sideMargin(width: width, compact: false, textScale: scale)
                == (small ? LintelSpacing.xl : LintelSpacing.xxl))
    }

    @Test("a narrow section draws the title in the column title's size, so a long word fits beside its margins")
    func compactTitle() async throws {
        let variant = GalleryVariant(appearance: .light, textSize: .extraLarge, language: "en")
        let scenario = NotesExplorerGalleryCase(
            selected: NotesQAFixtures.meetingID, compact: true, title: "Podsumowanie")
        let model = galleryModel(scenario)
        await model.refresh()
        let id = NoteItemID.live(NotesQAFixtures.meetingID)
        model.select(row: id)
        await model.loadPreview(id)
        let state = GalleryState(
            id: "compact-title", summary: "test only", presentation: .window(width: 254, height: 400),
            variants: [variant]
        ) {
            AnyView(NotePreviewView(model: model, compact: true))
        }
        let bitmap = try await GalleryRenderer.render(state, variant)
        // The first line of ink is the title: its capitals and descenders are about its point size.
        let line = try #require(Self.firstLine(PictureColors(bitmap)))
        let size = TextSize.extraLarge.pointSize(.columnTitle)
        #expect(line >= size * 0.6 && line <= size * 0.9, "the title's line is \(line) pt, the size \(size)")
    }

    // MARK: Reading the picture

    /// The height of the first line of ink, in points.
    private static func firstLine(_ colors: PictureColors) -> CGFloat? {
        let background = colors.rgb(0, 0)
        func inked(_ y: Int) -> Bool { (0..<colors.width).contains { colors.rgb($0, y) != background } }
        guard let top = (0..<colors.height).first(where: inked),
            let bottom = (top..<colors.height).first(where: { !inked($0) })
        else { return nil }
        return CGFloat(bottom - top) / colors.scale
    }

    private struct Picture {
        let buttons: [CGRect]
        let previewLeft: CGFloat
        /// The rows with ink left of `right`, from the top, in points.
        let lines: (_ right: CGFloat) -> [ClosedRange<CGFloat>]
    }

    private static func inkedLines(_ colors: PictureColors, from left: Int, to right: Int) -> [ClosedRange<CGFloat>] {
        let background = colors.rgb(left, 0)
        var lines: [ClosedRange<Int>] = []
        for y in 0..<colors.height where (left..<right).contains(where: { colors.rgb($0, y) != background }) {
            // A dot above a letter is part of its line.
            if let last = lines.last, y - last.upperBound <= 3 {
                lines[lines.count - 1] = last.lowerBound...y
            } else {
                lines.append(y...y)
            }
        }
        return lines.map { CGFloat($0.lowerBound) / colors.scale...CGFloat($0.upperBound) / colors.scale }
    }

    private static func picture(
        title: String, width: CGFloat, textSize: TextSize, previewOnly: Bool = false
    ) async throws -> Picture {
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
        let colors = try PictureColors(bitmap)
        let divider = previewOnly ? 0 : try #require(dividerX(colors), "no divider beside the list")
        let left = previewOnly ? 0 : divider + 1
        return Picture(
            buttons: capsules(colors, from: divider), previewLeft: left,
            lines: { inkedLines(colors, from: Int(left * colors.scale), to: Int($0 * colors.scale)) })
    }

    /// The hairline between the list and the preview, read above the first text.
    private static func dividerX(_ colors: PictureColors) -> CGFloat? {
        let scale = colors.scale
        let y = Int(4 * scale)
        let background = colors.rgb(Int(140 * scale), y)
        return (Int(150 * scale)..<Int(320 * scale)).first { colors.rgb($0, y) != background }
            .map { CGFloat($0) / scale }
    }

    /// The white capsules of the header, in points: the only pure white right of `left` above the text.
    private static func capsules(_ colors: PictureColors, from left: CGFloat) -> [CGRect] {
        let scale = colors.scale
        var boxes: [CGRect] = []
        for y in 0..<Int(200 * scale) {
            for x in Int(left * scale)..<colors.width where colors.rgb(x, y) == [255, 255, 255] {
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
}
#endif
