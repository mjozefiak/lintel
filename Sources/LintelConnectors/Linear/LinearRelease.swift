import Foundation

/// Linear as an ordinary app of Lintel, beside mail and the calendar (spec `2026-12-09-post-meeting-actions`, step
/// 5.6). Off until the release. A trial build does not read this: it offers Linear from its own page.
public struct LinearRelease: Sendable, Equatable {
    /// The one switch of the release.
    static let isSwitchedOn = false
    /// The public id of Lintel's own application as registered in Linear. The sign-in is PKCE: there is no client
    /// secret, here or anywhere.
    static let shippedClientID = "fbb6e354d81f56947bfccabd50488b5a"

    public let isOn: Bool
    public let clientID: String

    /// What this code ships.
    public static let shipped = LinearRelease(isOn: isSwitchedOn, clientID: shippedClientID)
}
