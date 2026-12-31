#if DEBUG
import CoreGraphics
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import os

/// DEBUG only: the design gallery scenes of the Layouts window, the grid editor and the two sheets (LIN-144). The real
/// views over invented layouts and two invented displays. The runtime is built and never started, so no window is read
/// or moved and no permission is asked; the library and the assignments are written to a temporary folder.
extension WindowsPlugin: GalleryProviding {
    public static var galleryScenes: [GalleryScene] {
        [LayoutsGallery.window, LayoutsGallery.editor, LayoutsGallery.sheets]
    }
}

@MainActor enum LayoutsGallery {
    /// The folder the scenes of this process write into; a test removes it. Its own for every process: two test runs,
    /// or a test run beside the gallery window, would otherwise delete each other's library.
    static let directory = FileManager.default.temporaryDirectory.appending(
        path: "lintel-gallery-windows-\(UUID().uuidString)", directoryHint: .isDirectory)

    private static let displays = [
        DisplayInfo(
            id: 1, uuid: "GALLERY-MAIN", frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 25, width: 2560, height: 1415), isMain: true),
        DisplayInfo(id: 2, uuid: "GALLERY-SECOND", frame: CGRect(x: 2560, y: 0, width: 1920, height: 1080)),
    ]

    /// A layout of the user's own: a wide zone beside two stacked ones. The name is user data, so it is not translated.
    private static let ownLayout = GridLayout(
        id: "gallery-writing", name: "Writing desk", columns: [2, 1], rows: [1, 1],
        zones: [
            GridZone(id: 1, colStart: 0, colEnd: 1, rowStart: 0, rowEnd: 2),
            GridZone(id: 2, colStart: 1, colEnd: 2, rowStart: 0, rowEnd: 1),
            GridZone(id: 3, colStart: 1, colEnd: 2, rowStart: 1, rowEnd: 2),
        ])

    // MARK: Layouts window

    private static let windowSize = GalleryPresentation.window(width: 980, height: 680)
    private static let smallestSize = GalleryPresentation.window(width: 900, height: 560)

    static var window: GalleryScene {
        GalleryScene(
            id: "windows.layouts", title: "Window Management → Layouts",
            states: [
                GalleryState(
                    id: "stock-selected", summary: "A built-in layout selected: Apply to and Slot, no editing actions.",
                    presentation: windowSize
                ) { layoutsWindow("stock-selected", ownSelected: false) },
                GalleryState(
                    id: "own-selected",
                    summary: "One of the user's layouts selected: Edit, Rename, Apply to, Slot and Delete.",
                    presentation: windowSize
                ) { layoutsWindow("own-selected", ownSelected: true) },
                GalleryState(
                    id: "smallest-window", summary: "The smallest window with one of the user's layouts selected.",
                    presentation: smallestSize
                ) { layoutsWindow("smallest-window", ownSelected: true) },
            ])
    }

    private static func layoutsWindow(_ name: String, ownSelected: Bool) -> AnyView {
        AnyView(LayoutsWindowView(model: layoutsModel(name, ownSelected: ownSelected).model))
    }

    /// The model behind a window state, already filled, and the user's layout it holds.
    static func layoutsModel(_ name: String, ownSelected: Bool) -> (model: LayoutsModel, own: GridLayout) {
        let folder = freshFolder(name)
        let context = context(folder: folder)
        let settings = WindowsSettings(context.settings)
        let registry = LayoutRegistry.standard
        let runtime = WindowsRuntime(
            context: context, settings: settings, registry: registry, hud: NullHUD(),
            journal: JournalOwner(directory: folder, logger: context.logger))
        let pane = WindowsSettingsModel(context: context, settings: settings, registry: registry) { runtime }
        let own = ownLayout
        let connected = displays
        let model = LayoutsModel(
            pane: pane,
            displays: {
                // The window reads its library after this: the invented layout has to be in it by then.
                if await runtime.layouts.userLayouts.isEmpty { _ = try? await runtime.layouts.add([own]) }
                return connected
            })
        // What that read will find, so the first picture already shows it.
        model.preload(displays: connected, userLayouts: [own])
        if ownSelected { model.selectedLayoutID = own.id }
        return (model, own)
    }

    // MARK: Grid editor

    private static let editorSize = GalleryPresentation.window(width: 960, height: 640)

    static var editor: GalleryScene {
        GalleryScene(
            id: "windows.layout-editor", title: "Window Management → Layouts → editor",
            states: [
                GalleryState(
                    id: "new", summary: "A new layout with one zone: nothing to undo or merge yet.",
                    presentation: editorSize
                ) { gridEditor("new", layout: LayoutsModel.newDraft(), isNew: true) { _ in } },
                GalleryState(
                    id: "changed", summary: "An edited layout with two zones selected: Merge and Undo are enabled.",
                    presentation: editorSize
                ) {
                    gridEditor("changed", layout: ownLayout, isNew: false) { model in
                        model.setSpacing(12)
                        model.setSelection([2, 3])
                    }
                },
                GalleryState(
                    id: "smallest-window", summary: "The editor in its smallest window, one zone focused.",
                    presentation: .window(width: 880, height: 580)
                ) {
                    gridEditor("smallest-window", layout: ownLayout, isNew: false) { model in
                        model.setSpacing(12)
                        model.focus(.zone(1))
                    }
                },
                GalleryState(
                    id: "smallest-window-name-error",
                    summary:
                        "The smallest window with an empty name: the reason, the footer whole, the column scrolls.",
                    presentation: .window(width: 880, height: 580)
                ) {
                    gridEditor("smallest-window-name-error", layout: ownLayout, isNew: false) { model in
                        model.setSpacing(12)
                        model.setName("")
                        model.focus(.zone(1))
                    }
                },
            ])
    }

    private static func gridEditor(
        _ name: String, layout: GridLayout, isNew: Bool, prepare: (GridEditorModel) -> Void
    ) -> AnyView {
        let model = GridEditorModel(
            layout: layout, isNew: isNew, repository: LayoutRepository(directory: freshFolder("editor-\(name)")),
            displays: { displays }, preview: NoPreview())
        prepare(model)
        return AnyView(GridEditorView(model: model))
    }

    // MARK: Sheets

    static var sheets: GalleryScene {
        GalleryScene(
            id: "windows.layout-sheets", title: "Window Management → Layouts → sheets",
            states: [
                GalleryState(id: "rename", summary: "Rename with a valid name.", presentation: .sheet(width: 380)) {
                    AnyView(RenameLayoutSheet(name: ownLayout.name, onRename: { _ in }, onCancel: {}))
                },
                GalleryState(
                    id: "rename-empty", summary: "Rename with an empty name: the reason and a disabled button.",
                    presentation: .sheet(width: 380)
                ) { AnyView(RenameLayoutSheet(name: "", onRename: { _ in }, onCancel: {})) },
                GalleryState(
                    id: "import", summary: "What an import would add and skip, before anything is added.",
                    presentation: .sheet(width: 400)
                ) { importSheet() },
            ])
    }

    private static func importSheet() -> AnyView {
        let context = context(folder: freshFolder("import"))
        let pane = WindowsSettingsModel(
            context: context, settings: WindowsSettings(context.settings), registry: LayoutRegistry.standard
        ) { nil }
        let model = LayoutsModel(pane: pane, displays: { displays })
        let preview = ImportPreview(
            layouts: [ownLayout, ownLayout], regeneratedIDs: 1, skippedUnknownStyle: 1, rejected: 0)
        return AnyView(
            ImportSummarySheet(lines: model.importLines(preview), canImport: true, onImport: {}, onCancel: {}))
    }

    // MARK: Fakes

    private static func freshFolder(_ name: String) -> URL {
        let folder = directory.appending(path: name, directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func context(folder: URL) -> PluginContext {
        PluginContext(
            storageDirectory: folder,
            settings: PluginSettings(pluginID: "windows", store: GallerySettingsStore()),
            usage: GalleryUsage(),
            logger: Logger(subsystem: "com.lintelapp.gallery", category: "windows"),
            keychain: GalleryKeychain(),
            pasteboard: GalleryPasteboard(),
            events: GalleryEvents(),
            workspace: GalleryWorkspace(),
            permissions: GalleryPermissions(),
            clock: ContinuousClock())
    }
}

private final class NoPreview: ZoneOverlayPresenting {
    func show(_ displays: [DragDisplay]) {}
    func highlight(_ zone: DragZone?) {}
    func hide() {}
}

private struct GalleryUsage: UsageRecorder {
    func recordUse(of key: ItemKey, queryPrefix: String?, at date: Date) async throws {}
    func stats(for keys: [ItemKey], queryPrefix: String?) async throws -> [ItemKey: UsageStats] { [:] }
}

private struct GalleryKeychain: KeychainClient {
    func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data { throw .itemNotFound }
    func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {}
    func deleteGenericPassword(service: String, account: String) throws(KeychainError) {}
}

private struct GalleryPasteboard: PasteboardClient {
    @MainActor var changeCount: Int { 0 }
    @MainActor func string() -> String? { nil }
    @MainActor func setString(_ string: String) -> Int { 0 }
}

private struct GalleryEvents: EventPoster {
    @MainActor func postPaste() throws(EventPosterError) { throw .notPermitted }
}

private struct GalleryWorkspace: WorkspaceClient {
    @MainActor var frontmostApplicationPID: pid_t? { nil }
    @MainActor func open(_ url: URL) async throws {}
    @MainActor func revealInFinder(_ urls: [URL]) {}
}

private struct GalleryPermissions: PermissionsReader {
    @MainActor func status(of permission: Permission) -> PermissionStatus { .granted }
}
#endif
