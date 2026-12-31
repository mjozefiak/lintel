import SwiftUI

/// The rows of the preview's text, and how "Show in Transcript" brings the quoted one on screen (LIN-144).
///
/// A lazy list guesses the heights of the rows it has not drawn. Near the top of the text that guess can say the
/// row is on screen already, and then no scroll moves anything; so there the rows down to the quoted one are drawn
/// at once, and the list is scrolled when the quoted row has been laid out, by its real height. Further down the
/// guess brings the row near (drawing all rows above would take over a second on an hour's meeting), so the list is
/// scrolled at once, and a second time only for a row higher than the list. After that nothing moves the list, so
/// what the person does with it stays. A second scroll that has nothing to mend is not harmless there: the list
/// keeps it and goes back to the row at a later change of size.
///
/// The full window opens on the row the preview showed (`opensOnHighlight`) while its size is not final: the sidebar
/// goes, and the comments come beside the text and slide it narrower. Until that ends a near row is put in its place
/// again after every change; a far one, which may be scrolled to only once, is looked for when it has ended.
struct TranscriptRows<Row: View>: View {
    let document: NoteDocumentModel
    let proxy: ScrollViewProxy?
    /// The list comes on screen at the tinted row, whichever view has shown it before.
    var opensOnHighlight = false
    @ViewBuilder let row: (NoteBlock) -> Row
    /// The request still waiting for its row to be laid out.
    @State private var waiting: Int?
    /// On screen, and the window around the list is still finding its size.
    @State private var isOpening = false
    /// The sizes last seen while opening.
    @State private var shape: OpeningShape?

    /// The window has found its size when nothing has changed for this long, in as many steps. The steps matter on a
    /// busy Mac: one long wait can run out while the main thread is stuck between two frames of the slide, and the
    /// list then stayed where the unfinished window put it. Every step needs the main thread, so a frame comes between.
    private static var quiet: (steps: Int, step: Duration) { (3, .milliseconds(50)) }

    /// The index of the last row that still counts as near the top. A list shows about ten rows and the wrong guesses
    /// were seen among the first ten; sixty is a wide margin over that, not a measured edge, and what drawing that
    /// many long rows costs can still be paid on a click.
    private static var lastNear: Int { 60 }
    /// Rows drawn under a near quoted one, so that the list is filled below it.
    private static var after: Int { 12 }

    var body: some View {
        let asked = document.scrollRequest
        let drawn = asked.map { isFar($0.blockIndex) ? 0 : min(document.blocks.count, $0.blockIndex + Self.after) }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(document.blocks.prefix(drawn ?? 0)) { block in named(block) }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(document.blocks.dropFirst(drawn ?? 0)) { block in named(block) }
            }
        }
        .onChange(of: asked, initial: true) {
            guard let request = document.takeScroll() else { return }
            if isOpening, isFar(request.blockIndex) { return }
            waiting = request.serial
            if isFar(request.blockIndex) {
                proxy?.scrollTo(TranscriptRowID(block: request.blockIndex), anchor: .center)
            }
        }
        .onAppear {
            if opensOnHighlight, document.askForHighlightAgain() { isOpening = true }
        }
        .onGeometryChange(for: OpeningShape?.self) { [isOpening] geometry in
            guard isOpening, let list = geometry.bounds(of: .scrollView)?.size else { return nil }
            return OpeningShape(rows: geometry.size.height, list: list)
        } action: { new in
            guard isOpening, let new else { return }
            shape = new
            if let asked = document.scrollRequest, !isFar(asked.blockIndex) { waiting = asked.serial }
        }
        .task(id: OpeningStep(isOpening: isOpening, shape: shape)) {
            guard isOpening, shape != nil else { return }
            for _ in 0..<Self.quiet.steps {
                try? await Task.sleep(for: Self.quiet.step)
                if Task.isCancelled { return }
            }
            isOpening = false
            // Its beginning at the top is right for a row of any height, so the one scroll is enough.
            if let asked = document.scrollRequest, isFar(asked.blockIndex) {
                proxy?.scrollTo(TranscriptRowID(block: asked.blockIndex), anchor: .top)
            }
            document.openedOnHighlight()
        }
    }

    private func isFar(_ index: Int) -> Bool { index > Self.lastNear }

    private func named(_ block: NoteBlock) -> some View {
        row(block)
            .background {
                if let asked = document.scrollRequest, asked.blockIndex == block.index, asked.serial == waiting {
                    ReportsHeight { row, list in
                        waiting = nil
                        // A row higher than the list shows its beginning; another one stands in the middle.
                        if !isFar(block.index) || row > list {
                            proxy?.scrollTo(TranscriptRowID(block: block.index), anchor: row > list ? .top : .center)
                        }
                    }
                }
            }
            .id(TranscriptRowID(block: block.index))
    }
}

/// A row's name for the scroll view. Not a bare number: in a stacked section the tabs over the list are in the same
/// scroll view and are named by theirs.
private struct TranscriptRowID: Hashable {
    var block: Int
}

/// The size of the rows and of the list that shows them, while the window opens.
private struct OpeningShape: Equatable {
    var rows: CGFloat
    var list: CGSize
}

private struct OpeningStep: Equatable {
    var isOpening: Bool
    var shape: OpeningShape?
}

/// Behind the quoted row: says its height and the list's once it has a place.
private struct ReportsHeight: View {
    let report: (_ row: CGFloat, _ list: CGFloat) -> Void

    private struct Place: Equatable {
        var row: CGFloat
        var list: CGFloat
    }

    var body: some View {
        Color.clear.onGeometryChange(for: Place?.self) { geometry in
            geometry.bounds(of: .scrollView).map { Place(row: geometry.size.height, list: $0.height) }
        } action: { place in
            if let place { report(place.row, place.list) }
        }
    }
}
