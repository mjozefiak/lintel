import Foundation
import LintelKit

/// What the text of an action says that is not so: Lintel adds no file to anything it prepares, and the actions of an
/// answer are proposals, so none of them is done. The prompt says both; this is the second safeguard, for Polish and
/// English words. A card with one asks, when it is made (`ActionCardContent`) and on every read as long as its text
/// says it (`MeetingActionMapping.claims`), and nothing is cut out of its text.
enum ActionTextClaim: String, CaseIterable, Sendable {
    /// A file is said to be attached, enclosed or sent with it.
    case attachment
    /// Something is said to be sent, booked or filed already.
    case done

    /// The claims of one action. `texts`: its title and text. A future sentence ("wyślę", "I'll send") is none.
    static func found(in texts: [String], kind: ActionKind) -> Set<ActionTextClaim> {
        // The words folded: lower case, no diacritics, `ł` as `l`, punctuation as spaces.
        let folded = texts.map { ActionText.fold($0) }
        var claims: Set<ActionTextClaim> = []
        // A task or an event names a file to work on; only words for somebody else claim to carry one.
        let carries = kind == .mail || kind == .message
        for text in folded {
            if matches(text, attached) || carries && matches(text, sentWith) { claims.insert(.attachment) }
            if matches(text, doneWords) { claims.insert(.done) }
        }
        if texts.contains(where: hasAttachmentLabel) { claims.insert(.attachment) }
        return claims
    }

    /// "Załącznik: cennik." heads a list of files. Read with its colon, which `ActionText.fold` drops; without one the
    /// word is only a word ("Wyślę załącznik w piątek").
    private static func hasAttachmentLabel(_ text: String) -> Bool {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .range(of: "\\b(?:za[łl]aczniki?|attachments?)\\s*:", options: .regularExpression) != nil
    }

    private static func matches(_ text: String, _ patterns: [String]) -> Bool {
        patterns.contains { text.range(of: "\\b(?:\($0))\\b", options: .regularExpression) != nil }
    }

    /// Never the bare stem "dołącz": "Dołączy cały zespół" is about people.
    private static let attached = [
        "zalaczam|zalaczamy|zalacza sie|zalaczyl(?:em|am|ismy|ysmy)|zalaczon(?:y|a|e|ym|ej|ych)",
        "w zalaczeniu|w zalacznik(?:u|ach)",
        "(?:dolaczam|dolaczamy|dolaczyl(?:em|am|ismy|ysmy)|dolaczon(?:y|a|e|ym|ej|ych))(?! (?:do|sie)\\b)",
        "attached|attaching|enclosed|enclosing",
        "see (?:the |my |our |your )?attachments?",
        "(?:i|we)(?: also| now)? attach(?! (?:great|much|importance|a lot|little|no)\\b)",
    ]

    private static let sentWith = [
        "(?:przesylam|przesylamy|wysylam|wysylamy)(?! (?:pozdrowienia|serdecznosci|usciski|zyczenia|serdeczne|cieple)\\b)",
        "here (?:is|s|are) (?:the|a|an|my|our|your)",
        "i (?:m|am) (?:sending|attaching)",
        "we (?:re|are) (?:sending|attaching)",
    ]

    private static let doneWords = [
        // Past, first person: "wysłałam", "założyliśmy". "Umówiliśmy się" is what the meeting agreed on.
        "(?:wyslal|przeslal|rozeslal|zalozyl|utworzyl|dodal|zaprosil|zaplanowal|wpisal|zglosil|napisal|zarezerwowal|ustawil)(?:em|am|ismy|ysmy)",
        "(?<!\\bsie )umowil(?:em|am|ismy|ysmy)(?! sie\\b)",
        "(?:zostal|zostala|zostalo|zostaly) (?:juz )?(?:wyslan|przeslan|zalozon|utworzon|dodan|zaplanowan|wpisan|zarezerwowan)(?:y|a|e)",
        // "jest wysłana" says it is done; "są zaplanowane" may be what the meeting agreed on, so those need "już".
        "(?:jest|sa) (?:juz )?(?:wyslan|przeslan|rozeslan)(?:y|a|e)",
        "(?:jest juz|sa juz|juz jest|juz sa) (?:zalozon|utworzon|dodan|zaplanowan|wpisan|zarezerwowan)(?:y|a|e)",
        "i (?:ve |have |also |already |just )*(?:sent|created|filed|opened|booked|scheduled|added|invited|shared|forwarded|emailed|set up)",
        "we (?:ve|have) (?:also |already |just )*(?:sent|created|filed|opened|booked|scheduled|added|invited|shared|forwarded|emailed|set up)",
        // Without "have" not "set up": "we set up a call every week" is no past.
        "we (?:also |already |just )*(?:sent|created|filed|opened|booked|scheduled|added|invited|shared|forwarded|emailed)",
        "(?:was|were) (?:already |also )?(?:sent|forwarded|emailed)",
        "(?:was|were) already (?:created|filed|opened|booked|scheduled|added|invited|shared)",
        "(?:has|have) (?:already |also )?been (?:sent|created|filed|opened|booked|scheduled|added|invited|shared|forwarded|emailed)",
    ]
}

/// The file a mail or a message is to carry, which Lintel cannot add (L0, 2026-12-18). The model names it; the name
/// shown is only words of the sentence the promise was quoted from, never a path, a link or an address.
struct ActionAttachment: Equatable, Sendable {
    /// `nil`: a file is needed and the sentence does not name it.
    var name: String?

    /// `claimed` as the words of the sentence of `line` that holds the quote, or `nil` when they are not there.
    /// `position` and `length`: the words of the quote among the words of `line`.
    static func confirmed(_ claimed: String?, line: String, position: Int, length: Int) -> String? {
        let wanted = ActionText.tokens(claimed)
        guard !wanted.isEmpty else { return nil }
        let folded = ActionText.folded(line)
        let count = folded.tokens.count
        guard position >= 0, position < count else { return nil }
        /// A full stop before the next word, so "raport.pdf" and "17.4" end nothing.
        func endsSentence(before index: Int) -> Bool {
            let gap = String(String.UnicodeScalarView(folded.gap(before: index, in: line)))
            return gap.range(of: "[.!?…][^\\s]*\\s", options: .regularExpression) != nil
        }
        var first = position
        while first > 0, !endsSentence(before: first) { first -= 1 }
        var end = min(position + max(length, 1), count)
        while end < count, !endsSentence(before: end) { end += 1 }
        guard end - first >= wanted.count else { return nil }
        for start in first...(end - wanted.count)
        where folded.tokens[start..<start + wanted.count].elementsEqual(wanted) {
            let name = String(
                line[folded.ranges[start].lowerBound..<folded.ranges[start + wanted.count - 1].upperBound])
            return isPathOrAddress(name) ? nil : name
        }
        return nil
    }

    private static func isPathOrAddress(_ text: String) -> Bool {
        text.range(
            of: #"[/\\@]|:\/\/|(?i)\bwww\.|[\p{L}\p{N}]\.(?:com|pl|io|net|org|eu|app|dev|ai|co|uk|de)\b"#,
            options: .regularExpression) != nil
    }
}
