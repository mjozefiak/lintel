import SwiftUI

/// Tells a note that an entry is being written in this view (`NoteDocumentModel.holdsEditor`). The text itself
/// stays in the view.
private struct NoteUnfinishedEntry: ViewModifier {
    let document: NoteDocumentModel?
    let unfinished: Bool
    @State private var entry = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { document?.holdEntry(entry, unfinished) }
            .onChange(of: unfinished) { _, now in document?.holdEntry(entry, now) }
            .onDisappear { document?.holdEntry(entry, false) }
    }
}

extension EnvironmentValues {
    /// The note whose Actions tab a card is drawn in; `nil` for a card outside a note (the inbox).
    @Entry var noteHolder: NoteDocumentModel?
}

extension View {
    func holdsNote(_ document: NoteDocumentModel?, while unfinished: Bool) -> some View {
        modifier(NoteUnfinishedEntry(document: document, unfinished: unfinished))
    }
}
