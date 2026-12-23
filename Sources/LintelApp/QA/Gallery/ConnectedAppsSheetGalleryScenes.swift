#if DEBUG
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scenes of the sheets of Settings → Connected apps, one scene per app and one state per phase
/// (`settings.apps.sheet.<svc>`, spec "Every screen and state of the prototype", Stage 1). Every state draws the real
/// sheet over made-up values; no browser opens, no token is stored and nothing is sent.
@MainActor enum ConnectedAppsSheetGallery {
    static let prefix = "settings.apps.sheet."

    static var scenes: [GalleryScene] {
        [google, linear, jira, zapier, webhookAdd, webhookEdit, disconnect, remove, missing]
    }

    private static let email = "anna.nowak@brightline.example"
    private static let token = "0000000000000000"

    private static func scene(_ svc: String, _ title: String, _ states: [GalleryState]) -> GalleryScene {
        GalleryScene(id: prefix + svc, title: "Connected apps → \(title)", states: states)
    }

    private static func sheet<Content: View>(
        _ id: String, _ summary: String, width: CGFloat = ConnectSheetLayout.width,
        @ViewBuilder _ content: @escaping @MainActor @Sendable () -> Content
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .sheet(width: width)) {
            // The ring stands still so a picture can settle.
            AnyView(content().environment(\.lintelRingMotion, .frozen))
        }
    }

    private static func wide<Content: View>(
        _ id: String, _ summary: String, @ViewBuilder _ content: @escaping @MainActor @Sendable () -> Content
    ) -> GalleryState {
        sheet(id, summary, width: ConnectSheetLayout.wideWidth, content)
    }

    private static func signIn(_ service: BrowserSignInSheet.Service) -> [GalleryState] {
        [
            sheet("start", "Before the browser opens: what connecting \(service.name) allows.") {
                BrowserSignInSheet(service: service, phase: .start)
            },
            sheet("waiting", "Waiting for the browser sign-in, with a link that opens it again.") {
                BrowserSignInSheet(service: service, phase: .waiting)
            },
            sheet("failed", "The sign-in failed; nothing was connected.") {
                BrowserSignInSheet(service: service, phase: .failed)
            },
        ]
    }

    private static var google: GalleryScene {
        scene(
            "google", "Google",
            signIn(.google) + [
                sheet(
                    "limit",
                    "Google's unverified app limit is full: emails open as drafts. (The prototype's Connect Microsoft is Stage 2 and left out.)"
                ) { BrowserSignInSheet(service: .google, phase: .limit) }
            ])
    }

    private static var linear: GalleryScene { scene("linear", "Linear", signIn(.linear)) }

    private static var jira: GalleryScene {
        func sheetState(
            _ id: String, _ summary: String, _ phase: JiraCloudSheet.Phase, site: String = "brightline.atlassian.net",
            filled: Bool = true
        ) -> GalleryState {
            wide(id, summary) {
                JiraCloudSheet(
                    phase: phase, site: site, email: filled ? email : "", token: filled ? token : "")
            }
        }
        return scene(
            "jira", "Jira Cloud",
            [
                sheetState("start", "Empty form: site, email, API token.", .start, site: "", filled: false),
                sheetState("checking", "Checking the token with Jira.", .checking),
                sheetState("failed", "Jira refused the email or the token.", .failed),
                sheetState(
                    "insecure", "An http address is refused.", .insecure, site: "http://brightline.atlassian.net"),
            ])
    }

    private static var zapier: GalleryScene {
        scene(
            "zapier", "Zapier",
            [
                wide(
                    "start",
                    "Managed mode: paste the connection token from the server settings; a card asks Zapier for fields, which can use plan tasks."
                ) { ZapierTokenSheet(phase: .start) },
                wide("failed", "Zapier refused the token; nothing was connected.") {
                    ZapierTokenSheet(phase: .failed, token: token)
                },
                wide("connected", "Connected: how many tools are offered and how many are over the cap of 40.") {
                    ZapierTokenSheet(phase: .connected(offered: 40, hidden: 6))
                },
            ])
    }

    private static var webhookAdd: GalleryScene {
        func sheetState(
            _ id: String, _ summary: String, _ phase: WebhookSheet.Phase, address: String = "https://hooks.example/abc",
            name: String = "Sales Zap"
        ) -> GalleryState {
            wide(id, summary) { WebhookSheet(mode: .add, phase: phase, name: name, address: address) }
        }
        return scene(
            "webhook", "Add a webhook",
            [
                sheetState("start", "Empty form and what leaves the Mac.", .start, address: "", name: ""),
                sheetState("insecure", "An http address is refused.", .insecure, address: "http://hooks.example/abc"),
                sheetState("testing", "The test request is running.", .testing),
                sheetState("tested", "The address answered the test; nothing from meetings was sent.", .tested),
                sheetState("failed", "The address did not answer the test.", .failed),
            ])
    }

    private static var webhookEdit: GalleryScene {
        func sheetState(_ id: String, _ summary: String, _ phase: WebhookSheet.Phase) -> GalleryState {
            wide(id, summary) {
                WebhookSheet(
                    mode: .edit(maskedAddress: "https://hooks.example/•••••••"), phase: phase, name: "Pipeline alerts")
            }
        }
        return scene(
            "webhook-edit", "Edit a webhook",
            [
                sheetState("start", "Edit: the address stays in the Keychain, masked; Remove, Test, Done.", .start),
                sheetState("testing", "The test request is running.", .testing),
                sheetState("tested", "The address answered the test.", .tested),
                sheetState("failed", "The address did not answer.", .failed),
            ])
    }

    private static func confirmation(
        _ confirmation: DestructiveConfirmation, _ id: String, _ summary: String
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .sheet(width: 380)) {
            AnyView(
                ConfirmSheet(
                    prompt: confirmation.prompt, detail: confirmation.detail,
                    confirmTitle: confirmation.confirmTitle, onConfirm: {}, onCancel: {}))
        }
    }

    private static var disconnect: GalleryScene {
        scene(
            "disconnect", "Disconnect an app",
            [
                confirmation(
                    ConnectedAppsConfirmations.disconnectGoogle(address: email), "google",
                    "Disconnect Google: Cancel is the default button."),
                confirmation(
                    ConnectedAppsConfirmations.disconnectLinear, "linear", "Disconnect Linear (a proposal)."),
                confirmation(
                    ConnectedAppsConfirmations.disconnectZapier, "zapier", "Disconnect Zapier (a proposal)."),
            ])
    }

    private static var remove: GalleryScene {
        scene(
            "remove", "Remove Jira or a webhook",
            [
                confirmation(
                    ConnectedAppsConfirmations.removeJira, "jira", "Remove Jira: Cancel is the default button."),
                confirmation(
                    ConnectedAppsConfirmations.removeWebhook(name: "Sales Zap"), "webhook",
                    "Remove a webhook (a proposal)."),
            ])
    }

    private static var missing: GalleryScene {
        scene(
            "missing", "Missing an app?",
            [
                sheet(
                    "start", "Opens a problem report, subject \"Missing app:\"; nothing about the user is added."
                ) { MissingAppSheet() }
            ])
    }
}
#endif
