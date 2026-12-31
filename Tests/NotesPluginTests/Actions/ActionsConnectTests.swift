import LintelKit
import Testing

@testable import NotesPlugin

/// Where "Connect" and "Sign In Again" of a card lead.
@MainActor
@Suite("Notes: the way from a card to its app's account", .timeLimit(.minutes(1)))
struct ActionsConnectTests {
    @Test("both ask for the account's place of the card's app, and open Settings when nothing shows it")
    func connectAndSignIn() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.issue()], for: ActionCards.note)
        let following = await rig.follow(ActionCards.note)
        let handlers = rig.model.cardHandlers(ActionCards.key("issue"))

        handlers.connect()
        handlers.signIn()
        let place = WorkspaceRoute.showConnectedApp(ConnectorID(rawValue: "jira"))
        #expect(rig.settings.routes == [place, place])
        #expect(rig.settings.plain == 0)

        // What every build answers until a screen takes the route: Settings opens, as before.
        rig.settings.takesRoutes = false
        handlers.connect()
        handlers.signIn()
        #expect(rig.settings.plain == 2)
        following.cancel()
    }
}
