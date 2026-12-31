import Foundation

/// The email of a card as an RFC 5322 message with MIME headers: what `users.messages.send` takes, without
/// attachments. A non-ASCII subject goes as RFC 2047 encoded words, the text as UTF-8 in base64.
enum GoogleMessage {
    /// The addresses are the ones the target lock allowed. A line break in a value never starts a header.
    static func make(from: String, to: [String], cc: [String], subject: String, body: String) -> Data {
        var lines = ["From: \(from)", "To: \(to.joined(separator: ",\r\n "))"]
        if !cc.isEmpty { lines.append("Cc: \(cc.joined(separator: ",\r\n "))") }
        lines += [
            "Subject: \(header(subject))",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
            "",
        ]
        let text = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: "\r\n")
        lines.append(
            Data(text.utf8).base64EncodedString(
                options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]))
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    /// The bytes of text in one encoded word, so that the first line, `Subject: ` and the word, stays within 76
    /// characters.
    private static let wordBytes = 39

    /// A short text of printable ASCII as it is; anything else as encoded words, one per line, no character cut.
    static func header(_ text: String) -> String {
        let clean = String(
            String.UnicodeScalarView(
                text.split(whereSeparator: \.isNewline).joined(separator: " ").unicodeScalars.map {
                    $0.properties.generalCategory == .control ? " " : $0
                }))
        // "=?" would be read as an encoded word by the reader.
        if clean.utf8.count <= 60, clean.utf8.allSatisfy({ (0x20...0x7E).contains($0) }), !clean.contains("=?") {
            return clean
        }
        var words: [String] = []
        var part = Data()
        for scalar in clean.unicodeScalars {
            let bytes = Data(String(scalar).utf8)
            if part.count + bytes.count > wordBytes {
                words.append(word(part))
                part = Data()
            }
            part.append(bytes)
        }
        if !part.isEmpty { words.append(word(part)) }
        return words.joined(separator: "\r\n ")
    }

    private static func word(_ bytes: Data) -> String { "=?UTF-8?B?\(bytes.base64EncodedString())?=" }
}
