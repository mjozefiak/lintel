import LintelKit
import LintelUI
import SwiftUI

/// The sidebar's way into the actions of every meeting.
struct NotesSidebarActions {
    /// Actions waiting for the user; `nil` shows no number.
    var waiting: Int?
    var isSelected: Bool
    var open: @MainActor () -> Void = {}
}

/// The Notes section's block of the main window's sidebar (spec "Layout"): All notes, Meetings, Voice Notes and
/// Dictations with their counts (none while content is hidden). The shell draws the sidebar and calls this through `WorkspaceSection.sidebar`; a click selects the
/// Notes section and the collection. The Folders header stays hidden until phase 6 and the Dictionary row (phase 7)
/// is the Dictation section's own.
struct NotesSidebarBlock: View {
    let model: NotesWorkspaceModel
    let context: WorkspaceSidebarContext
    /// A row given by the gallery; the app's row comes from the actions of the active plugins.
    var actions: NotesSidebarActions?

    /// The "Actions" row (the inbox); `nil` while nothing looks for actions.
    private var actionsRow: NotesSidebarActions? {
        if let actions { return actions }
        guard var row = model.actionsSidebarRow else { return nil }
        row.open = {
            context.activate()
            model.showInbox()
        }
        return row
    }

    /// The rows that are always there, in the order the sidebar shows them.
    static let rows: [(collection: NoteCollection, symbol: String)] = [
        (.all, "note.text"), (.meetings, "person.2"), (.dictations, "mic"),
    ]

    /// With "Voice Notes" between Meetings and Dictations while a voice-note source exists, empty or not.
    static func rows(activePlugins: Set<PluginID>) -> [(collection: NoteCollection, symbol: String)] {
        var shown = rows
        if activePlugins.contains(NoteCollection.voicePlugin), let at = shown.firstIndex(where: { $0.0 == .dictations })
        {
            shown.insert((.voice, "waveform"), at: at)
        }
        return shown
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.sidebarRows, id: \.collection) { row in
                SidebarRow(
                    title: NoteListView.title(of: row.collection), symbolName: row.symbol,
                    count: model.sidebarCount(of: row.collection),
                    isSelected: context.isSelected && actionsRow?.isSelected != true
                        && model.explorer.collection == row.collection
                ) {
                    context.activate()
                    // The section shows its list again, whatever note was open.
                    Task { await model.showCollectionFromSidebar(row.collection) }
                }
            }
            if let row = actionsRow {
                SidebarRow(
                    title: ActionStrings.tabTitle, symbolName: "tray", count: row.waiting,
                    isSelected: context.isSelected && row.isSelected, action: row.open)
            }
        }
        .task { await model.actions.followSidebar() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Notes", comment: "Main window section title"))
    }
}
