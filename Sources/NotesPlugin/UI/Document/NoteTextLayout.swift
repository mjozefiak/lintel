import AppKit
import LintelUI
import SwiftUI

/// The measures of a note's text (LIN-144), shared by the reading view and the editor, so the text does not move
/// when the editor takes over.
@MainActor enum NoteTextLayout {
    /// The pitch of a line of text over the font's size.
    static let lineHeight: CGFloat = 1.57
    /// The widest column of text, in points at Medium.
    static let columnWidth: CGFloat = 590

    /// What is added between two lines of the text, over the font's own line.
    static func lineSpacing(_ textSize: TextSize) -> CGFloat {
        let font = NSFont.systemFont(ofSize: textSize.pointSize(.noteBody))
        let own = (font.ascender - font.descender + font.leading).rounded()
        return max(0, (font.pointSize * lineHeight - own).rounded())
    }

    /// The same pitch for the editor, as a multiple of the text's own line. TextKit 2 estimates the height of the
    /// paragraphs it has not laid out yet, and `lineSpacing` is not in that estimate: the text would change its
    /// height, and move, at the first key after a scroll. One value for every style, also headings and code: a
    /// paragraph has one paragraph style, whatever the fonts in it.
    static func lineHeightMultiple(_ textSize: TextSize) -> CGFloat {
        let font = NSFont.systemFont(ofSize: textSize.pointSize(.noteBody))
        let own = NSLayoutManager().defaultLineHeight(for: font)
        return own > 0 ? (own + lineSpacing(textSize)) / own : 1
    }

    /// A heading of this level in the text (decision D4 of LIN-144).
    static func headingStyle(_ level: Int) -> LintelTextStyle {
        switch level {
        case ...2: .columnTitle
        case 3: .contentHeading
        default: .sectionTitle
        }
    }
}

/// The side margins of a note's text, in points at Medium: the screen that shows the note sets them.
struct NoteTextMargins: Equatable {
    var leading: CGFloat
    var trailing: CGFloat

    /// The full window's gutter (prototype), and on the right the editor's inset, so a line breaks in the same
    /// place when the editor takes over.
    static let fullWindow = NoteTextMargins(leading: 5.4 * 12.5, trailing: 40)
}

extension EnvironmentValues {
    @Entry var noteTextMargins = NoteTextMargins.fullWindow
}
