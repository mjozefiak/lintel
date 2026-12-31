import SwiftUI

/// A one-line field as tall as its letters. SwiftUI's plain `TextField` is a point lower than AppKit needs, which cuts
/// the bottoms of "p" and "g"; the vertical one is not. A long value wraps, Return still submits, and a pasted line
/// break becomes a space.
public struct LintelLineField: View {
    private let title: String
    @Binding private var text: String
    private let prompt: Text?

    public init(_ title: String, text: Binding<String>, prompt: Text? = nil) {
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
        .lineLimit(1...3)
    }
}
