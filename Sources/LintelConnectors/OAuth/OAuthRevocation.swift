import Foundation

/// Gives a token back at the profile's revocation address (RFC 7009).
public struct OAuthRevocation: Sendable {
    private let profile: OAuthProfile
    private let transport: any ConnectorTransport

    public init(profile: OAuthProfile, transport: any ConnectorTransport) {
        self.profile = profile
        self.transport = transport
    }

    /// Does nothing for a profile without a revocation address.
    public func revoke(_ token: String) async throws(ConnectorError) {
        guard let endpoint = profile.revocationEndpoint else { return }
        let response = try await transport.send(
            ConnectorRequest(
                method: "POST", url: endpoint, headers: ["Content-Type": "application/x-www-form-urlencoded"],
                body: Data(FormEncoding.encode([("token", token)]).utf8), effect: .read,
                exemption: .tokenGrant(endpoint: endpoint)))
        guard response.status == 200 else { throw .rejected(httpStatus: response.status) }
    }
}
