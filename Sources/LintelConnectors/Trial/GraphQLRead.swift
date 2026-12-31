import Foundation

/// Whether a request is a GraphQL read, said by the request itself and not by whoever built it. Deliberately narrow:
/// exactly one operation, `query` or the `{` shorthand, in ASCII, on a `/graphql` address with nothing after `?`, in a
/// body with no key written twice. Comments, block strings, fragments, directives and anything else it does not follow
/// are not a read, so they need a permit.
enum GraphQLRead {
    static func isRead(_ request: ConnectorRequest) -> Bool {
        guard request.url.path().hasSuffix("/graphql"), !request.url.absoluteString.contains("?"),
            request.headers.contains(where: {
                $0.key.lowercased() == "content-type" && $0.value.lowercased().hasPrefix("application/json")
            }),
            let body = request.body, !body.contains(0),
            let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
            Set(object.keys).isSubset(of: ["query", "variables", "operationName"]),
            // The parser keeps one of two equal keys, and the server may read the other.
            writtenKeys(body) == object.count,
            let document = object["query"] as? String
        else { return false }
        return isOneQuery(document)
    }

    static func isOneQuery(_ document: String) -> Bool {
        // ASCII only: a combining mark makes one character of itself and the quote before it.
        guard document.unicodeScalars.allSatisfy(\.isASCII), !document.contains("#"),
            !document.contains("\"\"\"")
        else { return false }
        var text = Substring(document)
        skipSpace(&text)
        if text.first != "{" {
            guard text.hasPrefix("query") else { return false }
            text = text.dropFirst(5)
            // `queryX` is another word.
            if let next = text.first, isName(next) { return false }
            skipSpace(&text)
            text = text.drop(while: isName)
            skipSpace(&text)
            if text.first == "(" {
                guard skipBlock(&text, open: "(", close: ")") else { return false }
                skipSpace(&text)
            }
        }
        guard text.first == "{", skipBlock(&text, open: "{", close: "}") else { return false }
        skipSpace(&text)
        return text.isEmpty
    }

    /// How many keys the outermost object of a JSON text writes: its colons outside strings and inner values.
    private static func writtenKeys(_ json: Data) -> Int {
        var (depth, keys, isQuoted, isEscaped) = (0, 0, false, false)
        for byte in json {
            if isQuoted {
                if isEscaped {
                    isEscaped = false
                } else if byte == UInt8(ascii: "\\") {
                    isEscaped = true
                } else if byte == UInt8(ascii: "\"") {
                    isQuoted = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): isQuoted = true
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
            case UInt8(ascii: ":") where depth == 1: keys += 1
            default: break
            }
        }
        return keys
    }

    private static func isName(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "_")
    }

    private static func skipSpace(_ text: inout Substring) {
        text = text.drop { $0.isWhitespace || $0 == "," }
    }

    /// Past a block that starts at `open`, strings included; `false` when it does not end.
    private static func skipBlock(_ text: inout Substring, open: Character, close: Character) -> Bool {
        var depth = 0
        var isQuoted = false
        var isEscaped = false
        while let character = text.popFirst() {
            if isQuoted {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isQuoted = false
                }
            } else if character == "\"" {
                isQuoted = true
            } else if character == open {
                depth += 1
            } else if character == close {
                depth -= 1
                if depth == 0 { return true }
            }
        }
        return false
    }
}
