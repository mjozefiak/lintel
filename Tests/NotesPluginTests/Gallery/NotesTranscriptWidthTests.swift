#if DEBUG
import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// A narrow transcript puts who and when above the words, so the words keep a readable width (LIN-144). The pictures
/// are of the real Notes section; the words are solid blocks, so their left edge and width can be read off them.
@MainActor
@Suite(.serialized)
struct NotesTranscriptWidthTests {
    nonisolated private static let longName = "Aleksandra Wiśniewska-Kowalczyk"

    @Test(
        "the words get 150 pt × text size, every row in one layout, and no time breaks",
        arguments: [TextSize.medium, .large, .extraLarge], [CGFloat(880), 1180])
    func readableWords(textSize: TextSize, window: CGFloat) async throws {
        for speakers in [2, 6] {
            for name in ["Ola", Self.longName] {
                for fullWindow in [false, true] {
                    let picture = try await TranscriptPicture.make(
                        textSize: textSize, window: window, speakers: speakers, firstName: name, fullWindow: fullWindow)
                    let label = "\(speakers) speakers, \(name), full window \(fullWindow)"
                    try #require(!picture.words.isEmpty, "\(label): no words")
                    let widest = picture.words.map(\.width).max() ?? 0
                    #expect(widest >= 150 * textSize.scale - picture.block, "\(label): words \(widest) pt wide")
                    let lefts = picture.words.map(\.minX)
                    #expect((lefts.max() ?? 0) - (lefts.min() ?? 0) <= 1.5, "\(label): words start at \(Set(lefts))")
                    try #require(!picture.times.isEmpty, "\(label): no times")
                    let narrowest = picture.times.map(\.width).min() ?? 0
                    #expect(narrowest >= 2.5 * picture.digit, "\(label): a time is \(narrowest) pt wide")
                }
            }
        }
    }

    @Test("M, an 880 pt window and a short name keep the name beside the words")
    func sideBySideStays() async throws {
        let picture = try await TranscriptPicture.make(
            textSize: .medium, window: 880, speakers: 2, firstName: "Ola", fullWindow: false)
        // The column of names and the time are left of the words.
        #expect((picture.words.first?.minX ?? 0) - picture.textStart > 100)
    }

    @Test("a long transcript, which scrolls, takes the same layout as a short one at every width")
    func scrollBarDoesNotSwitchTheLayout() async throws {
        var stacked: [Bool] = []
        for window in stride(from: CGFloat(880), through: 1060, by: 20) {
            var starts: [CGFloat] = []
            for blocks in [1, 24] {
                let picture = try await TranscriptPicture.make(
                    textSize: .medium, window: window, speakers: 2, firstName: Self.longName, fullWindow: false,
                    blocks: blocks)
                starts.append((picture.words.first?.minX ?? 0) - picture.textStart)
            }
            #expect(abs(starts[0] - starts[1]) <= 1.5, "window \(window): \(starts)")
            stacked.append(starts[1] < 40)
        }
        // Stacked, then side by side, once.
        #expect(stacked.first == true && stacked.last == false, "\(stacked)")
        #expect(zip(stacked, stacked.dropFirst()).filter { $0 != $1 }.count == 1, "\(stacked)")
    }

    @Test("a name suggestion stands under the words in both layouts", arguments: [CGFloat(880), 1180])
    func suggestionUnderTheWords(window: CGFloat) async throws {
        let textSize = TextSize.extraLarge
        let picture = try await TranscriptPicture.make(
            textSize: textSize, window: window, speakers: 2, firstName: Self.longName, fullWindow: false,
            suggests: true)
        let yes = try #require(picture.buttons.first, "no Yes button")
        let font = NSFont.systemFont(ofSize: textSize.pointSize(.body))
        let question = ("Marek?" as NSString).size(withAttributes: [.font: font]).width
        let words = try #require(picture.words.first).minX
        // Beside the name it stays where it was, under the time chip; above the words it starts where they do.
        let chip = try #require(picture.times.first).minX - 6
        let stacked = words - picture.textStart < 40
        #expect(stacked == (window == 880), "words at \(words)")
        let start = yes.minX - 8 - question
        #expect(abs(start - (stacked ? words : chip)) <= 3, "Yes at \(yes.minX), words at \(words), time at \(chip)")
    }
}

/// What the picture of one section shows of its transcript, in points.
@MainActor private struct TranscriptPicture {
    /// The solid lines of words, top to bottom.
    var words: [CGRect] = []
    /// The times' digits.
    var times: [CGRect] = []
    /// Filled buttons (Yes on a suggestion).
    var buttons: [CGRect] = []
    /// Where the text of the preview or of the note starts.
    var textStart: CGFloat = 0
    var block: CGFloat = 0
    var digit: CGFloat = 0

    static func make(
        textSize: TextSize, window: CGFloat, speakers: Int, firstName: String, fullWindow: Bool, blocks: Int = 6,
        suggests: Bool = false
    ) async throws -> TranscriptPicture {
        let key = Fixtures.key("meetings", "orchard")
        let summary = Fixtures.summary("meetings", "orchard", secondsAgo: 60, title: "Orchard")
        let source = ScriptedNoteSource("meetings", items: [summary])
        var people = (1...speakers).map { NoteSpeaker(id: "\($0)", name: $0 == 1 ? firstName : "Ola \($0)") }
        if suggests {
            people[1].nameStatus = .suggested
            people[1].suggestion = "Marek"
        }
        let words = String(repeating: "█", count: 60)
        source.contents[key] = NoteContent(
            summary: summary,
            layers: [
                NoteLayer(
                    id: "transcript", author: .stt,
                    markdown: Array(repeating: words, count: blocks).joined(separator: "\n\n"),
                    provenance: (0..<blocks).map {
                        NoteBlockProvenance(
                            blockIndex: $0, speakerID: "\(($0 + (suggests ? 1 : 0)) % speakers + 1)",
                            startMs: $0 * 1000, segmentRef: "\($0)")
                    }, version: "1")
            ], speakers: people)
        let model = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: SourceBox([source])), pasteboard: RecordingPasteboard()))
        model.animationsDisabled = true
        await model.refresh()
        let id = NoteItemID.live(key)
        model.select(row: id)
        let document: NoteDocumentModel
        if fullWindow {
            model.open(id)
            await model.loadContent(id)
            document = try #require(model.currentDocument)
        } else {
            model.selectPreviewTab(.transcript)
            await model.loadPreview(id)
            document = try #require(model.previewDocument)
        }
        document.selectLayer("transcript")
        if suggests {
            document.answerSpeakerSuggestion = { _, _, _ in }
            document.canEditSpeakers = true
        }
        // The list's section is the window without the sidebar; the full window has no sidebar.
        let width = fullWindow ? window : (window - sidebarWidth * textSize.scale).rounded(.down)
        let state = GalleryState(
            id: "transcript", summary: "", presentation: .window(width: width, height: 800), variants: []
        ) {
            AnyView(NotesSectionView(model: model).background(LintelBrand.windowBackground))
        }
        let bitmap = try await GalleryRenderer.render(
            state, GalleryVariant(appearance: .light, textSize: textSize, language: "en"))
        let left = fullWindow ? 0 : model.paneWidth(.explorer, textScale: textSize.scale) + 2
        let font = NSFont.systemFont(ofSize: textSize.pointSize(.body))
        var picture = TranscriptPicture()
        picture.block = ("█" as NSString).size(withAttributes: [.font: font]).width + 1
        picture.digit = textSize.nsFont(.footnote).pointSize * 0.6
        // The preview's margin.
        let margin = NotePreviewView.sideMargin(width: width - left, compact: false, textScale: textSize.scale)
        picture.textStart = left + margin * textSize.scale
        let pixels = Pixels(bitmap, from: left)
        // Ink: dark and grey. The accent: green and blue well over red.
        picture.buttons = pixels.boxes(minimumRun: 14, minimumHeight: 9) { r, g, b in g > r + 40 && b > r + 30 }
        picture.words = pixels.boxes(minimumRun: 10, minimumHeight: 9) { r, g, b in r < 110 && g < 110 && b < 110 }
            .filter { line in !picture.buttons.contains { $0.intersects(line) } }
        picture.times = pixels.lines { r, g, b in g > r + 30 && b > r + 20 }
            .filter { line in !picture.buttons.contains { $0.intersects(line) } }
            // Not the full window's bar over the text, which has the accent too.
            .filter { $0.minY > (picture.words.first?.minY ?? 0) - 40 }
        return picture
    }
}

/// The shell's sidebar at Medium (`MainSidebar.width`); NotesPlugin does not see the shell.
private let sidebarWidth: CGFloat = 220

private struct Pixels {
    let bitmap: NSBitmapImageRep
    let left: CGFloat

    init(_ bitmap: NSBitmapImageRep, from left: CGFloat) {
        self.bitmap = bitmap
        self.left = left
    }

    private var scale: CGFloat { CGFloat(bitmap.pixelsWide) / bitmap.size.width }

    /// The runs of matching pixels of one pixel row, left of `left` left out.
    private func runs(_ y: Int, gap: Int, _ matches: (Int, Int, Int) -> Bool) -> [Range<Int>] {
        guard let data = bitmap.bitmapData else { return [] }
        let row = data + y * bitmap.bytesPerRow
        let step = bitmap.bitsPerPixel / 8
        var result: [Range<Int>] = []
        for x in Int(left * scale)..<bitmap.pixelsWide {
            let pixel = row + x * step
            guard matches(Int(pixel[0]), Int(pixel[1]), Int(pixel[2])) else { continue }
            if let last = result.last, x - last.upperBound <= gap {
                result[result.count - 1] = last.lowerBound..<(x + 1)
            } else {
                result.append(x..<(x + 1))
            }
        }
        return result
    }

    /// Solid areas: runs at least `minimumRun` points long on at least `minimumHeight` points of rows in a row. A
    /// letter's strokes are never both.
    func boxes(minimumRun: CGFloat, minimumHeight: CGFloat, _ matches: (Int, Int, Int) -> Bool) -> [CGRect] {
        stacked(
            (0..<bitmap.pixelsHigh).map { y in
                runs(y, gap: 2, matches).filter { CGFloat($0.count) >= minimumRun * scale }
            }
        ).filter { $0.height >= minimumHeight }
    }

    /// Lines of text: what matches, with the letters of one word joined.
    func lines(_ matches: (Int, Int, Int) -> Bool) -> [CGRect] {
        stacked((0..<bitmap.pixelsHigh).map { runs($0, gap: Int(8 * scale), matches) }).filter { $0.height >= 4 }
    }

    /// Runs of neighbouring rows that overlap, as one box.
    private func stacked(_ rows: [[Range<Int>]]) -> [CGRect] {
        var open: [(x: Range<Int>, top: Int, bottom: Int)] = []
        var done: [(x: Range<Int>, top: Int, bottom: Int)] = []
        for (y, runs) in rows.enumerated() {
            for run in runs {
                if let index = open.firstIndex(where: { $0.bottom >= y - 1 && $0.x.overlaps(run) }) {
                    let box = open[index]
                    open[index] = (
                        min(box.x.lowerBound, run.lowerBound)..<max(box.x.upperBound, run.upperBound), box.top, y
                    )
                } else {
                    open.append((run, y, y))
                }
            }
            done += open.filter { $0.bottom < y - 1 }
            open.removeAll { $0.bottom < y - 1 }
        }
        return (done + open).sorted { $0.top < $1.top }.map {
            CGRect(
                x: CGFloat($0.x.lowerBound) / scale, y: CGFloat($0.top) / scale, width: CGFloat($0.x.count) / scale,
                height: CGFloat($0.bottom - $0.top + 1) / scale)
        }
    }
}
#endif
