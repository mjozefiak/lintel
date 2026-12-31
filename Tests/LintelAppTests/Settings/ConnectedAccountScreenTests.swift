#if DEBUG
import AppKit
import Foundation
import LintelConnectors
import LintelKit
import LintelTestSupport
import LintelTestWindows
import Observation
import SwiftUI
import Testing

@testable import LintelApp
@testable import LintelUI

/// The Linear account screen over a pretend `AccountModel`: what each state draws and what each button asks for. No
/// network, browser or Keychain, and every name is made up.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ConnectedAccountScreenTests {
    private static let anna = ConnectedAccount(address: "anna@brightline.example", place: "brightline")
    private static let design = AccountTarget(id: "team-des", title: "Design (DES)")
    private static let product = AccountTarget(id: "team-pro", title: "Product (PRO)")
    private static let teams = [design, product]

    private func makeScreen(_ account: FakeAccount) -> ConnectedAccountScreen {
        ConnectedAccountScreen(connectorID: LinearConnector.descriptor.id, account: account, copy: .linear)
    }

    // MARK: The states

    @Test func connectAsksFirstAndSignsInOnlyOnOpenBrowser() async {
        let account = FakeAccount()
        let screen = makeScreen(account)
        #expect(screen.row == .notConnected && screen.window == nil)

        // Without the question first there is nothing to agree to.
        await screen.perform(.openBrowser)
        #expect(account.calls.isEmpty)

        screen.askToConnect()
        #expect(screen.window == .consent && account.calls.isEmpty)
        await screen.perform(.cancel)
        #expect(screen.window == nil && !account.calls.contains("connect"))

        screen.askToConnect()
        await screen.perform(.openBrowser)
        #expect(account.calls.last == "connect")
        #expect(screen.window == .waiting && screen.row == .notConnected)
    }

    @Test func noConnectWindowWhereSigningInIsOff() {
        let account = FakeAccount()
        account.canConnect = false
        let screen = makeScreen(account)
        screen.askToConnect()
        #expect(screen.window == nil && !screen.canSignIn)
    }

    @Test func openingTheBrowserAgainStartsNoSecondSignIn() async {
        let account = FakeAccount()
        let screen = makeScreen(account)
        screen.askToConnect()
        await screen.perform(.openBrowser)
        await screen.perform(.reopenBrowser)
        #expect(account.calls == ["connect", "reopenBrowser"])
        #expect(screen.window == .waiting)
    }

    @Test func aFailedSignInHasItsWindowAndStartsAgain() async {
        let account = FakeAccount()
        account.state = .failed(.offline)
        let screen = makeScreen(account)
        #expect(screen.window == .failed(.offline) && screen.row == .notConnected)
        await screen.perform(.tryAgain)
        #expect(account.calls == ["connect"] && screen.window == .waiting)
    }

    @Test func theWindowStaysWhileTheListIsOnItsWay() async {
        let account = FakeAccount()
        let screen = makeScreen(account)
        account.signedInWithoutTarget = Self.anna
        screen.askToConnect()
        let signIn = Task { await screen.perform(.openBrowser) }
        await account.reachedList.wait()
        #expect(screen.window == .waiting)
        account.listMayCome.open()
        await signIn.value
        // The list did not come: the window goes and the row says it.
        #expect(screen.window == nil)
    }

    @Test func severalTeamsMarkNoneAndNextPicksTheMarkedOne() async {
        let account = FakeAccount()
        account.state = .choosingTarget(Self.anna, targets: Self.teams, selectedID: nil)
        let screen = makeScreen(account)
        #expect(screen.window == .choosing(Self.teams, markedID: nil))
        await screen.perform(.chooseTarget)
        #expect(account.calls.isEmpty)
        await screen.perform(.markTarget(Self.product.id))
        #expect(screen.window == .choosing(Self.teams, markedID: Self.product.id) && account.calls.isEmpty)
        await screen.perform(.chooseTarget)
        #expect(account.calls == ["chooseTarget team-pro"])
    }

    @Test func theOnlyTeamIsMarked() {
        let account = FakeAccount()
        account.state = .choosingTarget(Self.anna, targets: [Self.design], selectedID: Self.design.id)
        #expect(makeScreen(account).window == .choosing([Self.design], markedID: Self.design.id))
    }

    @Test(arguments: [[], [AccountTarget(id: "team-des", title: "Design (DES)")]])
    func laterAndCloseLeaveTheAccount(_ targets: [AccountTarget]) async {
        let account = FakeAccount()
        account.state = .choosingTarget(Self.anna, targets: targets, selectedID: nil)
        let screen = makeScreen(account)
        #expect(screen.row == .connected(Self.anna, nil))
        // "Later", "Close" and a window that is closed are one way.
        await screen.perform(.cancel)
        #expect(account.calls == ["cancel"])
        #expect(screen.window == nil && screen.row == .connected(Self.anna, nil))
    }

    @Test func anAccountWithoutATeamReadsTheListAgain() async {
        let account = FakeAccount()
        account.state = .choosingTarget(Self.anna, targets: [], selectedID: nil)
        let screen = makeScreen(account)
        await screen.perform(.tryAgain)
        #expect(account.calls == ["changeTarget"])
    }

    @Test func theRowKeepsThePickedTeamUnderTheOpenList() async {
        let account = FakeAccount()
        account.state = .connected(Self.anna, Self.design)
        let screen = makeScreen(account)
        account.listed = Self.teams
        await screen.changeTarget()
        #expect(screen.window == .choosing(Self.teams, markedID: Self.design.id))
        #expect(screen.row == .connected(Self.anna, Self.design))
    }

    @Test func anExpiredSignInStartsAgainFromItsRow() async {
        let account = FakeAccount()
        account.state = .expired(Self.anna)
        let screen = makeScreen(account)
        #expect(screen.row == .expired(Self.anna) && screen.window == nil)
        await screen.signInAgain()
        #expect(account.calls == ["reconnect"])
        #expect(screen.window == .waiting && screen.row == .expired(Self.anna))
    }

    // MARK: Disconnect and what did not work

    @Test func disconnectDoesNothingWithoutTheAnswer() async {
        let account = FakeAccount()
        account.state = .connected(Self.anna, Self.design)
        let screen = makeScreen(account)

        await screen.perform(.disconnect)
        #expect(account.calls.isEmpty, "nothing was asked")

        screen.askToDisconnect()
        #expect(screen.window == .disconnect && account.calls.isEmpty)
        await screen.perform(.cancel)
        #expect(screen.window == nil && account.calls.isEmpty)
        await screen.perform(.disconnect)
        #expect(account.calls.isEmpty, "the question was taken back")

        screen.askToDisconnect()
        await screen.perform(.disconnect)
        #expect(account.calls == ["disconnect"])
        #expect(screen.window == nil && screen.row == .notConnected)
    }

    @Test func aDisconnectThatFailedSaysSoAndIsTriedAgain() async {
        let account = FakeAccount()
        account.state = .connected(Self.anna, Self.design)
        account.disconnectFails = true
        let screen = makeScreen(account)
        screen.askToDisconnect()
        await screen.perform(.disconnect)
        #expect(screen.warning == ConnectedAccountWords.disconnectFailed)
        #expect(screen.row == .connected(Self.anna, Self.design))
        await screen.retry()
        #expect(account.calls == ["disconnect", "disconnect"])
    }

    @Test func aListThatFailedSaysSoAndIsReadAgain() async {
        let account = FakeAccount()
        account.state = .connectedWithoutTarget(Self.anna)
        account.problem = .offline
        let screen = makeScreen(account)
        #expect(screen.warning == screen.copy.targetsFailed)
        await screen.retry()
        #expect(account.calls == ["changeTarget"])
    }

    /// Without a network the list does not come and a spent sign-in cannot be renewed: the account can still be let go.
    @Test(arguments: [false, true])
    func anAccountThatDoesNotWorkCanBeDisconnected(isExpired: Bool) async {
        let account = FakeAccount()
        account.state = isExpired ? .expired(Self.anna) : .connectedWithoutTarget(Self.anna)
        account.problem = .offline
        let screen = makeScreen(account)
        #expect(!screen.triesDisconnectAgain)

        screen.askToDisconnect()
        #expect(screen.window == .disconnect && account.calls.isEmpty)
        await screen.perform(.cancel)
        #expect(screen.window == nil && account.calls.isEmpty)

        screen.askToDisconnect()
        await screen.perform(.disconnect)
        #expect(account.calls == ["disconnect"])
        #expect(screen.window == nil && screen.row == .notConnected)
    }

    @Test func anExpiredAccountThatStaysSaysSo() async {
        let account = FakeAccount()
        account.state = .expired(Self.anna)
        account.disconnectFails = true
        let screen = makeScreen(account)
        #expect(screen.warning == ConnectedAccountWords.expired)
        screen.askToDisconnect()
        await screen.perform(.disconnect)
        #expect(screen.row == .expired(Self.anna))
        #expect(screen.warning == ConnectedAccountWords.disconnectFailed)
    }

    /// A trial build draws the same sentences as a released one, those about where issues go included: its list has
    /// the test team only, so they hold there too. Compared as pictures, the row with its team and the list's window.
    @Test func aTrialBuildDrawsTheSameSentences() async throws {
        let inTheRow = AccountState.connected(Self.anna, Self.design)
        let inTheWindow = AccountState.choosingTarget(Self.anna, targets: Self.teams, selectedID: nil)
        var rows: [Data] = []
        var windows: [Data] = []
        for writesOnlyToTestTarget in [false, true] {
            let account = FakeAccount()
            account.writesOnlyToTestTarget = writesOnlyToTestTarget
            account.state = inTheRow
            let model = ConnectedAppsModel(accounts: [makeScreen(account)], calendar: .allowed) { .allowed }
            rows.append(
                try await Self.picture(.window(width: 700)) {
                    AnyView(SettingsPane { ConnectedAppsCard(model: model, isActive: false) })
                })
            account.state = inTheWindow
            let list = makeScreen(account)
            windows.append(
                try await Self.picture(.sheet(width: ConnectSheetLayout.width)) {
                    AnyView(ConnectedAccountWindow(screen: list))
                })
        }
        #expect(rows[0] == rows[1])
        #expect(windows[0] == windows[1])
    }

    private static func picture(
        _ presentation: GalleryPresentation, _ make: @escaping @MainActor @Sendable () -> AnyView
    ) async throws -> Data {
        let state = GalleryState(id: "trial", summary: "", presentation: presentation, make: make)
        let variant = GalleryVariant(appearance: .light, textSize: .medium, language: "en")
        return try GalleryRenderer.pngData(try await GalleryRenderer.render(state, variant))
    }

    @Test func thePortIsSaidAsItIs() {
        #expect(ConnectedAccountWords.portInUse(47_821).contains("47821"))
    }

    // MARK: Where there is a card and a row

    @Test func onlyAHubWithLinearHasItsRow() {
        #expect(ConnectedAppsModel.make(connectors: NoConnectors()) == nil)
        let root = URL(filePath: "/nonexistent/lintel")
        let off = ConnectedAppsModel.make(connectors: QAConnectorHub.make(dataRoot: root))
        #expect(off?.accounts.isEmpty == true)
        #expect(off?.shows(LinearConnector.descriptor.id.rawValue) == false)
        let on = ConnectedAppsModel.make(connectors: QAConnectorHub.make(dataRoot: root, linear: .ok))
        #expect(on?.accounts.map(\.connectorID) == [LinearConnector.descriptor.id])
        #expect(on?.shows("linear") == true && on?.shows("jira") == false)
    }

    @Test func aCardOfAPluginThatIsOffReadsNothing() async {
        let off = FakeAccount()
        let on = FakeAccount()
        let offReads = CountLatch()
        let onReads = CountLatch()
        let offModel = ConnectedAppsModel(accounts: [makeScreen(off)]) {
            offReads.increment()
            return .allowed
        }
        let onModel = ConnectedAppsModel(accounts: [makeScreen(on)]) {
            onReads.increment()
            return .allowed
        }
        let window = Self.window(
            VStack {
                SettingsPane { ConnectedAppsCard(model: offModel, isActive: false) }
                SettingsPane { ConnectedAppsCard(model: onModel, isActive: true) }
            })
        defer { window.close() }
        await on.followed.wait()
        await onReads.wait(atLeast: 1)
        #expect(off.calls.isEmpty && !off.followed.isOpen && offReads.count == 0)
        // Drawing asks for no sign-in either.
        #expect(on.calls == ["follow"])
    }

    /// The plugin gets the card as an `AnyView`: the form still sees a section of its own, one row for each app.
    @Test func theCardIsASectionOfItsOwnInTheForm() async {
        let account = FakeAccount()
        account.state = .connected(Self.anna, Self.design)
        let model = ConnectedAppsModel(accounts: [makeScreen(account)]) { .allowed }
        let seen = SeenSections()
        let reported = ChangeBell()
        let window = Self.window(
            SettingsPane {
                Section {
                    Text(verbatim: "Actions")
                }
                AnyView(ConnectedAppsCard(model: model, isActive: false))
            }
            .onPreferenceChange(SettingsFormReport.SectionsKey.self) {
                seen.sections = $0
                reported.ring()
            })
        defer { window.close() }
        // Mail, Calendar, Linear and its team.
        await reported.wait("the card's rows") { seen.sections.map(\.rows.count) == [1, 4] }
        #expect(seen.sections.map(\.headers) == [0, 1])
    }

    private static func window(_ view: some View) -> NSWindow {
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 700, height: 900), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 700, height: 900))
        window.show()
        return window
    }
}

private nonisolated final class SeenSections: @unchecked Sendable {
    var sections: [SettingsFormReport.Section] = []
}

/// An account that only writes down what it is asked and moves as the real one would.
@MainActor @Observable
private final class FakeAccount: AccountModel {
    var state = AccountState.notConnected
    var problem: AccountProblem?
    var isBusy = false
    var canConnect = true
    var writesOnlyToTestTarget = false

    private(set) var calls: [String] = []
    /// What "change the team" lists; `nil` leaves the state.
    @ObservationIgnored var listed: [AccountTarget]?
    @ObservationIgnored var disconnectFails = false
    /// Set: a sign-in gets through and then waits for `listMayCome`, as while the list of teams is read.
    @ObservationIgnored var signedInWithoutTarget: ConnectedAccount?
    let reachedList = Latch()
    let listMayCome = Latch()
    let followed = Latch()

    func load() async { calls.append("load") }

    func follow() async {
        calls.append("follow")
        followed.open()
    }

    func connect() async {
        calls.append("connect")
        state = .waitingForBrowser
        if let account = signedInWithoutTarget {
            state = .connectedWithoutTarget(account)
            reachedList.open()
            await listMayCome.wait()
            problem = .offline
        }
    }

    func reconnect() async {
        calls.append("reconnect")
        state = .waitingForBrowser
    }

    func reopenBrowser() async { calls.append("reopenBrowser") }

    func cancel() {
        calls.append("cancel")
        if case .choosingTarget(let account, _, _) = state { state = .connectedWithoutTarget(account) }
    }

    func changeTarget() async {
        calls.append("changeTarget")
        guard let listed, case .connected(let account, let target) = state else { return }
        state = .choosingTarget(account, targets: listed, selectedID: target.id)
    }

    func chooseTarget(_ id: String) async { calls.append("chooseTarget \(id)") }

    func disconnect() async {
        calls.append("disconnect")
        if disconnectFails {
            problem = .other
        } else {
            state = .notConnected
        }
    }
}
#endif
