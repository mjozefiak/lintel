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
    @Environment(\.lintelTitleBarOverlap) private var titleBarOverlap

    /// The inspector of the open note, when it is loaded.
    private var inspectorDocument: NoteDocumentModel? {
        guard model.inspectorVisible, let document = model.currentDocument, document.phase == .loaded else {
            return nil
        }
        return document
    }

    private var compact: Bool { model.isCompact(textScale: textSize.scale) }

    /// The recorded note on screen: in the full window the open one, else the one the preview shows. The inbox
    /// shows no tab. While it stays the same, the chosen tab and the open card go between the two.
    private var followedNote: NoteKey? {
        let shown = model.isFullWindow ? model.currentID : model.explorer.showsInbox ? nil : model.explorer.selection
        guard case .live(let key) = shown else { return nil }
        return key
    }

    /// What the actions are read for: the inbox, or the meeting on screen.
    private struct ActionsScope: Equatable {
        var isInbox: Bool
        var note: NoteKey?
    }

    private var actionsScope: ActionsScope {
        ActionsScope(isInbox: model.explorer.showsInbox && !model.isFullWindow, note: followedNote)
    }

    private var previewActions: NotePreviewActions? {
        model.actions.previewActions(
            for: followedNote,
            noteHasTasks: { (model.currentDocument ?? model.previewDocument)?.hasNoteTasks == true },
            showTranscript: { model.showPreviewTranscript(at: $0) },
            nameSpeaker: { model.showPreviewSpeaker($0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.isFullWindow {
                fullWindow
            } else {
                if !model.explorerStrips.isEmpty {
                    // A strip has a fill of its own, so it stays below the title bar.
                    VStack(spacing: 0) {
                        ForEach(model.explorerStrips) { strip in
                            NoteStripView(strip: strip, model: model).environment(\.notesCompact, compact)
                        }
                    }
                    .padding(.top, titleBarOverlap)
                }
                if model.explorer.showsInbox {
                    // Its cards scroll from its top, so all of it stays below the title bar.
                    inbox.padding(.top, model.explorerStrips.isEmpty ? titleBarOverlap : 0)
                } else if compact {
                    NoteStackedExplorer(model: model, actions: previewActions)
                } else {
                    HStack(spacing: 0) {
                        NoteListView(model: model, width: model.paneWidth(.explorer, textScale: textSize.scale))
                            .transaction(value: model.paneWidth(.explorer, textScale: textSize.scale)) {
                                $0.animation = nil
                            }
                        NotesPaneDivider(model: model, pane: .explorer)
                        NotePreviewColumn(model: model, compact: compact, actions: previewActions)
                    }
                    .notesAnimation(.inspector, value: inspectorDocument != nil)
                    // Under a strip over the list the line starts where the list does, not across the strip.
                    .transformEnvironment(\.lintelTitleStrip) { if !model.explorerStrips.isEmpty { $0 = 0 } }
                    .transformEnvironment(\.lintelTitleBarOverlap) { if !model.explorerStrips.isEmpty { $0 = 0 } }
                }
            }
            NotesStatusBar(model: model).environment(\.notesCompact, compact)
        }
        .lintelColumnFill()
        .overlay(alignment: .bottom) {
            if let content = model.actions.toastContent {
                ActionToast(
                    content: content, undo: { model.actions.toastUndo() }, close: { model.actions.closeToast() }
                )
                // Said again when the line says something else.
                .id(model.actions.toast?.phase)
                .padding(.horizontal, LintelSpacing.l)
                .padding(.bottom, 30 * textSize.scale)
            }
        }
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
        // Esc cancels a speaker's merge question, and in the full window goes back to the list, unless the focus is
        // in text (`handleEscape`). A key monitor decides it, because `onExitCommand` fires only when a text view
        // passes Esc up (which left the note under the user's typing) and never while nothing has the focus.
        .background(
            EscapeKeyMonitor { textHasFocus in model.handleEscape(textHasFocus: textHasFocus) }
        )
        // ⌘Z of a speaker's name in the transcript, in the list's preview and in the full window.
        .background(
            UndoKeyMonitor {
                model.undoSpeakerChange()
            } redo: {
                model.redoSpeakerChange()
            }
        )
        .task { await model.run() }
        .task { await model.recording.follow() }
        .task { await model.actions.followSearchNotice() }
        .background(OnScreenMarker(model.recording.place))
        // The actions on screen, of the previewed meeting or of the inbox: one subscription, cancelled with them.
        .task(id: actionsScope) { [scope = actionsScope] in
            if scope.isInbox {
                await model.actions.followInbox()
            } else {
                await model.actions.follow(scope.note)
            }
        }
        .background(StartWindowReader { model.actions.isOnScreen = $0 })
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

    /// Every meeting's actions, in the place of the list and the preview.
    private var inbox: some View {
        ActionsTabKeys(model: model.actions) {
            ActionsInboxView(
                content: model.actions.inboxContent,
                select: { model.actions.pick($0) },
                handlers: { key in
                    model.actions.inboxCardHandlers(
                        key, showTranscript: { model.showTranscript(of: $0, at: $1) },
                        nameSpeaker: { model.showSpeaker($1, of: $0) })
                },
                showMeeting: { model.showMeeting($0) },
                retry: { Task { await model.actions.reload() } },
                scrolls: true)
        }
        .hiddenContent(model.hidesContent)
    }

    /// One note fills the section: its bar, the document and, beside it or over its edge, the inspector.
    private var fullWindow: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                NoteFullWindowBar(model: model)
                NoteCenter(model: model, actions: previewActions)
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
    }
}

/// A section too narrow for two columns (a window tiled to about 310 pt): the list on top and, when a note is
/// selected, its preview under it. Everything takes the width it has and wraps; nothing is cut off. The list gets
/// a share of the height, the preview scrolls in the rest, so a window that is short for the text size loses
/// nothing: what does not fit scrolls.
struct NoteStackedExplorer: View {
    let model: NotesWorkspaceModel
    var actions: NotePreviewActions?
    @Environment(\.lintelTextSize) private var textSize

    /// The list's height beside a preview: at most its natural 240 pt, about 45 % of a short window, never less than
    /// the heading and search field plus a row. Whole points, like everything in the stacked list (`points`).
    static func listHeight(available: CGFloat, textScale: CGFloat) -> CGFloat {
        min(available, min(240 * textScale, max(available * 0.45, 150 * textScale))).rounded(.down)
    }

    /// A length of the list as it is laid out: whole points when stacked, because the list scrolls to the selected
    /// row before an always-shown scroll bar makes the rows taller, and with fractions that row could then be drawn a
    /// point higher or lower from one layout to the next.
    static func points(_ value: CGFloat, stacked: Bool) -> CGFloat { stacked ? value.rounded() : value }

    var body: some View {
        let hasPreview = model.explorer.selection != nil || model.recordingPanel != nil
        GeometryReader { proxy in
            VStack(spacing: 0) {
                NoteListView(model: model, width: nil, sectionWidth: proxy.size.width)
                    .environment(\.notesCompact, true)
                    .frame(
                        height: hasPreview
                            ? Self.listHeight(available: proxy.size.height, textScale: textSize.scale)
                            : proxy.size.height
                    )
                if hasPreview {
                    LintelDivider()
                    NotePreviewColumn(model: model, compact: true, actions: actions)
                        // The column is too narrow for Open and Copy with full padding: "Otwórz" would break.
                        .lintelCompactButtons()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
        }
    }
}

/// Beside the list (under it when narrow): the preview of the selected note, or the panel of a recording.
struct NotePreviewColumn: View {
    let model: NotesWorkspaceModel
    var compact = false
    var actions: NotePreviewActions?

    var body: some View {
        if let panel = model.recordingPanel {
            RecordingPanelView(model: model, content: panel, compact: compact)
        } else {
            NotePreviewView(model: model, compact: compact, actions: actions)
        }
    }
}

/// The document of the note in the full window, or what the section has to say while it cannot be shown.
struct NoteCenter: View {
    let model: NotesWorkspaceModel
    var actions: NotePreviewActions?

    var body: some View {
        centre.notesAnimation(.tab, value: model.currentID)
    }

    @ViewBuilder private var centre: some View {
        if let document = model.currentDocument {
            NoteDocumentView(model: model, document: document, actions: actions)
                .id(document.id)
                .notesFade(.tab)
        } else {
            switch model.screen {
            case .list, .blank: Color.clear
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
    /// The document's icon (prototype: people for a meeting, a microphone for a dictation, a waveform for a voice
    /// note).
    var symbolName: String {
        switch self {
        case .meeting: "person.2"
        case .dictation: "mic"
        case .voice: "waveform"
        default: "note.text"
        }
    }
}
