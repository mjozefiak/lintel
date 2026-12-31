#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// The main window's two sidebars (LIN-144). Every state draws the REAL `MainSidebar` or `SettingsSidebar` over made-up
/// sections; the recorder behind the button is a stand-in that records nothing.
@MainActor enum SidebarGallery {
    static let sceneID = "shell.sidebar"

    static var scene: GalleryScene {
        GalleryScene(id: sceneID, title: "Main window → sidebar with Record", states: states)
    }

    /// Room for the sidebar at every text size; the rest of the picture stays empty.
    private static let wide = GalleryPresentation.window(width: 300, height: 430)
    private static let narrow = GalleryPresentation.window(width: 80, height: 320)

    private static func sidebar(
        status: LiveRecordingStatus? = .idle, failure: LiveRecordingFailure? = nil, rail: Bool = false
    ) -> AnyView {
        let recorder = status.map { status in
            let model = SidebarRecorderModel(recorder: { nil })
            model.preview(StandInRecorder(), status: status, failure: failure)
            return model
        }
        return AnyView(
            HStack(spacing: 0) {
                MainSidebar(
                    sections: sections, selectedSection: "library", select: { _ in }, openSettings: {},
                    recorder: recorder, windowWidth: rail ? MainSidebar.compactBreakpoint - 1 : nil)
                Spacer(minLength: 0)
            })
    }

    /// Fictional sections: one with its own rows and counts, and one that gets the shell's default row.
    private static var sections: [WorkspaceSection] {
        [
            WorkspaceSection(
                id: "library", title: "Library", symbolName: "books.vertical", order: 0,
                sidebar: WorkspaceSidebar { _ in AnyView(LibraryRows()) }, makeView: { AnyView(EmptyView()) }),
            WorkspaceSection(
                id: "words", title: "Words", symbolName: "character.book.closed", order: 1,
                makeView: { AnyView(EmptyView()) }),
        ]
    }

    private struct LibraryRows: View {
        @Environment(\.lintelSidebarRail) private var rail

        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                SidebarRow(title: "All notes", symbolName: "tray.full", count: 24, isSelected: true) {}
                SidebarRow(title: "Meetings", symbolName: "person.2", count: 7, isSelected: false) {}
                if !rail {
                    SidebarRow(title: "Dictation", symbolName: "mic", count: 12, isSelected: false) {}
                }
            }
        }
    }

    private final class StandInRecorder: LiveRecorder {
        let pluginID: PluginID = "gallery"
        func status() -> AsyncStream<LiveRecordingStatus> { AsyncStream { $0.finish() } }
        func start() async throws {}
        func stop(writeNotes: Bool) async {}
        func retryNotes(_ key: NoteKey) async throws {}
    }

    private static var recording: LiveRecordingStatus {
        .recording(
            key: NoteKey(pluginID: "gallery", id: "1"), since: Date(timeIntervalSince1970: 0), hearing: .everyone,
            warning: nil)
    }

    private static var settings: AnyView {
        let plugins: [SettingsSidebarModel.PluginItem] = [
            SettingsSidebarModel.PluginItem(
                id: "meetings", title: "Meetings", symbolName: "person.2", group: .voice, order: 0, isActive: true,
                attention: nil),
            SettingsSidebarModel.PluginItem(
                id: "apps", title: "Apps", symbolName: "square.grid.2x2", group: .search, order: 1, isActive: false,
                attention: nil),
        ]
        return AnyView(
            HStack(spacing: 0) {
                SettingsSidebar(
                    sections: SettingsSidebarModel.sections(plugins: plugins), selection: "general",
                    onSelect: { _ in }, onBack: {})
                LintelDivider(axis: .vertical)
                Spacer(minLength: 0)
            })
    }

    static var states: [GalleryState] {
        [
            GalleryState(
                id: "ready", summary: "Record on top of the sidebar, the selected row a capsule with its count.",
                presentation: wide
            ) { sidebar() },
            GalleryState(
                id: "recording", summary: "A recording runs: the button says so and takes no press.",
                presentation: wide
            ) { sidebar(status: recording) },
            GalleryState(
                id: "no-recording", summary: "No plugin records: no button and no gap for it.", presentation: wide
            ) { sidebar(status: nil) },
            GalleryState(
                id: "refused-model", summary: "The start was refused: the reason and the way to the model.",
                presentation: wide
            ) { sidebar(failure: .modelMissing) },
            GalleryState(
                id: "refused-microphone", summary: "The microphone is denied: the reason and its System Settings page.",
                presentation: wide
            ) { sidebar(failure: .microphoneDenied) },
            GalleryState(
                id: "narrow", summary: "The slim rail: Record is an accent circle with the wave.", presentation: narrow
            ) { sidebar(rail: true) },
            GalleryState(
                id: "narrow-recording", summary: "The slim rail while a recording runs.", presentation: narrow
            ) { sidebar(status: recording, rail: true) },
            GalleryState(
                id: "narrow-refused",
                summary: "What opens beside the rail's button when the start was refused.",
                presentation: .popover(width: 240)
            ) { AnyView(SidebarRecordNotice(failure: .modelMissing, isBoxed: false, fix: {}, dismiss: {})) },
            GalleryState(
                id: "settings", summary: "The Settings sidebar: the window's colour and a capsule on the selected row.",
                presentation: .window(width: 300, height: 430)
            ) { settings },
        ]
    }
}
#endif
