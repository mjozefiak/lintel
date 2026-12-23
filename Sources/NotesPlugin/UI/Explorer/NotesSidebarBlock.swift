import LintelKit
import LintelUI
import SwiftUI

/// The Notes section's block of the main window's sidebar (spec "Layout"): All notes, Meetings, Voice Notes and
/// Dictations with their counts (none while content is hidden). The shell draws the sidebar and calls this through `WorkspaceSection.sidebar`; a click selects the
/// Notes section and the collection. The Folders header stays hidden until phase 6 and the Dictionary row (phase 7)
/// is the Dictation section's own.
struct NotesSidebarBlock: View {
    let model: NotesWorkspaceModel
    let context: WorkspaceSidebarContext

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
                    isSelected: context.isSelected && model.explorer.collection == row.collection
                ) {
                    context.activate()
                    // The section shows its list again, whatever note was open.
                    Task { await model.showCollectionFromSidebar(row.collection) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Notes", comment: "Main window section title"))
    }
}
