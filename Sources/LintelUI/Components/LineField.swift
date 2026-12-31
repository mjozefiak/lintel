import SwiftUI

/// A one-line field as tall as its letters. SwiftUI's plain `TextField` is a point lower than AppKit needs, which cuts
/// the bottoms of "p" and "g"; the vertical one is not, and it is measured from its own font. A long value wraps, to
/// at most `lines` lines; Return still submits, and a pasted line break becomes a space.
public struct LintelLineField: View {
    private let title: String
    @Binding private var text: String
    private let prompt: Text?
    private let lines: Int

    public init(_ title: String, text: Binding<String>, prompt: Text? = nil, lines: Int = 3) {
        self.lines = lines
        self.title = title
        _text = text
        self.prompt = prompt
    }

    public var body: some View {
        TextField(
            title,
            text: Binding(
                get: { text }, set: { text = $0.split(whereSeparator: \.isNewline).joined(separator: " ") }),
            prompt: prompt, axis: .vertical
        )
        .lineLimit(1...lines)
    }
}
