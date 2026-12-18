import Foundation

/// `application/x-www-form-urlencoded`, for the query of a sign-in address and the body of a token request.
enum FormEncoding {
    typealias Field = (name: String, value: String)

    static func encode(_ fields: [Field]) -> String {
        fields.map { "\(escape($0.name))=\(escape($0.value))" }.joined(separator: "&")
    }

    /// `nil` when a part is not valid percent-encoded UTF-8, or a name comes twice (RFC 6749, section 3.1).
    static func decode(_ text: Substring) -> [String: String]? {
        var result: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = unescape(parts[0]), let value = unescape(parts.count > 1 ? parts[1] : ""),
                result.updateValue(value, forKey: name) == nil
            else { return nil }
        }
        return result
    }

    private static func escape(_ text: String) -> String {
        text.utf8.map { byte in
            if PKCE.isUnreserved(byte) { return String(UnicodeScalar(byte)) }
            let hex = String(byte, radix: 16, uppercase: true)
            return "%" + (hex.count == 1 ? "0" : "") + hex
        }.joined()
    }

    private static func unescape(_ text: Substring) -> String? {
        text.replacing("+", with: " ").removingPercentEncoding
    }
}
