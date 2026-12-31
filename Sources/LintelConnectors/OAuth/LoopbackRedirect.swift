import Foundation

/// Where the browser returns after a sign-in: an address on this Mac that only Lintel's listener answers.
/// `docs/connector-sign-in.md` lists these addresses for the client metadata document on the website.
struct LoopbackRedirect: Sendable, Equatable {
    /// How the address names this Mac.
    enum Host: String, Sendable, CaseIterable {
        /// What Google and MCP servers get (RFC 8252, section 7.3).
        case address = "127.0.0.1"
        /// Only for an app registered with this name (Linear) or that registers nothing else (Microsoft); a browser may
        /// resolve it to `127.0.0.1` or `::1`.
        case localhost
    }

    static let path = "/callback"

    let host: Host
    let port: UInt16

    var uri: String { "http://\(authority)\(Self.path)" }
    private var authority: String { "\(host.rawValue):\(port)" }

    /// What the listener does with one request.
    enum Verdict: Equatable, Redacted {
        /// The browser came back. `nil` when its query cannot be read.
        case callback([String: String]?)
        /// Not the browser's return; the status to refuse it with.
        case refused(Int)
    }

    /// `head` is everything before the empty line. Only `GET /callback` with this address in `Host` counts, so a page
    /// that points its own name at this Mac (DNS rebinding) is refused.
    func verdict(on head: Data) -> Verdict {
        guard let text = String(data: head, encoding: .utf8) else { return .refused(400) }
        var lines = text.components(separatedBy: "\r\n")
        let request = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard request.count == 3, request[2] == "HTTP/1.1" || request[2] == "HTTP/1.0" else { return .refused(400) }
        let hosts = lines.compactMap { line -> String? in
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].lowercased() == "host" else { return nil }
            return parts[1].trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard hosts == [authority] else { return .refused(400) }
        let target = request[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard target[0] == Self.path else { return .refused(404) }
        guard request[0] == "GET" else { return .refused(405) }
        return .callback(FormEncoding.decode(target.count > 1 ? target[1] : ""))
    }

    /// The same page whatever the browser brought: it repeats nothing from the request and loads nothing.
    static func page(status: Int) -> Data {
        let text = status == 200 ? String(localized: returnToLintel) : ""
        let body = """
            <!doctype html><html><head><meta charset="utf-8"><title>Lintel</title>\
            <meta name="color-scheme" content="light dark"></head>\
            <body style="font: 17px system-ui; text-align: center; margin-top: 20vh"><p>\(text)</p></body></html>
            """
        let head = [
            "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Refused")",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(body.utf8.count)",
            "Cache-Control: no-store",
            "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'",
            "Referrer-Policy: no-referrer",
            "X-Content-Type-Options: nosniff",
            "Connection: close",
        ]
        return Data((head.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }

    private static let returnToLintel = LocalizedStringResource(
        "connectors.signIn.page", defaultValue: "You can close this tab and go back to Lintel.",
        comment: "The page the browser shows after signing in to a connected app, whether it worked or not")
}
