import LintelKit
import SwiftUI

/// Workspace mode's content: the sidebar and the section side by side. It measures the window so the sidebar can
/// slim down when the window is narrow (`MainSidebar.width(windowWidth:)`). The sidebar is left out while the section
/// fills the window (`WorkspaceSection.hidesSidebar`, a note open in the full window, notes explorer spec phase 3b).
/// The window's content runs under its title bar (LIN-144): the sidebar reaches the top, the section starts below it.
struct MainWorkspaceView: View {
    let sections: [WorkspaceSection]
    let section: WorkspaceSection
    let select: @MainActor (String) -> Void
    let openSettings: @MainActor () -> Void
    var recorder: SidebarRecorderModel?
    @State private var windowWidth: CGFloat?

    /// Where a section beside the wide sidebar starts: at the top, so its headings are level with the window
    /// buttons (LIN-144), no window button being over it there. A control in the title bar is left out of what drags
    /// the window only while no fill that takes hits lies behind it, so the section's columns are drawn with
    /// `lintelColumnFill`, and what has its own fill or scrolls (strips, Start, Actions) keeps below the bar by
    /// `lintelTitleBarOverlap` (`MainWindowTitleBarControlTests`). Beside the rail and without a sidebar the buttons
    /// are over the section, so it starts below them.
    static let insetBesideWideSidebar: CGFloat = 0

    private var sectionTopInset: CGFloat {
        let besideWideSidebar = !section.hidesSidebar() && !MainSidebar.isRail(windowWidth: windowWidth)
        return besideWideSidebar ? Self.insetBesideWideSidebar : MainWindowController.titleBarInset
    }

    var body: some View {
        HStack(spacing: 0) {
            if !section.hidesSidebar() {
                MainSidebar(
                    sections: sections, selectedSection: section.id, select: select, openSettings: openSettings,
                    recorder: recorder, windowWidth: windowWidth)
            }
            section.makeView()
                .environment(\.lintelTitleStrip, sectionTopInset)
                .environment(\.lintelTitleBarOverlap, MainWindowController.titleBarInset - sectionTopInset)
                .padding(.top, sectionTopInset)
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            windowWidth = $0
        }
        // The one inset is the padding above and in `MainSidebar`, not the system's safe area.
        .ignoresSafeArea(.container, edges: .top)
    }
}
