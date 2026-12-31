import SwiftUI

/// Buttons side by side, or one under the other on the leading edge when they do not fit in one line, so that each
/// keeps its words in one line.
public struct LintelButtonLine<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { content }
            VStack(alignment: .leading) { content }
        }
    }
}
