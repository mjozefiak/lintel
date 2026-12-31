import Foundation
import LintelKit

/// A card for a person whose voice was named otherwise since it was found, while its quote still has the old name:
/// "Marek, weźmiesz to?" on a card that is now for Tomek. The card asks whether the list is right, until the user says
/// so or changes that person; what they say holds for the name they saw. Read from the row every time, so it is the same after a restart, and never written into
/// the row's state: it only adds a question to a card that can still be approved.
enum ActionRenamedVoices {
    /// Whom the card asks about, list by list, by the names as they are now.
    static func asked(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> [(field: ActionFieldID, names: [String])] {
        guard action.isEditable, let quote = action.quote else { return [] }
        // A name is written with a capital, as in the text of a card (`ActionOldNames.found`).
        let folded = ActionText.folded(quote)
        let said = zip(folded.tokens, folded.ranges).compactMap { word, range in
            quote[range].first?.isUppercase == true ? word : nil
        }
        return action.fields.compactMap { field -> (field: ActionFieldID, names: [String])? in
            guard case .people(let people) = field.value else { return nil }
            let found = listed(field.id, in: action.proposed)
            let names = people.compactMap { person -> String? in
                guard let id = person.speakerID,
                    // An address taken for the old name, and a speaker who is gone, have questions of their own.
                    !MeetingActionMapping.isOfAnotherSpeaker(person, of: action, speakers: speakers),
                    let label = action.label(ofSpeaker: id, in: speakers),
                    // The user's own voice is found under "Your name" while its label stays "Ja" (`NotesUtterance`).
                    !(label == SpeakerLabels.me && speakers.contains { String($0.id) == id && $0.isSelf })
                else { return nil }
                let now = ActionText.fullName(label)
                // Answered for under this name; a surname added since is the same name.
                let answered = confirmedNames(field.id, id, of: action)
                guard !answered.contains(where: { $0.isEmpty ? now.isEmpty : $0.allSatisfy(now.contains) })
                else { return nil }
                // What the voice was called when the card was found, or when the user answered for it (a person they
                // put on the card was found under no name); a label that was no name is said by nobody.
                let old = (found.filter { $0.speakerID == id }.map(\.name) + answered.map { $0.joined(separator: " ") })
                    .filter { !NotesGuard.isGenericLabel($0) }
                    .flatMap(ActionText.fullName)
                    .filter { !now.contains($0) }
                let isStillSaid = said.contains { word in
                    !now.contains(word) && old.contains { ActionOldNames.isSaid(word, of: $0) }
                }
                return isStillSaid ? label : nil
            }
            return names.isEmpty ? nil : (field.id, names)
        }
    }

    /// The voices of `field` that the user's change of the list to `value` answers for, as `ActionFlags.confirmedVoices`
    /// keeps them, each under the name the user saw, which is the one `value` has: the voice may be called otherwise by
    /// now. Everybody when the list goes back as the card showed it ("Looks Right"), whom the user put on it, and whom
    /// they give an address where the one on the card was taken for another name. Somebody else's address, or another
    /// person added or taken off, says nothing about the rest.
    static func answered(
        by value: ActionValue, in field: ActionFieldID, of action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> [String] {
        let speakers = action.speakers(asSent: speakers)
        // The list as the card showed it, which may be without a suggestion the row still has.
        let action = MeetingActionMapping.withoutGoneSuggestions(action, speakers: speakers)
        guard case .people(let after) = value, let stored = action.fields.first(where: { $0.id == field })
        else { return [] }
        let before = listed(field, in: action.fields)
        let isAsShown = MeetingActionMapping.named(stored.value, of: action, speakers: speakers) == value
        return after.compactMap { person in
            guard let id = person.speakerID else { return nil }
            let was = before.first { $0.speakerID == id }
            let isAnswered =
                isAsShown || was == nil
                || was.map { MeetingActionMapping.isOfAnotherSpeaker($0, of: action, speakers: speakers) } == true
                    && !(person.address ?? "").allSatisfy(\.isWhitespace)
            guard isAnswered, action.label(ofSpeaker: id, in: speakers) != nil else { return nil }
            return prefix(field, id) + ActionText.fullName(person.name).joined(separator: " ")
        }
    }

    /// Every name a voice was answered for under, on any list of the card.
    static func answeredNames(of action: StoredAction) -> [(speakerID: String, name: String)] {
        (action.flags.confirmedVoices ?? []).compactMap { entry in
            let parts = entry.split(separator: "/", omittingEmptySubsequences: false)
            return parts.count == 3 ? (String(parts[1]), String(parts[2])) : nil
        }
    }

    private static func listed(_ field: ActionFieldID, in fields: [StoredActionField]) -> [ActionPerson] {
        guard case .people(let people)? = fields.first(where: { $0.id == field })?.value else { return [] }
        return people
    }

    /// The names of a voice the user answered for on a list, each as the words it is compared by.
    private static func confirmedNames(_ field: ActionFieldID, _ speakerID: String, of action: StoredAction)
        -> [[String]]
    {
        let prefix = prefix(field, speakerID)
        return (action.flags.confirmedVoices ?? []).filter { $0.hasPrefix(prefix) }
            .map { $0.dropFirst(prefix.count).split(separator: " ").map(String.init) }
    }

    private static func prefix(_ field: ActionFieldID, _ speakerID: String) -> String {
        "\(field.rawValue)/\(speakerID)/"
    }
}
