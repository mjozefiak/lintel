import AppKit
import LintelUI
import SwiftUI

extension EnvironmentValues {
    /// The transcript's rows put who and when above the words; its container decides once for all of them.
    @Entry var transcriptStacked = false
}

/// Who and when stand beside the words only while the words keep a readable width (LIN-144).
@MainActor enum TranscriptRowLayout {
    /// The least the words get beside the name and the time, in points at Medium.
    static let minimumWordsWidth: CGFloat = 150

    /// `true` when a row of the transcript in a container `width` wide has too little room left for its words.
    static func stacks(
        _ document: NoteDocumentModel, width: CGFloat, margins: NoteTextMargins, textSize: TextSize,
        scroller: NSScroller.Style
    ) -> Bool {
        // Without a name a row has no column that could take the words' room.
        guard document.speakers.contains(where: { !$0.name.isEmpty }),
            let latest = document.blocks.compactMap(\.startMs).max()
        else { return false }
        // A scroll bar that is always shown takes its room from the rows. It is left out whether or not it shows
        // now, so a transcript that grows long keeps its layout.
        let scrollBar =
            scroller == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let row = width - (margins.leading + margins.trailing) * textSize.scale - scrollBar
        // The latest time is the widest; 12 is the padding of its chip.
        let time = timeWidth(of: NoteQuote.clock(milliseconds: latest), textSize: textSize) + 12
        // The gaps of `TranscriptLine`: after the name, after the time and after the words.
        let beside = document.speakerColumnWidth(textSize: textSize) + time + 3 * 12 * textSize.scale
        return row - beside < minimumWordsWidth * textSize.scale
    }

    private struct TimeShape: Hashable {
        let characters: Int
        let textSize: TextSize
    }

    private static var timeWidths: [TimeShape: CGFloat] = [:]

    /// How wide a time of the transcript is drawn. The face is monospaced, so every time with as many characters is as
    /// wide: it is measured once for each text size, not at every layout.
    static func timeWidth(of time: String, textSize: TextSize) -> CGFloat {
        let shape = TimeShape(characters: time.count, textSize: textSize)
        if let width = timeWidths[shape] { return width }
        let font = NSFont.monospacedSystemFont(ofSize: textSize.nsFont(.footnote).pointSize, weight: .regular)
        let width = (time as NSString).size(withAttributes: [.font: font]).width
        timeWidths[shape] = width
        return width
    }
}

/// Measures the transcript's container and tells its rows which layout to take. It stands outside the scroll view:
/// its width is known before a row is made and does not change when a scroll bar appears.
struct TranscriptLayoutScope: ViewModifier {
    let document: NoteDocumentModel
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.noteTextMargins) private var margins

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            content.environment(
                \.transcriptStacked,
                TranscriptRowLayout.stacks(
                    document, width: proxy.size.width, margins: margins, textSize: textSize,
                    scroller: NSScroller.preferredScrollerStyle))
        }
    }
}
