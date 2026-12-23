import Foundation
import LintelSpeech

/// The address of "My server" for post-meeting actions (`plugins.meetings.actionsServerURL`, spec
/// `2026-12-09-post-meeting-actions`, step 1.6, D22 = A): a server on this Mac only.
///
/// The rule is the loopback rule of `LoopbackPolicy` from `LintelSpeech` (the one the dictation "My server"
/// uses and `LoopbackTransport` checks again before every request): plain `http` to `localhost` (rewritten to
/// `127.0.0.1`), `127.x.x.x` or `[::1]`. Everything else — another host, a LAN address, a mapped IPv4
/// address, numeric or octal forms, `user@host` tricks, another scheme — is refused before a request is
/// built. Pure: no DNS, no I/O.
enum ActionsServerAddress {
    /// Parses the text of the settings field (with or without `http://`); `nil` when it is empty,
    /// malformed or not a loopback address on this Mac.
    static func parse(_ text: String) -> URL? {
        LoopbackPolicy.parse(text)
    }

    /// The address to send to, or `nil` when it is not a loopback address on this Mac.
    static func validated(_ url: URL) -> URL? {
        LoopbackPolicy.validated(url)
    }

    /// Whether the address may be used for the actions server.
    static func isAllowed(_ url: URL) -> Bool {
        LoopbackPolicy.isAllowed(url)
    }
}
