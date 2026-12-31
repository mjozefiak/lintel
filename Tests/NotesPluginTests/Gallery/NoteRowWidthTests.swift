#if DEBUG
import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// A row of the list in a column that is narrow for its text size (LIN-144): no word of a title breaks. The rows are
/// drawn as the list lays them out with scroll bars that are always shown, the worst case.
@MainActor
@Suite(.serialized)
struct NoteRowWidthTests {
    struct Column: Sendable, CustomTestStringConvertible {
        let width: CGFloat
        let textSize: TextSize
        var testDescription: String { "\(width) pt, \(textSize.rawValue)" }
    }

    /// The smallest list of every text size, the default at Medium, the largest default at Extra Large, and the
    /// stacked list of a window tiled to about 310 pt.
    private nonisolated static let columns =
        TextSize.allCases.map {
            Column(width: NotesPaneLayout.minimumWidth(.explorer, textScale: $0.scale), textSize: $0)
        } + [
            Column(width: 237.5, textSize: .medium), Column(width: 250, textSize: .extraLarge),
            Column(width: 254, textSize: .medium), Column(width: 254, textSize: .extraLarge),
        ]
    private nonisolated static let words = ["Podsumowanie", "Dyktowanie", "Przerwane", "Customer", "Spotkanie"]
    /// A 12-hour clock (its widest time is "10:00 AM") and a 24-hour one ("09:00").
    private nonisolated static let locales = [Locale(identifier: "en_US"), Locale(identifier: "pl_PL")]

    @Test(arguments: columns, words)
    func noWordBreaks(column: Column, word: String) async throws {
        for locale in Self.locales {
            // A row whose title is one short line is as tall as this one only if the word stays on one line too.
            let oneLine = try await Self.rowHeight(title: "Ab", in: column, locale: locale)
            let height = try await Self.rowHeight(title: word, in: column, locale: locale)
            #expect(
                height == oneLine,
                "\(word) breaks (\(locale.identifier)): the row is \(height) pt tall, one line is \(oneLine)")
        }
    }

    struct TimedNote: Sendable, CustomTestStringConvertible {
        let locale: Locale
        let id: NoteKey
        let time: String
        var testDescription: String { time }
    }

    /// Two digits of the hour, the widest times of each clock.
    private nonisolated static let timedNotes = [
        TimedNote(locale: locales[0], id: NotesQAFixtures.summaryID, time: "10:00\u{202F}AM"),
        TimedNote(locale: locales[0], id: NotesQAFixtures.failedID, time: "12:00\u{202F}PM"),
        TimedNote(locale: locales[1], id: NotesQAFixtures.summaryID, time: "10:00"),
    ]

    /// The default list and the first width at which the time is beside the title, at every text size: there the
    /// title has the least room.
    @Test(arguments: TextSize.allCases, timedNotes)
    func noWordBreaksBesideTheWidestTime(textSize: TextSize, note: TimedNote) async throws {
        let model = galleryModel(NotesExplorerGalleryCase(locale: note.locale))
        await model.refresh()
        let row = try #require(model.row(for: .live(note.id)))
        #expect(ExplorerRowText(presentation: model.presentation).time(row.summary) == note.time)

        let beside = NoteListView.narrowWidth(textSize: textSize, presentation: model.presentation)
        for width in [NotesPaneLayout.defaultWidth(.explorer, textScale: textSize.scale), beside] {
            let column = Column(width: width, textSize: textSize)
            let oneLine = try await Self.rowHeight(title: "Ab", in: column, locale: note.locale, note: note.id)
            for word in Self.words {
                let height = try await Self.rowHeight(title: word, in: column, locale: note.locale, note: note.id)
                #expect(height == oneLine, "\(word) breaks at \(width) pt beside \(note.time)")
            }
        }
    }

    @Test("with a 24-hour clock the default list at Small keeps the time beside the title")
    func theDefaultSmallListKeepsTheTimeBesideTheTitle() {
        let presentation = galleryModel(NotesExplorerGalleryCase(locale: Self.locales[1])).presentation
        let width = NotesPaneLayout.defaultWidth(.explorer, textScale: TextSize.small.scale)
        #expect(width >= NoteListView.narrowWidth(textSize: .small, presentation: presentation))
    }

    /// The list just under and just over 230 pt × the text size, 213 pt at least (more by what the widest time of a
    /// 12-hour clock takes over "22:00"). The time stands at the right of the title's line, or starts the meta line,
    /// never both and never neither.
    @Test(arguments: TextSize.allCases, locales)
    func theTimeMovesBelowTheThreshold(textSize: TextSize, locale: Locale) async throws {
        let font = NSFont.monospacedDigitSystemFont(ofSize: textSize.pointSize(.supporting), weight: .regular)
        func drawn(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
        let widest = max(drawn("10:00\u{202F}AM"), drawn("12:00\u{202F}PM"))
        let limit = max(230 * textSize.scale, 213) + (locale.identifier == "en_US" ? widest - drawn("22:00") : 0)
        // One width for the whole list: it comes from the clock, never from the times of the rows.
        let presentation = galleryModel(NotesExplorerGalleryCase(locale: locale)).presentation
        #expect(abs(NoteListView.narrowWidth(textSize: textSize, presentation: presentation) - limit) < 0.01)
        let narrow = try await Self.selectedRow(width: (limit - 2).rounded(.down), textSize: textSize, locale: locale)
        let wide = try await Self.selectedRow(width: (limit + 2).rounded(.up), textSize: textSize, locale: locale)

        #expect(!narrow.hasInkAtTheRightOfTheTitle, "the time stands beside the title under the threshold")
        #expect(wide.hasInkAtTheRightOfTheTitle, "the time left the title's line over the threshold")
        // The meta line is longer by the time and its dot, and only by them.
        let added = drawn("\(narrow.time) · ")
        #expect(
            abs((narrow.metaEnd - wide.metaEnd) - added) <= 5,
            "the meta line ends at \(narrow.metaEnd) and \(wide.metaEnd); the time takes \(added)")
    }

    @Test("VoiceOver hears the time once and the state, whatever the layout")
    func theLabelIsTheSameInBothLayouts() async throws {
        let model = galleryModel(
            NotesExplorerGalleryCase(collection: .meetings, selected: NotesQAFixtures.interruptedID))
        await model.refresh()
        let row = try #require(model.row(for: .live(NotesQAFixtures.interruptedID)))
        let text = ExplorerRowText(presentation: model.presentation)
        let label = NoteRowView.spokenLabel(row, model: model)
        #expect(label.components(separatedBy: text.time(row.summary)).count == 2, "\(label)")
        let state = try #require(text.state(row.badge).text)
        #expect(label.contains(state), "\(label)")

        // One label, and it is built without the layout: the row's visible lines differ, what is spoken does not.
        var root = URL(filePath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let source = try String(
            contentsOf: root.appending(path: "Sources/NotesPlugin/UI/Explorer/NoteRowView.swift"), encoding: .utf8)
        #expect(source.components(separatedBy: ".accessibilityLabel(Text").count == 2)
        #expect(source.contains(".accessibilityLabel(Text(verbatim: Self.spokenLabel(row, model: model)))"))
    }

    @Test("a selected row is written in ink, a found word too; the other rows keep their colours")
    func aSelectedRowIsWrittenInInk() {
        #expect(NoteRowView.detailColor(isSelected: true) == LintelBrand.ink)
        #expect(NoteRowView.detailColor(isSelected: false) == LintelBrand.secondaryText)
        for level in [NoteStateLevel.quiet, .active, .attention, .error] {
            #expect(NoteRowView.stateColor(level, isSelected: true) == LintelBrand.ink)
        }
        #expect(NoteRowView.stateColor(.attention, isSelected: false) == LintelBrand.statusAttention)
        #expect(NoteRowView.stateColor(.error, isSelected: false) == LintelBrand.statusError)
        for (isSelected, color) in [(true, LintelBrand.ink), (false, LintelBrand.accentText)] {
            let text = HighlightedSnippet.make("postpone the pricing page", query: "pricing", isSelected: isSelected)
            #expect(text.runs.compactMap(\.foregroundColor) == [color])
        }
    }

    // MARK: Reading the picture

    private struct SelectedRow {
        /// Ink in the last 40 pt × scale of the title's line: the time beside it.
        var hasInkAtTheRightOfTheTitle: Bool
        /// Where the meta line ends, in points from the left of the list.
        var metaEnd: CGFloat
        var time: String
    }

    /// The list `width` points wide with a dictation selected, its title and meta line short.
    private static func selectedRow(width: CGFloat, textSize: TextSize, locale: Locale) async throws -> SelectedRow {
        let model = galleryModel(
            NotesExplorerGalleryCase(
                collection: .dictations, selected: NotesQAFixtures.dictationID, title: "Ab", locale: locale))
        await model.refresh()
        model.select(row: .live(NotesQAFixtures.dictationID))
        let row = try #require(model.row(for: .live(NotesQAFixtures.dictationID)))
        let time = ExplorerRowText(presentation: model.presentation).time(row.summary)
        let state = GalleryState(id: "list", summary: "test only", presentation: .window(width: width, height: 400)) {
            AnyView(NoteListView(model: model, width: width))
        }
        let variant = GalleryVariant(appearance: .light, textSize: textSize, language: "en")
        let bitmap = try await GalleryRenderer.render(state, variant)

        let colors = try PictureColors(bitmap)
        let pixelsPerPoint = colors.scale
        func pixel(_ points: CGFloat) -> Int { Int((points * pixelsPerPoint).rounded()) }
        func rgb(_ x: Int, _ y: Int) -> [Int] { colors.rgb(x, y) ?? [0, 0, 0] }
        func differ(_ a: [Int], _ b: [Int], _ by: Int) -> Bool { zip(a, b).contains { abs($0 - $1) > by } }
        // Just inside the selected row's left edge: left of the ring, the headings and the search field.
        let edge = pixel(8 * textSize.scale)
        let background = rgb(1, 1)
        let top = try #require((0..<bitmap.pixelsHigh).first { differ(rgb(edge, $0), background, 6) })
        // Well inside the rounded corner, whose edge is a mix of the two colours.
        let inside = top + pixel(8)
        let tint = rgb(edge, inside)
        let bottom = try #require((inside..<bitmap.pixelsHigh).first { differ(rgb(edge, $0), tint, 6) })
        func isInk(_ x: Int, _ y: Int) -> Bool { differ(rgb(x, y), tint, 60) && differ(rgb(x, y), background, 60) }
        let right = width - 6 * textSize.scale
        let titleLine = top..<(top + pixel(18 * textSize.scale))
        let hasTime = (pixel(right - 40 * textSize.scale)..<pixel(right - 8 * textSize.scale)).contains { x in
            titleLine.contains { isInk(x, $0) }
        }
        let metaLine = (top + (bottom - top) * 55 / 100)..<bottom
        let last = (pixel(40 * textSize.scale)..<pixel(right - 8 * textSize.scale)).last { x in
            metaLine.contains { isInk(x, $0) }
        }
        return SelectedRow(
            hasInkAtTheRightOfTheTitle: hasTime, metaEnd: CGFloat(try #require(last)) / pixelsPerPoint, time: time)
    }

    private static func rowHeight(
        title: String, in column: Column, locale: Locale, note: NoteKey = NotesQAFixtures.meetingID
    ) async throws -> CGFloat {
        let model = galleryModel(NotesExplorerGalleryCase(selected: note, title: title, locale: locale))
        await model.refresh()
        let row = try #require(model.row(for: .live(note)))
        let scroller = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
        let state = GalleryState(
            id: "row", summary: "test only", presentation: .window(width: column.width - scroller)
        ) {
            let limit = NoteListView.narrowWidth(textSize: column.textSize, presentation: model.presentation)
            return AnyView(
                NoteRowView(model: model, row: row)
                    .environment(\.explorerListNarrow, column.width < limit))
        }
        let variant = GalleryVariant(appearance: .light, textSize: column.textSize, language: "en")
        return try await GalleryRenderer.render(state, variant).size.height
    }
}
#endif
