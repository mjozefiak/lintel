import LintelUI
import SwiftUI

/// Settings → Connected apps (spec `2026-12-09-post-meeting-actions`; prototype iteration 5 `screen=apps` plus the
/// Reminders row of iteration 6): where Lintel may act after a meeting and how to disconnect. It draws a
/// `ConnectedAppsState` and reports every button as a `ConnectedAppsIntent`. It is not in the Settings sidebar yet.
struct ConnectedAppsPane: View {
    let state: ConnectedAppsState
    var perform: (ConnectedAppsIntent) -> Void = { _ in }
    /// Whether the Zapier tool list is open (the "Show tools" link).
    @State private var showsTools: Bool

    @Environment(\.lintelTextSize) private var textSize

    init(
        state: ConnectedAppsState, showsTools: Bool = false,
        perform: @escaping (ConnectedAppsIntent) -> Void = { _ in }
    ) {
        self.state = state
        self.perform = perform
        _showsTools = State(initialValue: showsTools)
    }

    static var title: String {
        String(localized: "Connected apps", comment: "Settings pane title: the apps Lintel may act in")
    }

    var body: some View {
        Form {
            Section {
                googleRow
                calendarRow
                remindersRow
            } header: {
                VStack(alignment: .leading, spacing: 12) {
                    Text(
                        "After a meeting, Lintel prepares emails, invites and tickets in these apps. Nothing is sent until you approve it.",
                        comment: "Connected apps: the sentence under the title"
                    )
                    .font(textSize.font(.body))
                    .foregroundStyle(LintelBrand.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    Text("Email and calendar", comment: "Connected apps: group title")
                        .settingsSectionHeader()
                }
            }
            Section {
                jiraRow
                linearRow
            } header: {
                Text("Work tools", comment: "Connected apps: group title").settingsSectionHeader()
            }
            Section {
                zapierRow
                ForEach(state.webhooks) { webhookRow($0) }
                addWebhookRow
            } header: {
                Text("Automations", comment: "Connected apps: group title").settingsSectionHeader()
            } footer: {
                footer
            }
        }
        .formStyle(.grouped)
        .lintelFormSurfaces()
    }

    // MARK: rows

    private func row<Trailing: View, Below: View>(
        _ tile: ConnectedAppTile.Content, name: String, help: String?,
        @ViewBuilder trailing: () -> Trailing, @ViewBuilder below: () -> Below
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                ConnectedAppTile(content: tile)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).font(textSize.font(.body, weight: .semibold))
                    if let help {
                        Text(verbatim: help)
                            .font(textSize.font(.callout))
                            .foregroundStyle(LintelBrand.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                trailing()
            }
            below()
        }
        .accessibilityElement(children: .contain)
    }

    private func row<Trailing: View>(
        _ tile: ConnectedAppTile.Content, name: String, help: String?, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        row(tile, name: name, help: help, trailing: trailing, below: { EmptyView() })
    }

    @ViewBuilder private func accountTrailing(
        _ account: ConnectedAppsState.Account, app: ConnectedApp, removes: Bool = false
    ) -> some View {
        switch account {
        case .notConnected:
            ConnectedAppStatusLabel(tone: .neutral, text: Self.notConnected)
            ConnectedAppsButton(title: Self.connect, app: app.name) { perform(.connect(app)) }
        case .connected:
            ConnectedAppStatusLabel(tone: .ok, text: Self.connected)
            ConnectedAppsButton(title: removes ? Self.remove : Self.disconnect, app: app.name) {
                perform(.disconnect(app))
            }
        case .signInExpired:
            ConnectedAppStatusLabel(
                tone: .attention,
                text: String(localized: "Sign in again", comment: "Connected apps: the sign-in expired (status)"))
            ConnectedAppsButton(
                title: String(localized: "Sign In Again", comment: "Connected apps: button after an expired sign-in"),
                app: app.name
            ) { perform(.signInAgain(app)) }
        }
    }

    private var googleRow: some View {
        let help: String
        switch state.google {
        case .notConnected:
            help = String(
                localized: "Sends the emails and invites you approve",
                comment: "Connected apps: Google row help while not connected")
        case .connected(let address), .signInExpired(let address):
            help = String(
                localized: "\(address) · sends the emails and invites you approve",
                comment: "Connected apps: Google row help with the account address")
        }
        return row(.letters("G"), name: ConnectedApp.google.name, help: help) {
            accountTrailing(state.google, app: .google)
        }
    }

    private var calendarRow: some View {
        row(
            .symbol("calendar"), name: ConnectedApp.calendar.name,
            help: String(
                localized: "Events just for you, without guests",
                comment: "Connected apps: Apple Calendar row help")
        ) {
            macTrailing(state.calendar, app: .calendar)
        }
    }

    private var remindersRow: some View {
        let help: String =
            switch state.reminders {
            case .notAsked:
                String(
                    localized: "Not asked yet. macOS asks when you approve your first reminder.",
                    comment: "Connected apps: Reminders row help before macOS asked")
            case .allowed:
                String(
                    localized: "Lintel adds a reminder only when you approve it.",
                    comment: "Connected apps: Reminders row help while allowed")
            case .off:
                String(
                    localized: "Access is off. Lintel can’t add reminders until you allow it.",
                    comment: "Connected apps: Reminders row help while access is refused")
            }
        return row(.symbol("checklist"), name: ConnectedApp.reminders.name, help: help) {
            macTrailing(state.reminders, app: .reminders)
        }
    }

    @ViewBuilder private func macTrailing(_ access: ConnectedAppsState.MacAccess, app: ConnectedApp) -> some View {
        switch access {
        case .notAsked:
            ConnectedAppStatusLabel(
                tone: .neutral,
                text: String(localized: "Not asked yet", comment: "Permission state: macOS has not asked the user yet"))
        case .allowed:
            ConnectedAppStatusLabel(tone: .ok, text: String(localized: "Allowed", comment: "Permission state"))
        case .off:
            ConnectedAppStatusLabel(
                tone: .attention,
                text: String(localized: "Off", comment: "Connected apps: macOS access is refused"))
            ConnectedAppsButton(
                title: String(
                    localized: "Open System Settings", comment: "Settings banner button: opens a permission's page"),
                symbol: "arrow.up.forward.square", app: app.name
            ) { perform(.openSystemSettings(app)) }
        }
    }

    private var jiraRow: some View {
        let help: String
        switch state.jira {
        case .notConnected:
            help = String(
                localized: "Jira Cloud · your token goes into your keychain",
                comment: "Connected apps: Jira row help while not connected")
        case .connected(let site), .signInExpired(let site):
            help = String(
                localized: "\(site) · your token is kept in your keychain",
                comment: "Connected apps: Jira row help with the site")
        }
        return row(.letters("J"), name: ConnectedApp.jira.name, help: help) {
            accountTrailing(state.jira, app: .jira, removes: true)
        }
    }

    private var linearRow: some View {
        row(
            .letters("L"), name: ConnectedApp.linear.name,
            help: String(
                localized: "Through Linear’s own connector", comment: "Connected apps: Linear row help")
        ) {
            accountTrailing(state.linear, app: .linear)
        }
    }

    @ViewBuilder private var zapierRow: some View {
        if let zapier = state.zapier {
            row(.letters("Z"), name: ConnectedApp.zapier.name, help: nil) {
                ConnectedAppStatusLabel(tone: .ok, text: Self.connected)
                ConnectedAppsButton(
                    title: String(
                        localized: "Manage…",
                        comment: "Settings → Apps: button that lists the apps hidden from suggestions"),
                    app: ConnectedApp.zapier.name
                ) { perform(.manage(.zapier)) }
            } below: {
                zapierTools(zapier)
            }
        } else {
            row(.letters("Z"), name: ConnectedApp.zapier.name, help: nil) {
                accountTrailing(.notConnected, app: .zapier)
            }
        }
    }

    private func zapierTools(_ zapier: ConnectedAppsState.Zapier) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(
                    "\(zapier.offered) of \(zapier.total) tools offered",
                    comment: "Connected apps: how many Zapier tools are offered; offered, listed"
                )
                .foregroundStyle(LintelBrand.secondaryText)
                Text(verbatim: "·").foregroundStyle(LintelBrand.secondaryText).accessibilityHidden(true)
                ConnectedAppsLink(
                    title: showsTools
                        ? String(localized: "Hide tools", comment: "Connected apps: folds the Zapier tool list")
                        : String(localized: "Show tools", comment: "Connected apps: opens the Zapier tool list")
                ) { showsTools.toggle() }
            }
            .font(textSize.font(.callout))
            if showsTools {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(zapier.tools, id: \.self) { tool in
                        // The vendor's title is server text: quoted as the language does it and drawn verbatim.
                        Text(
                            verbatim: String(
                                localized: "“\(tool)”", comment: "Connected apps: a Zapier tool's name, quoted")
                        )
                        .font(textSize.font(.callout))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if zapier.total > zapier.offered {
                        let hidden = zapier.total - zapier.offered
                        Label {
                            Text(
                                "\(hidden) tools aren’t offered: Lintel offers at most 40 per app. The ones you enabled in Zapier come first.",
                                comment: "Connected apps: the tool cap note; the number is the tools left out"
                            )
                            .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "info.circle")
                        }
                        .font(textSize.font(.callout))
                        .foregroundStyle(LintelBrand.secondaryText)
                    }
                }
            }
        }
        // Under the row's text, past the tile.
        .padding(.leading, 28 * textSize.scale + 10)
    }

    private func webhookRow(_ webhook: ConnectedAppsState.Webhook) -> some View {
        row(
            .symbol("arrow.up.forward"), name: webhook.name,
            help: String(
                localized: "\(webhook.maskedAddress) · sends the card’s fields, title, date, quote and speaker",
                comment: "Connected apps: a webhook row; the masked address")
        ) {
            ConnectedAppStatusLabel(
                tone: .ok,
                text: String(
                    localized: "Ready (webhook)", defaultValue: "Ready",
                    comment: "Connected apps: a webhook that can be used"))
            ConnectedAppsButton(
                title: String(localized: "Edit…", comment: "Layouts window: opens the layout in the editor"),
                app: webhook.name
            ) { perform(.editWebhook(webhook.id)) }
        }
    }

    private var addWebhookRow: some View {
        row(
            .symbol("plus"),
            name: String(localized: "Your own automation", comment: "Connected apps: the row that adds a webhook"),
            help: String(
                localized: "Zapier, Make, n8n or any HTTPS address. Cards can be sent there after you click.",
                comment: "Connected apps: what a webhook can be")
        ) {
            ConnectedAppsButton(
                title: String(localized: "Add Webhook…", comment: "Connected apps: button that adds a webhook")
            ) { perform(.addWebhook) }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            ConnectedAppsLink(
                title: String(
                    localized: "Missing an app? Tell us which one.", comment: "Connected apps: link under the list")
            ) { perform(.missingApp) }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                LintelMark(ring: LintelBrand.secondaryText, small: true)
                    .frame(width: 13 * textSize.scale, height: 13 * textSize.scale)
                Text(
                    "Actions are found by: \(state.writer). Change it in Settings → Meetings.",
                    comment: "Connected apps: footer; the writer's name, such as This Mac"
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.secondaryText)
        }
    }

    // MARK: words

    private static var connected: String {
        String(localized: "Connected", comment: "Connected apps: status of a connected app")
    }
    private static var notConnected: String {
        String(localized: "Not connected", comment: "Connected apps: status of an app that is not connected")
    }
    private static var connect: String {
        String(localized: "Connect…", comment: "Connected apps: button that opens the connect sheet")
    }
    private static var disconnect: String {
        String(localized: "Disconnect", comment: "Connected apps: button that disconnects an account")
    }
    private static var remove: String {
        String(localized: "Remove", comment: "Button that removes the selected ignored app")
    }
}
