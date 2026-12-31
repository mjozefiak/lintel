import Foundation

/// Finds the one JSON object of a model's answer without changing a byte of it (spec
/// `2026-12-09-post-meeting-actions`, step 1.4). What surrounds the object (prose, a code fence, a reasoning block) is
/// never decoded, and its quotes and brackets say nothing about the object. One pass, so the time grows with the
/// length of the answer whatever it holds.
enum ActionsAnswer {
    /// The bytes of the object, or `nil` when the answer holds none, more than one, one anywhere inside an array
    /// or another brace, one that never closes or one nested deeper than `maxDepth`.
    static func object(in answer: String, maxDepth: Int) -> Data? {
        let bytes = Array(answer.utf8)
        var found: Range<Int>?
        var refused = false
        var arrays = OpenArrays()
        /// The last byte outside an object that is not whitespace.
        var previous: UInt8?
        var index = 0
        while index < bytes.count {
            if matches(opening, in: bytes, at: index) {
                // A block that never ends holds the rest of the answer.
                guard let end = end(ofTag: closing, in: bytes, from: index + opening.count) else { break }
                index = end
            } else if matches(closing, in: bytes, at: index) {
                // A template opened the block itself: everything before its end was reasoning.
                (found, refused, previous, arrays) = (nil, false, nil, OpenArrays())
                index += closing.count
            } else if opensObject(bytes, at: index) {
                switch scan(bytes, from: index, maxDepth: maxDepth) {
                case .object(let end):
                    let next = bytes[end...].first { !isSpace($0) }
                    if arrays.takesObject() || found != nil || previous == UInt8(ascii: "{")
                        || next == UInt8(ascii: "]") || next == UInt8(ascii: "}")
                    {
                        refused = true
                    }
                    found = index..<end
                    previous = UInt8(ascii: "}")
                    index = end
                case .reasoning(let end):
                    (found, refused, previous, arrays) = (nil, false, nil, OpenArrays())
                    index = end
                case .unclosed, .unreadable:
                    return nil
                }
            } else {
                let end = arrays.read(bytes, at: index)
                if !isSpace(bytes[index]) { previous = bytes[end - 1] }
                index = end
            }
        }
        guard !refused, let found else { return nil }
        return Data(bytes[found])
    }

    /// For an answer the token limit cut before its object closed: `{"actions":[...],"withdrawals":[...]}` of the
    /// actions and withdrawals that closed, in their order, without the unfinished one; `nil` when no action closed.
    /// The withdrawals are read only when they come right after the actions. Stricter about the wrapping than
    /// `object`, because a draft can look like the start of an answer: after reasoning, the answer has to begin with
    /// the object itself, spaces and a code fence aside, no reasoning tag may follow, and after a closed `actions`
    /// only spaces or a `,` may. The time is linear.
    static func completeActions(in answer: String, maxDepth: Int) -> Data? {
        completed(in: answer, maxDepth: maxDepth)?.json
    }

    /// `completeActions`, and whether the list of withdrawals was closed, so that the cut took none of them.
    static func completed(in answer: String, maxDepth: Int) -> (json: Data, hasAllWithdrawals: Bool)? {
        let bytes = Array(answer.utf8)
        // Everything up to the last closing tag was reasoning.
        var index = 0
        var next = 0
        while next < bytes.count {
            if matches(closing, in: bytes, at: next) {
                next += closing.count
                index = next
            } else {
                next += 1
            }
        }
        func skipSpaces() {
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
        }
        func take(_ token: String) -> Bool {
            skipSpaces()
            guard bytes[index...].starts(with: token.utf8) else { return false }
            index += token.utf8.count
            return true
        }
        if take("```") {
            while index < bytes.count, !isSpace(bytes[index]), bytes[index] != UInt8(ascii: "{") { index += 1 }
        }
        skipSpaces()
        let root = index
        guard take("{"), take("\"actions\""), take(":"), take("["),
            // An object that closes is not a cut one, whatever else is wrong with the answer.
            case .unclosed = scan(bytes, from: root, maxDepth: maxDepth),
            !(root..<bytes.count).contains(where: { matches(opening, in: bytes, at: $0) })
        else { return nil }

        /// The objects that closed in the array whose `[` was taken, up to its end or to the cut; `nil` for anything
        /// else in it.
        func closedObjects() -> [UInt8]? {
            var objects: [UInt8] = []
            var afterComma = false
            while true {
                skipSpaces()
                guard index < bytes.count else { break }
                if bytes[index] == UInt8(ascii: "]") {
                    guard !afterComma else { return nil }
                    break
                }
                guard bytes[index] == UInt8(ascii: "{") else { return nil }
                // The object the limit ended in.
                guard case .object(let end) = scan(bytes, from: index, maxDepth: maxDepth) else { break }
                if !objects.isEmpty { objects.append(UInt8(ascii: ",")) }
                objects += bytes[index..<end]
                index = end
                afterComma = take(",")
                if !afterComma {
                    skipSpaces()
                    guard index >= bytes.count || bytes[index] == UInt8(ascii: "]") else { return nil }
                    break
                }
            }
            return objects
        }
        guard let actions = closedObjects() else { return nil }
        var withdrawals: [UInt8] = []
        var hasAllWithdrawals = false
        // After a closed array only a next key may come; other text makes the array a draft.
        if take("]") {
            skipSpaces()
            guard index >= bytes.count || bytes[index] == UInt8(ascii: ",") else { return nil }
            if take(","), take("\"withdrawals\""), take(":"), take("["), let closed = closedObjects() {
                (withdrawals, hasAllWithdrawals) = (closed, take("]"))
            }
        }
        guard !actions.isEmpty else { return nil }
        let json: Data =
            Data("{\"actions\":[".utf8) + actions + Data("],\"withdrawals\":[".utf8) + withdrawals + Data("]}".utf8)
        return (json, hasAllWithdrawals)
    }

    /// Follows the arrays around the answer's object: the brackets, values and commas since a `[`, for as long as
    /// they are JSON. Prose breaks off, so its brackets count for nothing. The time stays linear: a string holds no
    /// unescaped quotation mark, so no other string opens inside it, also when it is read and then not taken.
    private struct OpenArrays {
        private enum Next { case valueOrClose, value, separator }

        private var depth = 0
        private var next = Next.separator

        /// Reads what stands at `index`, never an object, and returns where it ends.
        mutating func read(_ bytes: [UInt8], at index: Int) -> Int {
            let byte = bytes[index]
            if isSpace(byte) { return index + 1 }
            if depth > 0 {
                if byte == UInt8(ascii: "]"), next != .value {
                    (depth, next) = (depth - 1, .separator)
                    return index + 1
                }
                if byte == UInt8(ascii: ","), next == .separator {
                    next = .value
                    return index + 1
                }
                if next != .separator, let end = endOfScalar(bytes, from: index) {
                    next = .separator
                    return end
                }
            }
            if byte == UInt8(ascii: "[") {
                // Inside the array where a value may stand, and otherwise the first one of a new array.
                (depth, next) = (next == .separator ? 1 : depth + 1, .valueOrClose)
            } else {
                (depth, next) = (0, .separator)
            }
            return index + 1
        }

        /// Takes an object as the next value: `true` when it stands inside an array.
        mutating func takesObject() -> Bool {
            guard depth > 0, next != .separator else {
                (depth, next) = (0, .separator)
                return false
            }
            next = .separator
            return true
        }

        /// The end of a string, a number, `true`, `false` or `null` that starts at `start`.
        private func endOfScalar(_ bytes: [UInt8], from start: Int) -> Int? {
            var index = start + 1
            if bytes[start] == UInt8(ascii: "\"") {
                var escaped = false
                var holdsClosingTag = false
                // A line break is never inside a JSON string.
                while index < bytes.count, !isLineBreak(bytes[index]) {
                    if matches(closing, in: bytes, at: index) { holdsClosingTag = true }
                    if escaped {
                        escaped = false
                    } else if bytes[index] == UInt8(ascii: "\\") {
                        escaped = true
                    } else if bytes[index] == UInt8(ascii: "\"") {
                        // The tag is content only of a whole string, one that the array goes on after. Otherwise it
                        // ends a draft of the reasoning, and the quotation mark belongs to what follows.
                        return !holdsClosingTag || continuesArray(bytes, from: index + 1) ? index + 1 : nil
                    }
                    index += 1
                }
                return nil
            }
            if bytes[start] == UInt8(ascii: "-") || isDigit(bytes[start]) {
                while index < bytes.count, isDigit(bytes[index]) || "+-.eE".utf8.contains(bytes[index]) {
                    index += 1
                }
                return index
            }
            for literal in ["true", "false", "null"] where bytes[start...].starts(with: literal.utf8) {
                return start + literal.utf8.count
            }
            return nil
        }

        /// A `,` or a `]` comes next, spaces aside.
        private func continuesArray(_ bytes: [UInt8], from start: Int) -> Bool {
            var index = start
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
            return index < bytes.count && (bytes[index] == UInt8(ascii: ",") || bytes[index] == UInt8(ascii: "]"))
        }
    }

    private static let opening = Array("<think>".utf8)
    private static let closing = Array("</think>".utf8)

    private enum Scan {
        case object(end: Int)
        /// What looked like an object was a draft of a reasoning block that ends at `end`.
        case reasoning(end: Int)
        /// The answer ends before the object does.
        case unclosed
        /// Nested deeper than allowed.
        case unreadable
    }

    /// From the brace at `start` to the one that closes it, reading JSON strings and their escapes.
    private static func scan(_ bytes: [UInt8], from start: Int, maxDepth: Int) -> Scan {
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < bytes.count {
            let byte = bytes[index]
            if matches(closing, in: bytes, at: index), !inString || standsOnItsLine(bytes, tagAt: index) {
                return .reasoning(end: index + closing.count)
            }
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
            } else {
                switch byte {
                case UInt8(ascii: "\""):
                    inString = true
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    depth += 1
                    if depth > maxDepth { return .unreadable }
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    depth -= 1
                    if depth == 0 { return .object(end: index + 1) }
                default:
                    break
                }
            }
            index += 1
        }
        return .unclosed
    }

    /// A brace followed by a key or by its closing brace; a brace in a sentence is not one.
    private static func opensObject(_ bytes: [UInt8], at index: Int) -> Bool {
        guard bytes[index] == UInt8(ascii: "{") else { return false }
        var next = index + 1
        while next < bytes.count, isSpace(bytes[next]) { next += 1 }
        return next < bytes.count && (bytes[next] == UInt8(ascii: "\"") || bytes[next] == UInt8(ascii: "}"))
    }

    /// A line break or the edge of the answer directly before or after the tag, spaces aside. A JSON string cannot
    /// hold a line break, so such a tag is not the content of one.
    private static func standsOnItsLine(_ bytes: [UInt8], tagAt index: Int) -> Bool {
        let blank: Set<UInt8> = [UInt8(ascii: " "), UInt8(ascii: "\t")]
        var before = index - 1
        while before >= 0, blank.contains(bytes[before]) { before -= 1 }
        var after = index + closing.count
        while after < bytes.count, blank.contains(bytes[after]) { after += 1 }
        return before < 0 || isLineBreak(bytes[before]) || after >= bytes.count || isLineBreak(bytes[after])
    }

    private static func end(ofTag tag: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        var index = start
        while index < bytes.count {
            if matches(tag, in: bytes, at: index) { return index + tag.count }
            index += 1
        }
        return nil
    }

    /// `tag` (lowercase ASCII) at `index`, in any case.
    private static func matches(_ tag: [UInt8], in bytes: [UInt8], at index: Int) -> Bool {
        guard bytes[index] == tag[0], index + tag.count <= bytes.count else { return false }
        return tag.indices.allSatisfy { offset in
            let byte = bytes[index + offset]
            let isCapital = byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z")
            return (isCapital ? byte + 32 : byte) == tag[offset]
        }
    }

    private static func isLineBreak(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r")
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || isLineBreak(byte)
    }
}
