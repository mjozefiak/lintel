import Foundation

/// Which words of the transcript may stand for a name the guard could not confirm, so that the card can offer it as an
/// unconfirmed suggestion (LIN-124). Speech recognition writes a name in another case, by ear, or cut in two. Pure;
/// the words are folded as `ActionText.folded` makes them. Nothing here confirms a person: it only decides whether the
/// card shows the writer's name beside the question it asks anyway.
enum ActionPersonHint {
    static func isRecognisable(_ heard: String, as name: String, isEnglish: Bool) -> Bool {
        if heard == name { return true }
        guard !isEnglish else { return false }
        return ([heard] + spellings(of: heard)).contains { ActionText.isForm($0, of: name) }
            || isLongStem(heard, of: name)
    }

    /// Words that say the name after them is not meant: "nie Marcelinie", "instead of Mark".
    static let excluding: Set<String> = ["nie", "not", "never", "zamiast", "instead", "rather", "bez", "without"]

    /// The words before a name refuse the act itself: "nie wyślę tego Gertrudzie", "I won't send it to Mark".
    static func isRefusal(_ words: String) -> Bool {
        ActionRegex.contains("\\b(?:" + refusing + ") (?:\\w+ )?(?:" + acts + ")\\w*\\b", in: words)
    }

    private static let refusing = "nie|not|never|(?:won|don|didn|can|couldn|shouldn) t|wont|dont|didnt|cant"
    private static let acts =
        "wysl|wysyl|posl|posyl|pisz|napisz|zapros|zaprasz|dopis|dorzuc|doda|przekaz|przesl|przesyl|dzwon|zadzwon|umow"
        + "|umaw|wezm|zabior|wciag|send|email|mail|writ|invit|add|call|includ|bring|ask"

    /// Words that may stand between those and the name: "nie do Marka", "instead of Mark".
    static let beforeName: Set<String> = [
        "do", "dla", "z", "ze", "od", "to", "with", "for", "of", "than", "the", "pan", "pana", "panu", "pani", "panem",
        "mr", "mrs", "ms",
    ]

    /// "Dagmaże" is "Dagmarze" written by ear: the same sound has two spellings.
    private static func spellings(of word: String) -> [String] {
        [("z", "rz"), ("h", "ch")].flatMap { written, other in
            word.ranges(of: written).map { word.replacingCharacters(in: $0, with: other) }
        }
    }

    /// A long name that keeps all but its last letter before a case ending: "Ambrożego" for "Ambroży". Never a shorter
    /// word than the name, so that "Julia" is not "Julian".
    private static func isLongStem(_ heard: String, of name: String) -> Bool {
        guard name.count >= 6, heard.count >= name.count else { return false }
        let shared = zip(heard, name).prefix { $0 == $1 }.count
        return shared >= name.count - 1 && caseEndings.contains(String(heard.dropFirst(shared)))
    }

    private static let caseEndings: Set<String> = [
        "a", "e", "i", "u", "o", "y", "ie", "em", "iem", "im", "ym", "ego", "iego", "emu", "iemu", "owi", "ej", "iej",
        "om",
    ]

    /// How many guests the words of an event's quote invite without naming them (LIN-124): one for a pronoun ("wezmę
    /// go", "with her"), two for "ty, ja i …" (the other one and somebody named), none otherwise.
    static func guestsMeant(in quote: String) -> Int {
        let words = ActionText.tokens(quote).joined(separator: " ")
        if ActionRegex.contains("\\b(ty ja i|ja ty i|you me and)\\b", in: words) { return 2 }
        return ActionRegex.contains("\\b(" + pronounGuests + ")\\b", in: words) ? 1 : 0
    }

    private static let inviting = "wezme|zabiore|zaprosze|dopisze|dorzuce|dodam|wciagne|biore"
    private static let pronounGuests =
        "(?:" + inviting + ") (?:go|ja|ich|je|was|cie|ciebie)|(?:go|ja|ich|je|was|cie|ciebie) (?:" + inviting + ")"
        + "|ty i ja|ja i ty|z (?:nim|nia|nimi|toba|wami)|(?:nas|was) (?:dwoje|dwoch|dwie|dwojke|troje|trzech|trojke)"
        + "|you and (?:me|i)|me and you|with (?:him|her|them|you)|(?:invite|add|bring|include) (?:him|her|them|you)"
        + "|(?:the two of us|the three of us|both of you|both of us)"
}
