import AppKit
import LintelConnectors
import LintelKit
import LintelUI
import SwiftUI

/// The "Connected apps" card of Settings (`PluginContext.makeConnectedApps`): a whole section of the pane that holds
/// the actions card. Drawing it asks no app and no browser; while the pane is active it reads what is stored.
struct ConnectedAppsCard: View {
    let model: ConnectedAppsModel
    /// `false` while the pane's plugin is off: nothing is read, the Keychain included.
    var isActive = true

    var body: some View {
        Section {
            ConnectedMailRow()
            ConnectedCalendarRow(access: model.calendar)
                .task(id: isActive) {
                    guard isActive else { return }
                    await model.readCalendar()
                }
                // Access is given in System Settings, so it is read again on the way back.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
                    _ in
                    guard isActive else { return }
                    Task { await model.readCalendar() }
                }
            ForEach(model.accounts, id: \.connectorID) { screen in
                ConnectedAccountRows(screen: screen, isActive: isActive)
            }
        } header: {
            Text("Connected apps", comment: "Settings pane title: the apps Lintel may act in")
                .settingsSectionHeader()
        }
    }
}

/// Mail needs no sign-in: it gets drafts.
private struct ConnectedMailRow: View {
    var body: some View {
        let name = String(localized: "Mail (connected app)", defaultValue: "Mail", comment: "Connected apps: the row")
        let help = String(localized: "Email drafts", comment: "Connected apps: what Lintel uses the mail app for")
        let state = String(
            localized: "Ready (mail)", defaultValue: "Ready", comment: "Connected apps: the mail app can be used")
        ConnectedAppRow(
            tile: .symbol("envelope"), name: name, help: help, spoken: [name, help, state].joined(separator: ", ")
        ) {
            Text(verbatim: state).settingsValue().accessibilityHidden(true)
        }
    }
}

private struct ConnectedCalendarRow: View {
    /// `nil` while it is not read: the row then says no state.
    let access: CalendarAccess?

    var body: some View {
        // The connector's own words, as the cards and the menus name it.
        let copy = CalendarOnThisMacConnector.descriptor.copy
        let name = String(localized: copy.name)
        let help = copy.help.map { String(localized: $0) }
        ConnectedAppRow(
            tile: .symbol("calendar"), name: name, help: help,
            spoken: [name, help, state].compactMap(\.self).joined(separator: ", ")
        ) {
            switch access {
            case .allowed?, .notAsked?:
                Text(verbatim: state ?? "").settingsValue().accessibilityHidden(true)
            case .denied?, .unavailable?:
                ConnectedAppStatusLabel(tone: .attention, text: state ?? "").accessibilityHidden(true)
            case nil:
                EmptyView()
            }
        }
    }

    private var state: String? {
        switch access {
        case .allowed?:
            String(
                localized: "Allowed (calendar)", defaultValue: "Allowed",
                comment: "Connected apps: Lintel may add events to the calendar of this Mac")
        case .notAsked?:
            String(localized: "Not asked yet", comment: "Permission state: macOS has not asked the user yet")
        case .denied?, .unavailable?:
            String(localized: "Off", comment: "Connected apps: macOS access is refused")
        case nil:
            nil
        }
    }
}

/// The rows of one account: the account itself and, while it is connected, the picked target.
struct ConnectedAccountRows: View {
    let screen: ConnectedAccountScreen
    let isActive: Bool

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        accountRow
            // "Connect" on a task card asks for this row.
            .lintelSettingsAnchor(WorkspaceRoute.Kind.showConnectedApp)
            .task(id: isActive) {
                guard isActive else { return }
                await screen.account.follow()
            }
            .sheet(
                isPresented: Binding(
                    get: { screen.window != nil },
                    set: { isShown in
                        if !isShown, screen.window != nil { screen.close() }
                    })
            ) {
                ConnectedAccountWindow(screen: screen)
            }
        if case .connected(_, let target) = screen.row, target != nil || screen.warning == nil {
            targetRow(target)
        }
    }

    private var accountRow: some View {
        ConnectedAppRow(
            tile: .symbol(screen.copy.symbol), name: screen.copy.name, help: help, warning: screen.warning,
            spoken: [screen.copy.name, help, screen.warning, state].compactMap(\.self).joined(separator: ", ")
        ) {
            trailing
        }
    }

    private var help: String {
        switch screen.row {
        case .notConnected: screen.copy.help
        case .connected(let account, _):
            account.place.isEmpty ? account.address : "\(account.address) · \(account.place)"
        case .expired: ConnectedAccountWords.signedOutHelp
        }
    }

    private var state: String? {
        switch screen.row {
        case .notConnected: ConnectedAccountWords.notConnected
        case .connected: screen.warning == nil ? ConnectedAccountWords.connected : nil
        // Its warning says it.
        case .expired: nil
        }
    }

    @ViewBuilder private var trailing: some View {
        let name = screen.copy.name
        switch screen.row {
        case .notConnected:
            ConnectedAppsButton(title: ConnectedAccountWords.connect, app: name) { screen.askToConnect() }
                .disabled(!screen.canSignIn)
        case .connected:
            if screen.warning == nil {
                Text(verbatim: ConnectedAccountWords.connected).settingsValue().accessibilityHidden(true)
                ConnectedAppsButton(title: ConnectedAccountWords.disconnect, app: name) { screen.askToDisconnect() }
                    .disabled(screen.isBusy)
            } else {
                // The list may not come for as long as there is no network: the way out is beside it.
                if !screen.triesDisconnectAgain { quietDisconnect }
                ConnectedAppsButton(title: ConnectSheetWords.tryAgain, app: name) { Task { await screen.retry() } }
                    .disabled(screen.isBusy)
            }
        case .expired:
            quietDisconnect
            ConnectedAppsButton(title: ConnectedAccountWords.signInAgain, app: name) {
                Task { await screen.signInAgain() }
            }
            .disabled(!screen.canSignIn)
        }
    }

    private var quietDisconnect: some View {
        ConnectedAppsButton(title: ConnectedAccountWords.disconnect, kind: .plain, app: screen.copy.name) {
            screen.askToDisconnect()
        }
        .disabled(screen.isBusy)
    }

    private func targetRow(_ target: AccountTarget?) -> some View {
        SettingsRowLayout(textSize: textSize) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: screen.copy.targetLabel).font(textSize.lintelFont(.body))
                Text(verbatim: target == nil ? screen.copy.noTargetHelp : screen.copy.targetHelp)
                    .settingsExplanation()
            }
            .settingsRowLabel()
            ConnectedAppsButton(
                title: target?.title ?? ConnectedAccountWords.choose, trailingSymbol: "chevron.up.chevron.down",
                app: screen.copy.targetLabel
            ) { Task { await screen.changeTarget() } }
            .disabled(screen.isBusy)
        }
        .accessibilityElement(children: .contain)
    }
}

/// The window over the pane. It keeps what it drew last, so it does not empty while it closes.
struct ConnectedAccountWindow: View {
    let screen: ConnectedAccountScreen
    @State private var shown: ConnectedAccountScreen.Window? = nil

    var body: some View {
        Group {
            if let window = screen.window ?? shown {
                ConnectedAccountSheet(
                    window: window, copy: screen.copy, listProblem: screen.listProblem, isBusy: screen.isBusy
                ) { intent in Task { await screen.perform(intent) } }
            }
        }
        .onChange(of: screen.window, initial: true) { _, window in
            if let window { shown = window }
        }
    }
}
