#if DEBUG
import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import LintelConnectors

/// `--qa-linear`: the pretend Linear has no way out, and the real one is closed while it runs.
@Suite struct LinearDemoTests {
    private static let id = LinearConnector.descriptor.id

    @Test(arguments: LinearDemo.Mode.allCases)
    func thePretendLinearBuildsNoNetworkClientAndStartsNoSignIn(_ mode: LinearDemo.Mode) async throws {
        let network = LinearDemo.network(keychain: FakeKeychain(), mode: mode)
        let transport = try #require(network.transport(for: LinearConnector.descriptor) as? LockedTransport)
        #expect(transport.base is LinearDemoServer)
        #expect(!network.mayConnect(Self.id))
        #expect(await network.browser(for: Self.id)(LinearAPI.authorize) == false)
        // No other app of the same network gets anywhere.
        #expect(!network.isAdmitted(ConnectorID(rawValue: "google")))
    }

    /// "Connect" refuses before anything listens on a port or opens a browser.
    @Test func connectingToThePretendLinearIsRefused() async {
        let environment = ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            network: LinearDemo.network(keychain: FakeKeychain(), mode: .ok))
        LinearDemo.connect(environment)
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) {
            _ = try await LinearConnector(environment: environment).connect()
        }
    }

    @Test func theRealLinearIsNeverAdmittedInARunWithThePretendOne() {
        let other = ConnectorID(rawValue: "google")
        let both: Set<ConnectorID> = [Self.id, other]
        let run = ["Lintel", "--qa", "--qa-actions-live", "--qa-linear"]
        #expect(ConnectorNetwork.admitted(both, arguments: run) == [other])
        // The mode alone implies the pretend app.
        #expect(ConnectorNetwork.admitted(both, arguments: ["Lintel", "--qa-linear-mode", "ok"]) == [other])
        #expect(ConnectorNetwork.admitted(both, arguments: ["Lintel", "--qa"]) == both)
    }
}
#endif
