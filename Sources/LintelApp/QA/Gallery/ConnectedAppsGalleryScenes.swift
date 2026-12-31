#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scenes of Settings → Connected apps (spec `2026-11-23-swiftui-design-gallery`; LIN-57). Every
/// state draws the REAL `ConnectedAppsPane` or a real connect sheet over fictional data; nothing is connected, no
/// browser opens, no Keychain or network is touched. Every name and address is made up (`*.example`).
@MainActor enum ConnectedAppsGallery {
    static let pageID = "settings.connected-apps"

    static var scenes: [GalleryScene] { [page] + ConnectedAppsSheetGallery.scenes }

    private static let window = GalleryPresentation.window(
        width: SettingsLayout.formColumnWidth + 2 * SettingsLayout.formSideMargin)

    // MARK: fixtures

    static let zapierTools = [
        "Add lead to Google Sheet", "Draft message with Zapier AI", "Send Gmail email", "Add Notion comment",
        "Add row to Airtable", "Post message in Discord",
    ]

    static var writer: String {
        String(
            localized: "This Mac (writer)", defaultValue: "This Mac",
            comment: "Connected apps: the built-in model named in the footer")
    }

    static var connected: ConnectedAppsState {
        ConnectedAppsState(
            google: .connected("anna.nowak@brightline.example"), calendar: .allowed, reminders: .allowed,
            jira: .connected("brightline.atlassian.net"), linear: .connected(""),
            zapier: ConnectedAppsState.Zapier(tools: zapierTools, offered: 6, total: 6),
            webhooks: [
                ConnectedAppsState.Webhook(id: "1", name: "Sales Zap", maskedAddress: "https://hooks.example/…1")
            ], writer: writer)
    }

    private static func changed(_ change: (inout ConnectedAppsState) -> Void) -> ConnectedAppsState {
        var state = connected
        change(&state)
        return state
    }

    // MARK: page

    /// The page as the main window will show it: the pane title above the pane, on the window's colour.
    private struct Page: View {
        let state: ConnectedAppsState
        var showsTools = false

        @Environment(\.lintelTextSize) private var textSize

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: ConnectedAppsPane.title)
                    .font(textSize.paneTitleFont)
                    .foregroundStyle(LintelBrand.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, SettingsHost.titleSpacing)
                    .padding(.top, SettingsHost.topInset)
                ConnectedAppsPane(state: state, showsTools: showsTools)
            }
            .frame(maxWidth: SettingsLayout.formColumnWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, SettingsLayout.formSideMargin)
            .background(LintelBrand.windowBackground)
        }
    }

    private static func state(
        _ id: String, _ summary: String, _ content: ConnectedAppsState, showsTools: Bool = false
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: window) {
            AnyView(Page(state: content, showsTools: showsTools))
        }
    }

    private static var page: GalleryScene {
        GalleryScene(
            id: pageID, title: "Settings → Connected apps",
            states: [
                state(
                    "connected",
                    "Stage 1 apps connected: Email and calendar (Google, Calendar, Reminders), Work tools (Jira Cloud, Linear), Automations (Zapier, one webhook, Add Webhook), the footer and \"Missing an app?\".",
                    connected),
                state(
                    "not-connected",
                    "First visit: nothing is connected, Reminders are not asked yet, no webhook.",
                    changed {
                        $0.google = .notConnected
                        $0.reminders = .notAsked
                        $0.calendar = .notAsked
                        $0.jira = .notConnected
                        $0.linear = .notConnected
                        $0.zapier = nil
                        $0.webhooks = []
                    }),
                state(
                    "sign-in-expired",
                    "The Google sign-in expired (Sign In Again), Jira is not connected, Reminders access is off (Open System Settings).",
                    changed {
                        $0.google = .signInExpired("anna.nowak@brightline.example")
                        $0.jira = .notConnected
                        $0.reminders = .off
                    }),
                state(
                    "automations",
                    "Zapier's tool list open with the cap note (40 of 46 offered) and three webhooks.",
                    changed {
                        $0.zapier = ConnectedAppsState.Zapier(tools: zapierTools, offered: 40, total: 46)
                        $0.webhooks = ["Sales Zap", "Pipeline alerts", "n8n: CRM sync"].enumerated().map {
                            ConnectedAppsState.Webhook(
                                id: "\($0.offset)", name: $0.element,
                                maskedAddress: "https://hooks.example/…\($0.offset + 1)")
                        }
                    }, showsTools: true),
            ])
    }
}
#endif
