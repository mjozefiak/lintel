import Foundation
import LintelKit

/// A card that went, or may have gone, is shown with the names it went with, whatever the speakers are called since
/// (LIN-144). The names and who the user was are kept in the card's flags when it is approved
/// (`MeetingsStore.sentSpeakers`); a card stored before that shows the names of now.
extension StoredAction {
    /// Approved, running or done, or with a try nobody can tell the outcome of.
    var keepsSentNames: Bool {
        switch state {
        case .holding, .running, .done: true
        default: flags.unconfirmedTry || failure == .unknownOutcome || state == .unknownOutcome
        }
    }

    /// The speakers as this card knows them: those of now, or those of its approval. Applying it twice changes
    /// nothing.
    func speakers(asSent speakers: [MeetingsStore.SpeakerRow]) -> [MeetingsStore.SpeakerRow] {
        guard keepsSentNames, let sent = flags.sent else { return speakers }
        return speakers.map {
            MeetingsStore.SpeakerRow(
                id: $0.id, label: sent.names[String($0.id)] ?? $0.label, isSelf: $0.id == sent.me, channel: $0.channel)
        }
    }

    /// The label of the speaker `id` names, as this card knows the speakers; `nil` when there is none such any more.
    func label(ofSpeaker id: String, in speakers: [MeetingsStore.SpeakerRow]) -> String? {
        speakers.first { String($0.id) == id }?.label ?? (keepsSentNames ? flags.sent?.names[id] : nil)
    }

    /// The name of who said the quoted sentence, the same way.
    var shownSpeakerName: String? {
        guard keepsSentNames, let sent = flags.sent, let id = speakerID ?? quoteSpeakerID else { return speakerName }
        return sent.names[String(id)] ?? speakerName
    }
}
