import Foundation

/// An email as the card shows it.
public struct MailMessage: Sendable, Equatable {
    public var to: [String]
    public var cc: [String]
    public var subject: String
    public var body: String

    public init(to: [String], cc: [String] = [], subject: String, body: String) {
        self.to = to
        self.cc = cc
        // A line break in a subject would start a new header in the mail app.
        self.subject = subject.split(whereSeparator: \.isNewline).joined(separator: " ")
        self.body = body
    }
}

/// A message as a `mailto:` link (RFC 6068).
enum MailtoURL {
    /// Mail apps cut longer links.
    static let maximumLength = 2000

    /// `nil` when the encoded link is longer than `maximumLength`.
    static func make(_ message: MailMessage) -> URL? {
        var headers: [String] = []
        if !message.cc.isEmpty { headers.append("cc=" + recipients(message.cc)) }
        if !message.subject.isEmpty { headers.append("subject=" + encoded(message.subject)) }
        if !message.body.isEmpty {
            let lines = message.body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            headers.append("body=" + lines.map { encoded(String($0)) }.joined(separator: "%0D%0A"))
        }
        let query = headers.isEmpty ? "" : "?" + headers.joined(separator: "&")
        let link = "mailto:" + recipients(message.to) + query
        guard link.count <= maximumLength else { return nil }
        return URL(string: link)
    }

    private static func recipients(_ addresses: [String]) -> String {
        addresses.map { encoded($0, keeping: "@") }.joined(separator: ",")
    }

    /// Everything but RFC 3986's unreserved characters is encoded, so a value never adds a header or a recipient.
    private static func encoded(_ text: String, keeping extra: String = "") -> String {
        let unreserved = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        return text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: unreserved + extra)) ?? ""
    }
}
