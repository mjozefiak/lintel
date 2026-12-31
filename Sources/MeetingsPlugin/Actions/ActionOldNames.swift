import CryptoKit
import Foundation
import LintelKit

/// A name a card's text still has after its speaker was named otherwise (LIN-144): "Cześć Anno" on a card whose
/// recipient is now Tomek, or "Mówca 2" when no speaker is called that any more. The text is never changed here: the
/// card asks, and the user corrects it or says that it is right. Only for a card that can still be approved, and nothing
/// of the question is written; a wrong hit costs one click, so the rule is wide.
enum ActionOldNames {
    struct Found: Equatable {
        var field: ActionFieldID
        /// The words as the text has them.
        var names: [String]
        /// What the user's "Text Is Right" answers: this text of this field under the names of now.
        var key: String
    }

    /// The generic labels that are asked about with their number (`NotesGuard.isGenericLabel`); without one they are
    /// everyday words ("ja", "inni").
    private static let numberedLabels: Set<String> = ["speaker", "mowca", "rozmowca", "uczestnik", "participant"]

    /// What may follow the common start of a name: the cases of Polish, the vocative among them.
    private static let endings: Set<String> = [
        "", "a", "e", "i", "y", "u", "o", "ie", "em", "iem", "owi", "om", "ze", "ego", "emu", "im", "ej", "iej",
    ]

    /// `word` is the name word `name` in some case (both folded). `ActionText.isForm`, and the common start of the name
    /// with a known ending, which takes the vocatives of a greeting too: "Anno", "Kasiu", "Marku", "Piotrze".
    static func isSaid(_ word: String, of name: String) -> Bool {
        if ActionText.isForm(word, of: name) { return true }
        // "Dawid" → "Dawidzie", "Robert" → "Robercie".
        if name.hasSuffix("d") && word == name + "zie" { return true }
        if name.hasSuffix("t") && word == name.dropLast() + "cie" { return true }
        // "Jerzy" → "Jerzego", "Jerzemu".
        if name.hasSuffix("y") && (word == name.dropLast() + "ego" || word == name.dropLast() + "emu") { return true }
        // "Jerzy" → "Jerzym", "Antoni" → "Antonim".
        if (name.hasSuffix("y") || name.hasSuffix("i")) && word == name + "m" { return true }
        // "Maja" → "Mai".
        if name.hasSuffix("aja") && word == name.dropLast(2) + "i" { return true }
        // "Kacper" → "Kacpra", "Sylwester" → "Sylwestrze", "Aleksander" → "Aleksandra", also a woman's name: a
        // question too many costs less than the wrong person.
        if ["per", "der", "ster"].contains(where: name.hasSuffix) {
            let stem = name.dropLast(2) + "r"
            if ["a", "owi", "em", "ze"].contains(where: { word == stem + $0 }) { return true }
        }
        // "Maciek" → "Maćka", "Krzysiek" → "Krzyśku": only these endings, "Macki" is a word.
        if ["ciek", "niek", "siek", "ziek"].contains(where: name.hasSuffix) {
            let stem = name.dropLast(3) + "k"
            if ["a", "u", "owi", "iem"].contains(where: { word == stem + $0 }) { return true }
        }
        var stems = [name]
        // "Anna" → "Ann", "Kasia" → "Kasi".
        if name.hasSuffix("a") || name.hasSuffix("o") { stems.append(String(name.dropLast())) }
        // "Marek" → "Mark", "Paweł" → "Pawl".
        if name.hasSuffix("ek") || name.hasSuffix("el") { stems.append(String(name.dropLast(2) + name.suffix(1))) }
        return stems.contains { stem in
            stem.count >= 2 && word.hasPrefix(stem) && endings.contains(String(word.dropFirst(stem.count)))
        }
    }

    /// What `value`, sent back for `field`, confirms: the question about that field, when the value is the text the
    /// row has. `nil` for a changed text, which is an edit, and for a field nothing is asked about.
    static func confirmation(
        of field: ActionFieldID, value: ActionValue, in action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> Found? {
        let stored = action.fields.first { $0.id == field }?.value
        guard let stored, words(in: stored) == words(in: value) else { return nil }
        return found(in: action, speakers: speakers).first { $0.field == field }
    }

    private static func words(in value: ActionValue) -> String? {
        switch value {
        case .text(let text), .longText(let text): text
        default: nil
        }
    }

    static func found(in action: StoredAction, speakers: [MeetingsStore.SpeakerRow]) -> [Found] {
        guard action.isEditable else { return [] }
        let speakers = action.speakers(asSent: speakers)
        let renamed = renamed(action, speakers: speakers)
        let labels = speakers.map { ActionText.tokens($0.label) }
        return action.fields.compactMap { field in
            guard let text = words(in: field.value) else { return nil }
            let folded = ActionText.folded(text)
            let raw = folded.ranges.map { String(text[$0]) }
            var names: [String] = []
            for (index, word) in folded.tokens.enumerated() {
                // A name is written with a capital: "ale", "ani" or "len" in a sentence are words, not Ala, Ania
                // or Lena.
                if raw[index].first?.isUppercase == true,
                    renamed.contains(where: { person in
                        !person.now.contains(word) && person.old.contains { isSaid(word, of: $0) }
                    })
                {
                    names.append(raw[index])
                }
                // "Mówca 2" that nobody is called now.
                if numberedLabels.contains(word), index + 1 < folded.tokens.count,
                    folded.tokens[index + 1].allSatisfy(\.isNumber),
                    !labels.contains([word, folded.tokens[index + 1]])
                {
                    names.append("\(raw[index]) \(raw[index + 1])")
                }
            }
            var seen: Set<String> = []
            names = names.filter { seen.insert($0).inserted }
            guard !names.isEmpty else { return nil }
            let parts = [field.id.rawValue, text] + Set(renamed.map { $0.now.joined(separator: " ") }).sorted()
            let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{1}").utf8))
            let key = digest.map { String(format: "%02x", $0) }.joined()
            guard action.flags.confirmedTexts?.contains(key) != true else { return nil }
            return Found(field: field.id, names: names, key: key)
        }
    }

    /// The people on the card whose speaker is not called as the row has them: the words of the old name the new one
    /// does not have, and the words of the new one. The proposed people count too, and the names the user answered for
    /// on a list (`ActionFlags.confirmedVoices`), so an answer about the recipient does not hide the old name in the
    /// text.
    private static func renamed(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> [(old: [String], now: [String])] {
        func people(_ fields: [StoredActionField]) -> [ActionPerson] {
            fields.flatMap { field -> [ActionPerson] in
                if case .people(let people) = field.value { people } else { [] }
            }
        }
        let onCard = people(action.fields).flatMap { person in
            ActionText.fullName(person.speakerID.flatMap { action.label(ofSpeaker: $0, in: speakers) } ?? person.name)
        }
        let listed = (people(action.proposed) + people(action.fields)).compactMap { person in
            person.speakerID.map { (speakerID: $0, name: person.name) }
        }
        return (listed + ActionRenamedVoices.answeredNames(of: action))
            .compactMap { id, name in
                // For a speaker who is gone, the names of now are those of the people the card has: one the user
                // left on it is not asked about.
                guard Int64(id) != nil, !NotesGuard.isGenericLabel(name) else { return nil }
                let now = action.label(ofSpeaker: id, in: speakers).map(ActionText.fullName) ?? onCard
                let old = ActionText.fullName(name).filter { !now.contains($0) }
                return old.isEmpty ? nil : (old, now)
            }
    }
}
