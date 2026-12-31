import LintelKit
import LintelUI
import SwiftUI

/// What the main window's sidebar lists in Workspace mode (spec `2026-11-24-notes-explorer-main-window`, "Layout"):
/// one entry per active section in `order`, either the section's own block (`WorkspaceSection.sidebar`) or one default
/// row with its title and symbol. Pure, so the order and the "add-ons that are off are absent" rule are tested without
/// a window: a section of a plugin that is off is not in `sections` at all (`AppCoordinator.activeWorkspaceSections`).
enum MainSidebarModel {
    struct Entry: Equatable {
        var sectionID: String
        /// `true` when the section draws its own block.
        var hasBlock: Bool
    }

    static func entries(sections: [WorkspaceSection]) -> [Entry] {
        sections.sorted { $0.order < $1.order }.map { Entry(sectionID: $0.id, hasBlock: $0.sidebar != nil) }
    }
}

/// The sidebar of Workspace mode: Record on top while a plugin records, the sections' blocks stacked, Settings at the
/// bottom. The window's own background with a hairline beside the section; Verdigris is Record and the selected row.
struct MainSidebar: View {
    let sections: [WorkspaceSection]
    let selectedSection: String
    let select: @MainActor (String) -> Void
    let openSettings: @MainActor () -> Void
    /// The recording the shell drives; without one (or while no plugin records) there is no button and no gap.
    var recorder: SidebarRecorderModel?
    /// The room the window gives the sidebar and the section together; `nil` is unmeasured (the full width).
    var windowWidth: CGFloat?
    @Environment(\.lintelTextSize) private var textSize

    /// A window tiled narrower than this (a tiling window manager ignores the minimum size) gets a slimmer
    /// sidebar, so the section beside it keeps its room and nothing is cut off (owner decision on #348).
    static let compactBreakpoint: CGFloat = 640

    /// The sidebar's width at Medium: 220 pt, or a 56 pt rail of symbols in a narrow window.
    static func width(windowWidth: CGFloat?) -> CGFloat {
        guard let windowWidth, windowWidth.isFinite, windowWidth > 0, windowWidth < compactBreakpoint else {
            return 220
        }
        return 56
    }

    static func isRail(windowWidth: CGFloat?) -> Bool { width(windowWidth: windowWidth) < 220 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    // Above every section's block, not part of one.
                    if let recorder, let state = recorder.state {
                        SidebarRecordBlock(model: recorder, state: state)
                            .padding(.bottom, 10 * textSize.scale)
                    }
                    // Drawn from the tested model, so the view and `MainSidebarTests` cannot disagree on the order.
                    let byID = Dictionary(sections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    ForEach(MainSidebarModel.entries(sections: sections), id: \.sectionID) { entry in
                        if let section = byID[entry.sectionID] { block(of: section) }
                    }
                }
                .padding(.horizontal, SidebarRow.rowInset)
                .padding(.top, 12 * textSize.scale)
            }
            LintelDivider()
            SidebarRow(
                title: String(localized: "Settings", comment: "Main window sidebar: opens Settings"),
                symbolName: "gearshape", isSelected: false
            ) { openSettings() }
            .padding(.horizontal, SidebarRow.rowInset)
            .padding(.vertical, 8 * textSize.scale)
        }
        .environment(\.lintelSidebarRail, Self.isRail(windowWidth: windowWidth))
        // Outside the scroll view, so no row ever scrolls under the window buttons.
        .padding(.top, MainWindowController.titleBarInset)
        .frame(width: Self.width(windowWidth: windowWidth) * textSize.scale)
        .frame(maxHeight: .infinity)
        // It takes no hits: a fill that reaches under the title bar and does keeps a press there for itself, and the
        // window could not be dragged by the space above the sidebar (`MainWindowDragAreaTests`).
        .background { LintelBrand.windowBackground.ignoresSafeArea().allowsHitTesting(false) }
        // The line runs from the top of the window. The rail is narrower than the window buttons, so there it starts
        // under them.
        .overlay(alignment: .trailing) {
            LintelDivider(axis: .vertical)
                .padding(.top, Self.isRail(windowWidth: windowWidth) ? MainWindowController.titleBarInset : 0)
        }
    }

    @ViewBuilder private func block(of section: WorkspaceSection) -> some View {
        let isSelected = section.id == selectedSection
        if let sidebar = section.sidebar {
            sidebar.makeView(
                WorkspaceSidebarContext(isSelected: isSelected, activate: { select(section.id) }))
        } else {
            SidebarRow(
                title: String(localized: section.title), symbolName: section.symbolName, isSelected: isSelected
            ) { select(section.id) }
        }
    }
}
