import AppKit
import LintelUI

/// The editor's look, built on the brand tokens (`LintelBrand`) and the text size: the system font at the sizes and
/// line spacing of the reading view (`NoteTextLayout`), the markup characters in the secondary colour, the accent
/// on list markers and links, the tinted well behind inline code.
@MainActor
final class NoteEditorTheme {
    typealias Attributes = [NSAttributedString.Key: Any]

    let textSize: TextSize
    /// `.raw` gives every character the same plain monospaced attributes, whatever its Markdown style.
    let mode: NoteEditorMode
    private var cache: [MarkdownSourceScanner.Style: Attributes] = [:]

    init(textSize: TextSize, mode: NoteEditorMode = .formatted) {
        self.textSize = textSize
        self.mode = mode
    }

    var bodyPointSize: CGFloat { textSize.pointSize(.noteBody) }

    var baseAttributes: Attributes { attributes(for: []) }

    /// The attributes of a run with `style`: a pure function of the style, so equal styles look equal.
    func attributes(for style: MarkdownSourceScanner.Style) -> Attributes {
        if mode == .raw { return rawAttributes }
        if let cached = cache[style] { return cached }
        var size = bodyPointSize
        var weight: NSFont.Weight = style.contains(.bold) ? .bold : .regular
        let levels: [MarkdownSourceScanner.Style] = [.heading1, .heading2, .heading3, .heading4]
        if let level = levels.firstIndex(where: style.contains) {
            let heading = NoteTextLayout.headingStyle(level + 1)
            size = textSize.pointSize(heading)
            weight = heading.weight
        }
        var color = LintelBrand.inkColor
        var result: Attributes = [:]
        if style.contains(.marker) || style.contains(.quote) { color = LintelBrand.secondaryTextColor }
        if style.contains(.listMarker) || style.contains(.link) { color = LintelBrand.accentTextColor }
        if style.contains(.code) || style.contains(.monospaced) {
            result[.font] = monospaced(size: size * 0.92, weight: weight)
        } else {
            result[.font] = proportional(size: size, weight: weight, italic: style.contains(.italic))
        }
        if style.contains(.code) { result[.backgroundColor] = LintelBrand.fillColor }
        if style.contains(.strike) { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        result[.foregroundColor] = color
        result[.paragraphStyle] = paragraph
        cache[style] = result
        return result
    }

    /// Raw: the source as plain text in the monospaced face, in the ink colour, at the body size.
    private var rawAttributes: Attributes {
        [
            .font: monospaced(size: bodyPointSize * 0.92, weight: .regular),
            .foregroundColor: LintelBrand.inkColor,
            .paragraphStyle: paragraph,
        ]
    }

    private var paragraph: NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = NoteTextLayout.lineHeightMultiple(textSize)
        return paragraph
    }

    private func proportional(size: CGFloat, weight: NSFont.Weight, italic: Bool) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard italic else { return base }
        let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    private func monospaced(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}
