import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The Notes section over one meeting with a long transcript and one action card, in a window off the screen. Where
/// the quoted row is comes from the picture of the window, as the person sees it: the accessibility tree keeps old
/// frames for the rows of a lazy list.
@MainActor
private final class JumpRig {
    static let note = ActionCards.note
    /// The row that is taller than the lists of the smaller windows, unless a test puts it elsewhere.
    static let tallRow = 9
    static let rowCount = 24

    /// The transcript of the QA pictures: short turns, a long fourth one, then more of the same.
    private static let turns = [
        "Hi Ada, this is Tom, let's talk about the new shop website.",
        "Hi Tom, I will email you a summary of the offer with three price options.",
        "Great, I will prepare the homepage mock-up by Friday.",
        "Good, the mock-up is yours, I will file a ticket for the basket fixes in the shop. I will put an offer "
            + "review with Tom in my calendar next Tuesday at ten in the morning.",
        "I would like more product photos on the homepage and less text.",
        "Agreed, we keep the colours as they are now, because customers know them.",
        "The menu on the phone should be simpler, it is hard to tap today.",
        "You are right, we will simplify it in the next stage of the work.",
        "I would show customer reviews lower, under the list of recommended things.",
        "Yes, that is a good place, the footer can stay as it is today.",
    ]

    private static func words(_ index: Int, tall: Int) -> String {
        if index == tall {
            return "Turn \(index + 1). " + Array(repeating: turns[3], count: 12).joined(separator: " ")
        }
        return index < 8 ? turns[index] : "Turn \(index + 1). " + turns[index % turns.count]
    }

    private let tall: Int

    let model: NotesWorkspaceModel
    private let textSize = Sizing()
    private let window: OffScreenWindow
    private let host: NSHostingView<AnyView>

    /// The section's size in a main window of this size: the sidebar grows with the text.
    static func section(_ window: NSSize, _ textSize: TextSize) -> NSSize {
        NSSize(width: window.width - 220 * textSize.scale, height: window.height)
    }

    init(
        window windowSize: NSSize, textSize: TextSize, rows rowCount: Int = JumpRig.rowCount,
        tall: Int = JumpRig.tallRow
    ) async throws {
        self.tall = tall
        _ = NSApplication.shared
        let summaries = [
            Fixtures.summary("meetings", "one", secondsAgo: 60, title: "Meeting 25 Dec at 23:40"),
            Fixtures.summary("meetings", "two", secondsAgo: 3_600, title: "Another meeting"),
        ]
        let source = ScriptedNoteSource("meetings", items: summaries)
        let provenance = (0..<rowCount).map { index in
            NoteBlockProvenance(
                blockIndex: index, speakerID: index.isMultiple(of: 2) ? "1" : "2", startMs: index * 5_000,
                segmentRef: "\(index)")
        }
        source.contents = Dictionary(
            uniqueKeysWithValues: summaries.map { summary in
                (
                    summary.id,
                    NoteContent(
                        summary: summary,
                        layers: [
                            NoteLayer(id: "notes", author: .agent, markdown: "Ship it.", version: "1"),
                            NoteLayer(
                                id: "transcript", author: .stt,
                                markdown: (0..<rowCount).map { Self.words($0, tall: tall) }.joined(separator: "\n\n"),
                                provenance: provenance, version: "1"),
                        ],
                        speakers: [
                            NoteSpeaker(id: "1", name: "Mówca 1"), NoteSpeaker(id: "2", name: "Ja"),
                        ])
                )
            })
        let actions = ScriptedActionSource()
        actions.put([ActionCards.mail()], for: Self.note)
        model = NotesWorkspaceModel(
            environment: .init(
                library: NoteLibrary(box: SourceBox([source])), pasteboard: RecordingPasteboard(),
                now: { Date(timeIntervalSince1970: 1_700_003_700) }, actionSources: { [actions] }))
        model.animationsDisabled = true
        await model.refresh()
        model.select(row: .live(Self.note))
        await model.loadPreview(.live(Self.note))

        self.textSize.value = textSize
        let size = Self.section(windowSize, textSize)
        host = NSHostingView(rootView: AnyView(SizedNotes(model: model, textSize: self.textSize)))
        // Borderless: AppKit moves a titled window back onto a screen.
        window = OffScreenWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // As in the app: the window keeps its size, whatever its content would like to be.
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        window.show()
        try #require(host.frame.size == size, "the window has to keep its size, not \(host.frame.size)")
        let listed = await pollUntil("the meeting's actions") { model.actions.loadedNote == Self.note }
        try #require(listed)
        await settle()
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    // MARK: What the person does

    func openActionsTab() async {
        model.actions.selectTab(true)
        await settle()
    }

    func openNotesTab() async {
        model.actions.selectTab(false)
        model.selectPreviewTab(.notes)
        await settle()
    }

    func openTranscriptTab() async {
        model.actions.selectTab(false)
        model.selectPreviewTab(.transcript)
        await settle()
    }

    /// "Open" of the preview, with the motion of the running app. The shell's sidebar goes with it, so the section
    /// gets the whole window, and the comments slide in beside the text.
    func openFullWindow(_ windowSize: NSSize) async {
        let document = model.previewDocument
        let quoted = document?.highlightedBlock != nil
        let before = document?.scrollRequest?.serial ?? 0
        model.animationsDisabled = false
        model.open(.live(Self.note))
        window.setContentSize(windowSize)
        guard quoted else {
            // Nothing is looked for: longer than the comments slide in.
            await settle(turns: 60)
            return
        }
        // The list says when it has ended: how long the window takes depends on how busy this Mac is.
        _ = await pollUntil("the full window to end on the sentence") {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            return (document?.openedRequest?.serial ?? 0) > before
        }
        await settle()
    }

    /// The "Show in Transcript" button of the card: the handler the Actions tab of the preview gives it.
    func pressShowInTranscript(row: Int) {
        model.actions.handlers(showTranscript: { [model] in model.showPreviewTranscript(at: $0) })
            .card(ActionCards.key("mail"))
            .showInTranscript(
                ActionQuote(text: Self.words(row, tall: tall), startMs: row * 5_000, segmentRef: "\(row)"))
    }

    /// Views catch up with the models, without a turn of the run loop.
    func layOut() {
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
    }

    /// The person turns the wheel and the list goes to the top or the bottom of the text.
    func userScrolls(toTop: Bool) async throws {
        let scroll = try #require(transcript)
        let bottom = (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        scrollList(to: toTop ? 0 : bottom)
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        await settle()
    }

    func resize(window windowSize: NSSize, textSize: TextSize) async {
        self.textSize.value = textSize
        let size = Self.section(windowSize, textSize)
        window.setContentSize(size)
        await settle()
        #expect(host.frame.size == size)
    }

    /// Turns of the run loop and layout passes until the list stops moving.
    func settle(turns: Int = 15) async {
        var last: [CGFloat] = []
        var same = 0
        _ = await pollUntil("the transcript to stop moving") {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let height = transcript?.documentView?.frame.height ?? 0
            let now = [offset, height]
            same = now == last ? same + 1 : 0
            last = now
            return same >= turns
        }
    }

    /// The places of the list over a hundred turns of the run loop with nobody doing anything.
    func placesWhileIdle() async -> Set<CGFloat> {
        var places: Set<CGFloat> = []
        var turns = 0
        _ = await pollUntil("a hundred turns of the run loop") {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            places.insert(offset)
            turns += 1
            return turns >= 100
        }
        return places
    }

    /// Picks a note in the list, as a click does, and waits for its preview.
    func select(_ note: NoteKey) async {
        model.select(row: .live(note))
        await model.loadPreview(.live(note))
        await settle()
    }

    // MARK: What is on screen

    /// The scrolling list of the preview: the one furthest to the right, or in a stacked section the lower one. In the
    /// full window the one furthest to the left: the comments stand at its right.
    var transcript: NSScrollView? {
        if model.isFullWindow {
            return Self.scrolls(in: host).min {
                $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX
            }
        }
        return Self.scrolls(in: host).max {
            let (first, second) = ($0.convert($0.bounds, to: nil), $1.convert($1.bounds, to: nil))
            return first.maxX == second.maxX ? first.maxY > second.maxY : first.maxX < second.maxX
        }
    }

    private static func scrolls(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap(scrolls)
    }

    var offset: CGFloat { transcript?.contentView.bounds.minY ?? 0 }
    var highlighted: Int? { model.previewDocument?.highlightedBlock }

    func takeHighlightAway() async {
        model.previewDocument?.clearHighlight()
        await settle()
    }

    private func scrollList(to y: CGFloat) {
        guard let scroll = transcript else { return }
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func picture() -> NSBitmapImageRep? {
        layOut()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private struct Band {
        var top: CGFloat
        var bottom: CGFloat
        var list: CGFloat
    }

    /// What the highlight of the shown row covers of the list at each of these offsets, in points from the list's
    /// top; `nil` where none of it is in the list. It takes the highlight away to find it: the difference between the
    /// picture with it and the one without.
    private func highlightBands(at offsets: [CGFloat]) async -> [Band?] {
        var tinted: [NSBitmapImageRep?] = []
        for y in offsets {
            scrollList(to: y)
            await settle()
            tinted.append(picture())
        }
        model.previewDocument?.clearHighlight()
        var bands: [Band?] = []
        for (y, before) in zip(offsets, tinted) {
            scrollList(to: y)
            await settle()
            bands.append(band(between: before, and: picture()))
        }
        return bands
    }

    private func band(between tinted: NSBitmapImageRep?, and plain: NSBitmapImageRep?) -> Band? {
        guard let clip = transcript?.contentView, let tinted, let plain, let first = tinted.bitmapData,
            let second = plain.bitmapData
        else { return nil }
        let list = clip.convert(clip.bounds, to: host)
        let scale = CGFloat(tinted.pixelsWide) / host.bounds.width
        let pixel = tinted.bitsPerPixel / 8
        let left = max(0, Int((list.minX * scale).rounded(.up)))
        let right = min(tinted.pixelsWide, Int((list.maxX * scale).rounded(.down)))
        // The hosting view is flipped: its y grows downwards, as the picture's rows do.
        let top = max(0, Int((list.minY * scale).rounded()))
        let bottom = min(tinted.pixelsHigh, Int((list.maxY * scale).rounded()))
        let changed = (top..<bottom).filter { y in
            // Most lines of the picture are the same; only the others are counted pixel by pixel.
            let line = y * tinted.bytesPerRow + left * pixel
            if memcmp(first + line, second + line, (right - left) * pixel) == 0 { return false }
            var different = 0
            for x in left..<right {
                let at = y * tinted.bytesPerRow + x * pixel
                if memcmp(first + at, second + at, pixel) != 0 { different += 1 }
            }
            return different > (right - left) / 4
        }
        guard let from = changed.first, let to = changed.last else { return nil }
        return Band(
            top: CGFloat(from - top) / scale, bottom: CGFloat(to + 1 - top) / scale,
            list: CGFloat(bottom - top) / scale)
    }

    /// The whole row is on screen; a row taller than the list shows its beginning at the top. The highlight is taken
    /// away by looking, so ask once for each press.
    func expectShows(_ row: Int, _ note: String = "", sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(highlighted == row, "\(note) row \(row + 1) is not highlighted", sourceLocation: sourceLocation)
        let at = offset
        // A highlight that touches an edge of the list is whole or cut: a few points further tell which.
        let bands = await highlightBands(at: [at, at - 6, at + 6])
        guard let band = bands[0] else {
            Issue.record("\(note) row \(row + 1) is not in the list, offset \(at)", sourceLocation: sourceLocation)
            return
        }
        let place = "\(note) row \(row + 1) covers \(band.top)…\(band.bottom) of \(band.list), offset \(at)"
        let beginningShows = band.top > 1 || (bands[1]?.top ?? 0) >= 4
        #expect(beginningShows, "\(place): its beginning is above the list", sourceLocation: sourceLocation)
        if band.bottom < band.list - 1 { return }
        let endShows = bands[2].map { $0.bottom <= band.list - 4 } == true
        // Only a row taller than the list may be cut at the bottom, and then it begins at the top.
        let tallFromTheTop = row == tall && band.top < 36 * textSize.value.scale
        #expect(endShows || tallFromTheTop, "\(place): it is cut at the bottom", sourceLocation: sourceLocation)
    }
}

@MainActor @Observable
private final class Sizing {
    var value = TextSize.medium
}

private struct SizedNotes: View {
    let model: NotesWorkspaceModel
    let textSize: Sizing

    var body: some View {
        NotesSectionView(model: model)
            .environment(\.lintelTextSize, textSize.value)
            .environment(\.notesAnimationsDisabled, true)
            .background(LintelBrand.windowBackground)
    }
}

/// "Show in Transcript" brings the quoted row on screen (LIN-144).
@MainActor
@Suite("Notes: Show in Transcript scrolls to the quoted row (LIN-144)", .timeLimit(.minutes(2)))
struct NotesTranscriptJumpTests {
    private nonisolated static let small = NSSize(width: 880, height: 560)
    private nonisolated static let large = NSSize(width: 1_180, height: 760)
    private nonisolated static let wide = NSSize(width: 1_100, height: 640)
    private nonisolated static let stackedSize = NSSize(width: 600, height: 760)
    private static let rows = [0, 3, 9, 23]

    @Test(
        "from the Actions tab, with the transcript not shown yet",
        arguments: [small, large], [TextSize.medium, .extraLarge])
    func firstEntry(size: NSSize, textSize: TextSize) async throws {
        for row in Self.rows {
            let rig = try await JumpRig(window: size, textSize: textSize)
            defer { rig.close() }
            await rig.openActionsTab()
            rig.pressShowInTranscript(row: row)
            await rig.settle()
            await rig.expectShows(row)
        }
    }

    @Test("the QA case: the fourth turn of a short transcript, Extra Large in 880 × 560", arguments: [12, 14])
    func shortTranscript(rows: Int) async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge, rows: rows)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: 3)
        await rig.settle()
        await rig.expectShows(3)
    }

    @Test(
        "back to a transcript that was shown before, and with the transcript already on screen",
        arguments: [true, false], [TextSize.medium, .extraLarge])
    func shownBefore(leavesTheTab: Bool, textSize: TextSize) async throws {
        let rig = try await JumpRig(window: Self.small, textSize: textSize)
        defer { rig.close() }
        await rig.openTranscriptTab()
        for row in [3, 23, 0, 9] {
            if leavesTheTab { await rig.openActionsTab() }
            rig.pressShowInTranscript(row: row)
            await rig.settle()
            await rig.expectShows(row)
        }
    }

    @Test("a stacked section, where the whole preview scrolls", arguments: [3, 9, 23])
    func stacked(row: Int) async throws {
        let rig = try await JumpRig(window: Self.stackedSize, textSize: .extraLarge)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: row)
        await rig.settle()
        await rig.expectShows(row)
    }

    @Test(
        "the full window opens on the sentence the preview showed, with the comments sliding in beside it",
        arguments: [small, wide], [TextSize.medium, .extraLarge])
    func fullWindow(size: NSSize, textSize: TextSize) async throws {
        for row in Self.rows {
            let rig = try await JumpRig(window: size, textSize: textSize)
            defer { rig.close() }
            await rig.openActionsTab()
            rig.pressShowInTranscript(row: row)
            await rig.settle()
            await rig.openFullWindow(size)
            try #require(rig.model.inspectorVisible && rig.model.inspectorFits, "the comments are not beside the text")
            await rig.expectShows(row, "full window")
        }
    }

    @Test("the full window, far into a long meeting", arguments: [60, 61, 150, 199], [true, false])
    func fullWindowFar(row: Int, isTall: Bool) async throws {
        // A row higher than the list, or one like the others.
        let rig = try await JumpRig(
            window: Self.small, textSize: .extraLarge, rows: 200, tall: isTall ? row : JumpRig.tallRow)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: row)
        await rig.settle()
        await rig.openFullWindow(Self.small)
        await rig.expectShows(row, "full window")
    }

    @Test("once the person has scrolled in the full window, nothing brings the list back", arguments: [23, 60, 150])
    func fullWindowUserScrolled(row: Int) async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge, rows: row == 23 ? 24 : 200)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: row)
        await rig.settle()
        await rig.openFullWindow(Self.small)
        #expect(rig.offset > 0)
        try await rig.userScrolls(toTop: true)
        for (size, textSize) in Self.changes {
            await rig.resize(window: size, textSize: textSize)
            #expect(rig.offset == 0, "\(size), \(textSize): \(rig.offset)")
        }
    }

    @Test("the full window of a note with nothing quoted opens at its beginning")
    func fullWindowWithoutQuote() async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge)
        defer { rig.close() }
        await rig.openTranscriptTab()
        await rig.openFullWindow(Self.small)
        #expect(rig.offset == 0)
    }

    @Test("a second quote right after the first ends on the second", arguments: [[3, 23], [23, 3], [9, 3]])
    func secondQuote(rows: [Int]) async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: rows[0])
        rig.layOut()
        rig.pressShowInTranscript(row: rows[1])
        await rig.settle()
        await rig.expectShows(rows[1])
    }

    @Test(
        "once the person has scrolled, a new window or text size does not bring the list back to the quote",
        arguments: [3, 9, 23])
    func userScrolled(row: Int) async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: row)
        await rig.settle()
        // Away from the quote: the top for the later rows, the bottom for the first ones.
        let toTop = row > 5
        try await rig.userScrolls(toTop: toTop)
        for (size, textSize) in [(Self.large, TextSize.extraLarge), (Self.large, .medium), (Self.small, .extraLarge)] {
            await rig.resize(window: size, textSize: textSize)
            if toTop {
                #expect(rig.offset == 0, "\(size), \(textSize): \(rig.offset)")
            } else {
                #expect(rig.offset > 300, "\(size), \(textSize): \(rig.offset)")
            }
        }
        // Asked for again, it is shown again.
        rig.pressShowInTranscript(row: row)
        await rig.settle()
        await rig.expectShows(row, "asked again")
    }

    @Test("after the last row, or one higher than the list, nothing moves the list", arguments: [9, 23])
    func noLoop(row: Int) async throws {
        for size in [Self.small, Self.stackedSize] {
            let rig = try await JumpRig(window: size, textSize: .extraLarge)
            defer { rig.close() }
            await rig.openActionsTab()
            rig.pressShowInTranscript(row: row)
            await rig.settle()
            let places = await rig.placesWhileIdle()
            #expect(places.count == 1, "\(size): \(places)")
        }
    }

    /// Sizes the person can go through after they have scrolled: the window, then the text, then both.
    private static let changes: [(NSSize, TextSize)] = [
        (large, .extraLarge), (large, .medium), (small, .medium), (small, .extraLarge),
    ]

    /// Rows are drawn at once up to the sixty-first (index 60); from the next on the list is only brought near.
    @Test("either side of the sixtieth row, and far into a long meeting", arguments: [59, 60, 61, 79, 199])
    func longMeeting(row: Int) async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge, rows: 200)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: row)
        await rig.settle()
        await rig.expectShows(row)
        try await rig.userScrolls(toTop: true)
        for (size, textSize) in Self.changes {
            await rig.resize(window: size, textSize: textSize)
            #expect(rig.offset == 0, "\(size), \(textSize): \(rig.offset)")
        }
    }

    @Test("a row higher than the list, far into the meeting, shows its beginning and then stays where it is left")
    func farTallRow() async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge, rows: 200, tall: 79)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: 79)
        await rig.settle()
        await rig.expectShows(79)
        try await rig.userScrolls(toTop: true)
        for (size, textSize) in Self.changes {
            await rig.resize(window: size, textSize: textSize)
            #expect(rig.offset == 0, "\(size), \(textSize): \(rig.offset)")
        }
    }

    @Test("a second quote from across the sixtieth row", arguments: [[3, 150], [150, 3], [60, 61], [61, 60]])
    func acrossTheBoundary(rows: [Int]) async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge, rows: 200)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: rows[0])
        await rig.settle()
        rig.pressShowInTranscript(row: rows[1])
        await rig.settle()
        await rig.expectShows(rows[1])
    }

    @Test("the list stays where it is when the highlight goes", arguments: [3, 60, 150])
    func highlightGoes(row: Int) async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge, rows: 200)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: row)
        await rig.settle()
        let shown = rig.offset
        await rig.takeHighlightAway()
        #expect(rig.offset == shown, "\(shown) -> \(rig.offset)")
    }

    @Test("a quote shown once is not shown again after another tab or another note")
    func oldRequest() async throws {
        let rig = try await JumpRig(window: Self.small, textSize: .extraLarge)
        defer { rig.close() }
        await rig.openActionsTab()
        rig.pressShowInTranscript(row: 23)
        await rig.settle()
        #expect(rig.offset > 0)
        await rig.openActionsTab()
        await rig.openTranscriptTab()
        #expect(rig.offset == 0, "back on the tab: \(rig.offset)")
        rig.pressShowInTranscript(row: 23)
        await rig.settle()
        await rig.openNotesTab()
        await rig.openTranscriptTab()
        #expect(rig.offset == 0, "back from the notes: \(rig.offset)")
        rig.pressShowInTranscript(row: 23)
        await rig.settle()
        await rig.select(ActionCards.other)
        await rig.openTranscriptTab()
        #expect(rig.offset == 0, "the other note: \(rig.offset)")
        await rig.select(JumpRig.note)
        await rig.openTranscriptTab()
        #expect(rig.offset == 0, "back to the note: \(rig.offset)")
    }
}
