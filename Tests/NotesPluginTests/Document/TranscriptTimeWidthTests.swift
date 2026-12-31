import AppKit
import LintelUI
import Testing

@testable import NotesPlugin

/// The transcript's time is measured once for each text size and number of characters.
@MainActor
@Suite struct TranscriptTimeWidthTests {
    @Test("a remembered width is the width of the very time that is asked for", arguments: TextSize.allCases)
    func remembered(textSize: TextSize) {
        let font = NSFont.monospacedSystemFont(ofSize: textSize.nsFont(.footnote).pointSize, weight: .regular)
        // Two times of every length: the second one comes from memory.
        for time in ["0:00", "8:47", "11:11", "48:36", "1:11:11", "9:48:36", "11:11:11", "20:48:36"] {
            let drawn = (time as NSString).size(withAttributes: [.font: font]).width
            #expect(abs(TranscriptRowLayout.timeWidth(of: time, textSize: textSize) - drawn) < 0.01, "\(time)")
        }
    }

    @Test("a larger text and a longer time are wider")
    func grows() {
        let small = TranscriptRowLayout.timeWidth(of: "0:00", textSize: .medium)
        #expect(TranscriptRowLayout.timeWidth(of: "0:00", textSize: .extraLarge) > small)
        #expect(TranscriptRowLayout.timeWidth(of: "1:00:00", textSize: .medium) > small)
    }
}
