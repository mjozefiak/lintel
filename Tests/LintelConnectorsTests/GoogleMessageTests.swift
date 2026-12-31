import Foundation
import Testing

@testable import LintelConnectors

/// The message Gmail is given. Every name and address is invented.
@Suite struct GoogleMessageTests {
    static func decodeBase64URL(_ text: String) -> Data? {
        var base = text.replacing("-", with: "+").replacing("_", with: "/")
        base += String(repeating: "=", count: (4 - base.utf8.count % 4) % 4)
        return Data(base64Encoded: base)
    }

    /// The headers, unfolded and decoded, and the decoded body.
    static func parse(_ message: Data) throws -> (headers: [String: String], body: String) {
        let text = String(decoding: message, as: UTF8.self)
        let parts = text.split(separator: "\r\n\r\n", maxSplits: 1, omittingEmptySubsequences: false)
        try #require(parts.count == 2)
        var headers: [String: String] = [:]
        for line in String(parts[0]).replacing("\r\n ", with: " ").components(separatedBy: "\r\n") {
            let pair = line.split(separator: ":", maxSplits: 1)
            try #require(pair.count == 2, "\(line)")
            let name = String(pair[0])
            #expect(headers[name] == nil, "one \(name) header")
            headers[name] = try decodeWords(String(pair[1].drop { $0 == " " }))
        }
        let encoded = String(parts[1]).replacing("\r\n", with: "")
        let body = try #require(Data(base64Encoded: encoded))
        return (headers, String(decoding: body, as: UTF8.self))
    }

    /// RFC 2047 words; the space between two words is not part of the text.
    private static func decodeWords(_ value: String) throws -> String {
        guard value.hasPrefix("=?UTF-8?B?") else { return value }
        var data = Data()
        for word in value.split(separator: " ") {
            try #require(word.hasPrefix("=?UTF-8?B?") && word.hasSuffix("?="), "\(word)")
            let payload = String(word.dropFirst(10).dropLast(2))
            data += try #require(Data(base64Encoded: payload))
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func make(subject: String, body: String = "x") -> Data {
        GoogleMessage.make(
            from: "ola@example.com", to: ["ola@example.com"], cc: [], subject: subject, body: body)
    }

    @Test func aPlainMessageIsWrittenAsItIs() {
        let message = String(decoding: make(subject: "Plan for Monday", body: "Hi\nOla"), as: UTF8.self)
        #expect(
            message == """
                From: ola@example.com\r
                To: ola@example.com\r
                Subject: Plan for Monday\r
                MIME-Version: 1.0\r
                Content-Type: text/plain; charset=UTF-8\r
                Content-Transfer-Encoding: base64\r
                \r
                SGkNCk9sYQ==\r

                """)
    }

    @Test(arguments: [
        "Zażółć gęślą jaźń", String(repeating: "Zażółć gęślą jaźń ", count: 12),
        String(repeating: "a long plain subject ", count: 12), "Emoji 👩‍👩‍👧 " + String(repeating: "ą", count: 60),
        "=?UTF-8?B?eA==?= typed by hand",
    ])
    func aSubjectArrivesAsTypedInShortLines(_ subject: String) throws {
        let message = make(subject: subject)
        #expect(try Self.parse(message).headers["Subject"] == subject)
        for line in String(decoding: message, as: UTF8.self).components(separatedBy: "\r\n") {
            #expect(line.utf8.count <= 76, "\(line)")
            let isASCII = line.utf8.allSatisfy { $0 < 128 }
            #expect(isASCII)
        }
    }

    /// A line break in a subject would start a header of its own: another recipient, for one.
    @Test(arguments: ["a\r\nBcc: bob@example.net", "a\nBcc: bob@example.net", "a\u{2028}Bcc: bob@example.net"])
    func aSubjectCannotAddAHeader(_ subject: String) throws {
        let headers = try Self.parse(make(subject: subject)).headers
        #expect(headers["Bcc"] == nil)
        #expect(headers["Subject"]?.contains("\n") == false)
    }

    @Test func aLongPolishBodyArrivesWhole() throws {
        let body = String(repeating: "Zażółć gęślą jaźń. ", count: 200) + "\n\nBcc: bob@example.net\n"
        let parsed = try Self.parse(make(subject: "x", body: body))
        #expect(parsed.body == body.replacing("\n", with: "\r\n"))
        #expect(parsed.headers["Bcc"] == nil)
    }
}
