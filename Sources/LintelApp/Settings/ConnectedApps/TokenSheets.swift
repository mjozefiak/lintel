import LintelUI
import SwiftUI

/// "Connect Jira" (prototype `svc=jira`, Cloud only: Jira Data Center is Stage 2, so the prototype's Cloud / Data
/// Center switch is not here).
struct JiraCloudSheet: View {
    enum Phase: Equatable, Sendable {
        case start, checking, failed, insecure
    }

    let phase: Phase
    var perform: (ConnectSheetIntent) -> Void = { _ in }

    @State private var site: String
    @State private var email: String
    @State private var token: String

    init(
        phase: Phase, site: String = "", email: String = "", token: String = "",
        perform: @escaping (ConnectSheetIntent) -> Void = { _ in }
    ) {
        self.phase = phase
        self.perform = perform
        _site = State(initialValue: site)
        _email = State(initialValue: email)
        _token = State(initialValue: token)
    }

    var body: some View {
        ConnectSheetFrame(
            title: String(localized: "Connect Jira", comment: "Connect sheet title for Jira (declined in Polish)"),
            width: ConnectSheetLayout.wideWidth, tile: .symbol("ticket")
        ) {
            ConnectSheetField(
                label: String(localized: "Site", comment: "Connect Jira: the site field"),
                placeholder: "yourcompany.atlassian.net", isRefused: phase == .insecure, text: $site)
            ConnectSheetField(
                label: String(localized: "Email", comment: "Connect Jira: the account email field"),
                placeholder: "", isRefused: phase == .failed, text: $email)
            ConnectSheetField(
                label: String(localized: "API token", comment: "Connect Jira: the token field"),
                placeholder: "", isSecure: true, isRefused: phase == .failed, text: $token)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                ConnectedAppsLink(
                    title: String(localized: "Create a token…", comment: "Connect Jira: opens Atlassian's token page")
                ) { perform(.createToken) }
                ConnectSheetText(
                    text: String(
                        localized: "in your Atlassian account.", comment: "Connect Jira: after \"Create a token…\""),
                    secondary: true)
            }
            message
            ConnectSheetLine(
                symbol: "lock.fill",
                text: String(
                    localized: """
                        Your token goes into your keychain. Lintel uses it to check your account, to show choices on \
                        a card and to create the tickets you approve.
                        """,
                    comment: "Connect Jira: where the token is kept"))
        } actions: {
            ConnectedAppsButton(title: ConnectSheetWords.cancel, shortcut: .cancelAction) { perform(.cancel) }
            ConnectedAppsButton(title: ConnectSheetWords.connect, kind: .primary, shortcut: .defaultAction) {
                perform(.connectJira(site: site, email: email, token: token))
            }
            .disabled(phase == .checking)
        }
    }

    @ViewBuilder private var message: some View {
        switch phase {
        case .start:
            EmptyView()
        case .checking:
            ConnectSheetWait(
                title: String(localized: "Checking with Jira…", comment: "Connect Jira: the sign-in is being checked"))
        case .insecure:
            ConnectSheetNotice(
                kind: .error,
                title: String(
                    localized: "This address isn’t secure", comment: "Connect sheet: the address is not https"),
                detail: String(
                    localized: "Lintel connects only over https://. Use an address that starts with https://.",
                    comment: "Connect sheet: why a plain http address is refused"))
        case .failed:
            ConnectSheetNotice(
                kind: .error,
                title: String(localized: "Jira didn’t accept this", comment: "Connect Jira: the sign-in was refused"),
                detail: String(
                    localized: "Check the email and the token. Nothing was connected.",
                    comment: "Connect Jira: what to check"))
        }
    }
}

/// "Connect Zapier", managed mode (owner 2026-12-19: the managed server is signed in with the connection token copied
/// from its settings and kept in the Keychain; OAuth was not tried, LIN-84).
///
/// Iteration 5 draws only OAuth and a secret-link variant, both "pending step 0.3". This is the secret-link layout with
/// the token; its two sentences about the token and about the plan's tasks are proposals for the owner.
struct ZapierTokenSheet: View {
    enum Phase: Equatable, Sendable {
        case start, failed
        /// Connected, with the number of tools offered and left out.
        case connected(offered: Int, hidden: Int)
    }

    let phase: Phase
    var perform: (ConnectSheetIntent) -> Void = { _ in }

    @State private var token: String

    init(phase: Phase, token: String = "", perform: @escaping (ConnectSheetIntent) -> Void = { _ in }) {
        self.phase = phase
        self.perform = perform
        _token = State(initialValue: token)
    }

    var body: some View {
        ConnectSheetFrame(title: title, width: ConnectSheetLayout.wideWidth, tile: .symbol("powerplug")) {
            content
        } actions: {
            if case .connected = phase {
                ConnectedAppsButton(title: ConnectSheetWords.done, kind: .primary, shortcut: .defaultAction) {
                    perform(.done)
                }
            } else {
                ConnectedAppsButton(title: ConnectSheetWords.cancel, shortcut: .cancelAction) { perform(.cancel) }
                ConnectedAppsButton(title: ConnectSheetWords.connect, kind: .primary, shortcut: .defaultAction) {
                    perform(.connectZapier(token: token))
                }
            }
        }
    }

    private var title: String {
        if case .connected = phase {
            return String(localized: "Zapier is connected", comment: "Connect Zapier: the title after connecting")
        }
        return String(localized: "Connect \("Zapier")", comment: "Connect sheet title; the app's name")
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .connected(let offered, let hidden):
            ConnectSheetText(
                text: String(
                    localized: "\(offered) tools are offered, \(hidden) are not (the limit is 40 per app).",
                    comment: "Connect Zapier: how many tools are offered and how many are not"))
        case .start, .failed:
            ConnectSheetText(
                text: String(
                    localized:
                        "Paste your Zapier connection token. Anyone with this token can run your actions, so treat it like a password. Lintel keeps it in your keychain.",
                    comment: "Connect Zapier: what the token is"))
            ConnectSheetField(
                label: String(localized: "Token", comment: "Connect Zapier: the token field"),
                placeholder: "", isSecure: true, isRefused: phase == .failed, text: $token)
            if phase == .failed {
                ConnectSheetNotice(
                    kind: .error,
                    title: String(
                        localized: "Zapier didn’t accept this token", comment: "Connect Zapier: the token was refused"),
                    detail: String(
                        localized: "Copy it again from your MCP settings. Nothing was connected.",
                        comment: "Connect Zapier: what to do about a refused token"))
            }
            ConnectSheetLine(
                symbol: "info.circle",
                text: String(
                    localized: """
                        Opening a Zapier card asks Zapier for its fields, which can use tasks from your Zapier \
                        plan.
                        """,
                    comment: "Connect Zapier: the plan's tasks may be used"))
        }
    }
}
