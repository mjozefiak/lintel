import LintelKit
import LintelUI
import SwiftUI

/// The Notes section of the main window (notes explorer spec): the list and the preview, or one note in the full
/// window with its bar ("‹ All notes"), the document and the inspector (phase 3b), and the status bar under both. The
/// shell owns the title bar and leaves its sidebar out while a note fills the window.
struct NotesSectionView: View {
    let model: NotesWorkspaceModel

    /// Never shown: the sheet is presented only while a request exists.
    private static let placeholder = DestructiveConfirmation(
        prompt: LocalizedStringResource("Delete this note?", comment: "Notes: title of the delete sheet"),
        detail: LocalizedStringResource("This can’t be undone.", comment: "Notes: delete sheet text"),
        confirmTitle: LocalizedStringResource("Delete", comment: "Notes: delete sheet button"))

    @Environment(\.lintelTextSize) private var textSize

    /// The inspector of the open note, when it is loaded.
    private var inspectorDocument: NoteDocumentModel? {
        guard model.inspectorVisible, let document = model.currentDocument, document.phase == .loaded else {
            return nil
        }
        return document
    }

    private var compact: Bool { model.isCompact(textScale: textSize.scale) }

    var body: some View {
        VStack(spacing: 0) {
            if model.isFullWindow {
                fullWindow
            } else {
                ForEach(model.explorerStrips) { strip in
                    NoteStripView(strip: strip, model: model).environment(\.notesCompact, compact)
                }
                if compact {
                    NoteStackedExplorer(model: model)
                } else {
                    HStack(spacing: 0) {
                        NoteListView(model: model, width: model.paneWidth(.explorer, textScale: textSize.scale))
                            .transaction(value: model.paneWidth(.explorer, textScale: textSize.scale)) {
                                $0.animation = nil
                            }
                        NotesPaneDivider(model: model, pane: .explorer)
                        NotePreviewView(model: model, compact: compact)
                    }
                    .notesAnimation(.inspector, value: inspectorDocument != nil)
                }
            }
            NotesStatusBar(model: model).environment(\.notesCompact, compact)
        }
        .background(LintelBrand.windowBackground)
        .overlay {
            if model.palette != nil { NoteCommandPalette(model: model) }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            model.updateInspectorFit(sectionWidth: width, textScale: textSize.scale)
        }
        // The text size changes what the centre column needs, so the same width may now be too narrow; the full
        // window has no list beside the document.
        .onChange(of: textSize.scale) {
            model.updateInspectorFit(sectionWidth: model.sectionWidth, textScale: textSize.scale)
        }
        .onChange(of: model.isFullWindow) {
            model.updateInspectorFit(sectionWidth: model.sectionWidth, textScale: textSize.scale)
        }
        .environment(model.preferences)
        .environment(\.notesAnimationsDisabled, model.animationsDisabled)
        .task { await model.run() }
        .destructiveConfirmation(
            isPresented: Binding(
                get: { model.pendingDelete != nil }, set: { if !$0 { model.cancelDelete() } }),
            model.pendingDelete.map(NoteDeleteConfirmation.make) ?? Self.placeholder
        ) {
            // Closing the sheet clears the request, so the task takes it now.
            guard let request = model.pendingDelete else { return }
            Task { await model.confirmDelete(request) }
        }
    }

    /// One note fills the section: its bar, the document and, beside it or over its edge, the inspector.
    private var fullWindow: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                NoteFullWindowBar(model: model)
                NoteCenter(model: model)
                    .hiddenContent(model.hidesContent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LintelBrand.windowBackground)
            // Next to the document when there is room; over its right edge when the section is narrow (the bar's
            // button asked for it), so Comments and History stay reachable at the largest text size.
            .overlay(alignment: .trailing) {
                if let document = inspectorDocument, !model.inspectorFits {
                    NoteInspector(
                        model: model, document: document,
                        width: model.paneWidth(.inspector, textScale: textSize.scale)
                    )
                    .hiddenContent(model.hidesContent)
                    .shadow(color: LintelBrand.ink.opacity(0.2), radius: 14, x: -4)
                    .notesFade(.inspector)
                }
            }
            if let document = inspectorDocument, model.inspectorFits {
                NoteInspector(
                    model: model, document: document,
                    width: model.paneWidth(.inspector, textScale: textSize.scale)
                )
                .hiddenContent(model.hidesContent)
                .notesFade(.inspector)
            }
        }
        .notesAnimation(.inspector, value: inspectorDocument != nil)
        // Esc goes back to the list unless the focus is in text (`handleEscape`). A key monitor decides it, because
        // `onExitCommand` fires only when a text view passes Esc up (which left the note under the user's typing)
        // and never while nothing has the focus.
        .background(
            EscapeKeyMonitor { textHasFocus in model.handleEscape(textHasFocus: textHasFocus) }
        )
    }
}

/// A section too narrow for two columns (a window tiled to about 310 pt): the list on top and, when a note is
/// selected, its preview under it. Everything takes the width it has and wraps; nothing is cut off. The list gets
/// a share of the height, the preview scrolls in the rest, so a window that is short for the text size loses
/// nothing: what does not fit scrolls.
struct NoteStackedExplorer: View {
    let model: NotesWorkspaceModel
    @Environment(\.lintelTextSize) private var textSize

    /// The list's height beside a preview: at most its natural 240 pt, about 45 % of a short window, never less than
    /// the heading and search field plus a row.
    static func listHeight(available: CGFloat, textScale: CGFloat) -> CGFloat {
        min(available, min(240 * textScale, max(available * 0.45, 150 * textScale)))
    }

    var body: some View {
        let hasPreview = model.explorer.selection != nil
        GeometryReader { proxy in
            VStack(spacing: 0) {
                NoteListView(model: model, width: nil)
                    .environment(\.notesCompact, true)
                    .frame(
                        height: hasPreview
                            ? Self.listHeight(available: proxy.size.height, textScale: textSize.scale)
                            : proxy.size.height
                    )
                if hasPreview {
                    LintelDivider()
                    NotePreviewView(model: model, compact: true)
                        // The column is too narrow for Open and Copy with full padding: "Otwórz" would break.
                        .lintelCompactButtons()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
    }
}

/// The document of the note in the full window, or what the section has to say while it cannot be shown.
struct NoteCenter: View {
    let model: NotesWorkspaceModel

    var body: some View {
        centre.notesAnimation(.tab, value: model.currentID)
    }

    @ViewBuilder private var centre: some View {
        if let document = model.currentDocument {
            NoteDocumentView(model: model, document: document)
                .id(document.id)
                .notesFade(.tab)
        } else {
            switch model.screen {
            case .list: Color.clear
            case let screen: NoteScreenView(model: model, screen: screen)
            }
        }
    }
}

/// The colour of a state dot (prototype `.dot`).
extension NoteStateLevel {
    @MainActor var color: Color {
        switch self {
        case .quiet: LintelBrand.hairline
        case .active: LintelBrand.accent
        case .attention: LintelBrand.statusAttention
        case .error: LintelBrand.statusError
        }
    }
}

extension NoteKind {
    /// The document's icon (prototype: people for a meeting, a microphone for a dictation).
    var symbolName: String {
        switch self {
        case .meeting: "person.2"
        case .dictation: "mic"
        default: "note.text"
        }
    }
}
