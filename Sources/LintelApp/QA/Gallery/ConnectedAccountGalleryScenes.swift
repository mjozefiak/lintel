#if DEBUG
import LintelConnectors
import LintelUI
import SwiftUI

/// DEBUG only: the "Connected apps" card with the Linear account and its windows (`settings.connected-account`). Every
/// state draws the REAL card or window over a pretend account; nothing is read, no browser opens, nothing is sent and
/// every name is made up.
@MainActor enum ConnectedAccountGallery {
    static let cardID = "settings.connected-account"
    static let windowID = "settings.connected-account.window"

    static var scenes: [GalleryScene] { [card, windows] }

    private static let anna = ConnectedAccount(address: "anna@brightline.example", place: "brightline")
    private static let longAccount = ConnectedAccount(
        address: "anna.maria.kowalska-wisniewska@brightline-partners-international.example",
        place: "brightline-partners-international")
    private static let design = AccountTarget(id: "des", title: "Design (DES)")
    private static let longTeam = AccountTarget(
        id: "dsa", title: "Design system and accessibility for every product of the company (DSA)")
    private static let teams = [
        design, AccountTarget(id: "pro", title: "Product (PRO)"), AccountTarget(id: "sal", title: "Sales (SAL)"),
    ]
    private static let twelveTeams =
        teams
        + [
            "Support (SUP)", "Marketing (MKT)", "Finance (FIN)", "People (PPL)", "Legal (LEG)", "Data (DAT)",
            "Mobile (MOB)", "Web (WEB)", "Operations (OPS)",
        ].map { AccountTarget(id: $0, title: $0) }

    /// The page's column in the narrowest window (600 pt) beside the sidebar at the largest text.
    private static let narrowWidth: CGFloat = 316

    // MARK: The card

    private static func cardState(
        _ id: String, _ summary: String, _ state: AccountState, problem: AccountProblem? = nil,
        disconnecting: Bool = false,
        width: CGFloat = SettingsLayout.formColumnWidth + 2 * SettingsLayout.formSideMargin
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: width)) {
            let screen = ConnectedAccountScreen(
                connectorID: LinearConnector.descriptor.id,
                account: GalleryAccount(state: state, problem: problem), copy: .linear)
            if disconnecting { screen.showAsFailedDisconnect() }
            let model = ConnectedAppsModel(accounts: [screen], calendar: .allowed) { .allowed }
            return AnyView(
                SettingsPane { ConnectedAppsCard(model: model, isActive: false) }
                    .frame(maxWidth: SettingsLayout.formColumnWidth)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, SettingsLayout.formSideMargin)
                    .background(LintelBrand.windowBackground))
        }
    }

    private static var card: GalleryScene {
        GalleryScene(
            id: cardID, title: "Settings → Meetings → Connected apps",
            states: [
                cardState("not-connected", "Mail, Calendar on this Mac and Linear with Connect…", .notConnected),
                cardState(
                    "connected", "Linear connected: the account, Disconnect and the picked team.",
                    .connected(anna, design)),
                cardState(
                    "no-team", "Connected, no team picked (also after Later or Close): the team row says Choose…",
                    .connectedWithoutTarget(anna)),
                cardState("expired", "The sign-in expired: the cards wait; Sign In Again.", .expired(anna)),
                cardState(
                    "list-failed", "The teams could not be read: the account stays, Try Again.",
                    .connectedWithoutTarget(anna), problem: .offline),
                cardState(
                    "disconnect-failed", "Disconnect did not work: the account and team stay, Try Again.",
                    .connected(anna, design), problem: .other, disconnecting: true),
                cardState(
                    "long-names", "A long email address and a long team name.", .connected(longAccount, longTeam)),
                cardState(
                    "narrow", "The narrowest window: the controls go under the labels, nothing is cut.",
                    .connected(longAccount, longTeam), width: narrowWidth),
                cardState(
                    "narrow-expired", "The narrowest window, the sign-in expired: both buttons whole, under the label.",
                    .expired(anna), width: narrowWidth),
                cardState(
                    "narrow-list-failed", "The narrowest window, the teams could not be read: both buttons whole.",
                    .connectedWithoutTarget(anna), problem: .offline, width: narrowWidth),
            ])
    }

    // MARK: The windows

    private static func windowState(
        _ id: String, _ summary: String, _ window: ConnectedAccountScreen.Window
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .sheet(width: ConnectSheetLayout.width)) {
            // The ring stands still so a picture can settle.
            AnyView(
                ConnectedAccountSheet(window: window, copy: .linear)
                    .environment(\.lintelRingMotion, .frozen))
        }
    }

    private static var windows: GalleryScene {
        GalleryScene(
            id: windowID, title: "Settings → Meetings → Connected apps → windows",
            states: [
                windowState("consent", "What Lintel uses the account for, before the browser opens.", .consent),
                windowState("waiting", "Waiting for the browser, with a link that opens it again.", .waiting),
                windowState("failed", "Linear did not confirm the sign-in.", .failed(.refused)),
                windowState("offline", "No internet connection.", .failed(.offline)),
                windowState("unfinished", "Nobody came back from the browser.", .failed(.closedOrTimedOut)),
                windowState("port", "Another program holds the port.", .failed(.portInUse(47_821))),
                windowState("choose", "Several teams, none marked: Next is off.", .choosing(teams, markedID: nil)),
                windowState("chosen", "A team is marked.", .choosing(teams, markedID: design.id)),
                windowState("twelve-teams", "From eight the list scrolls.", .choosing(twelveTeams, markedID: nil)),
                windowState(
                    "long-team", "A long team name wraps.", .choosing([longTeam, design], markedID: longTeam.id)),
                windowState("no-team", "An account without a team. Not an error.", .choosing([], markedID: nil)),
                windowState("disconnect", "The question before disconnecting; Return does nothing.", .disconnect),
            ])
    }
}

/// An account that stands where the scene put it.
@Observable
private final class GalleryAccount: AccountModel {
    let state: AccountState
    let problem: AccountProblem?
    let isBusy = false
    let canConnect = true
    let writesOnlyToTestTarget = false

    init(state: AccountState, problem: AccountProblem?) {
        self.state = state
        self.problem = problem
    }

    func load() async {}
    func follow() async {}
    func connect() async {}
    func reconnect() async {}
    func reopenBrowser() async {}
    func cancel() {}
    func changeTarget() async {}
    func chooseTarget(_ id: String) async {}
    func disconnect() async {}
}
#endif
