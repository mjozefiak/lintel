import Foundation
import LintelCore
import LintelKit
import Observation

/// What the user asked for a speaker in the transcript (LIN-144).
enum SpeakerChange: Equatable, Sendable {
    /// Asks first when another speaker of the note has the name (`SpeakerMergeOffer`).
    case rename(SpeakerPlace, name: String)
    /// "Keep Separate": two people with one name, so the name is saved.
    case keepSeparate(speakerID: String, name: String)
    /// "Keep Separate" after "Yes" on a suggestion of the name.
    case confirmSeparate(speakerID: String, name: String)
    /// "Merge": everything the first one said becomes the second one's. It cannot be taken back.
    case merge(speakerID: String, into: String)
    case markSelf(speakerID: String)
}

/// A speaker's name at one place of the transcript: the row whose name was clicked.
struct SpeakerPlace: Equatable, Sendable {
    var speakerID: String
    var block: Int
}

/// "Anna is already in this meeting. Merge?", under the line where the name was given.
struct SpeakerMergeOffer: Equatable, Sendable {
    /// The line of the speaker who was named; that speaker goes away on "Merge".
    var place: SpeakerPlace
    /// The speaker who has the name already, as the note showed it; this one stays on "Merge".
    var targetID: String
    var targetName: String
    var name: String
    /// "Yes" on a suggestion of the name rather than a typed one.
    var confirmsSuggestion = false
}

/// Naming the speakers of one open note: which name has its menu or its field, and the undo of what was changed.
/// The names themselves belong to the note's owner.
@MainActor @Observable
final class SpeakerNaming {
    /// The name that is a field now, and what is typed in it.
    var editor: SpeakerPlace?
    var draft = ""
    /// The name whose menu is open: it stays highlighted.
    var menu: SpeakerPlace?
    /// The question waiting for Merge, Keep Separate or Cancel (`NoteDocumentModel.mergeOffer`).
    var offer: SpeakerMergeOffer?
    /// A speaker was changed here: the transcript says that written notes change when they are written again.
    var showsNotice = false
    /// Sends a change to the owner; set by the workspace model. Without it the names are plain text.
    var perform: (@MainActor (SpeakerChange) -> Void)?
    /// ⌘Z of the names, one change per step. Its own stack: the window's holds the text of editors.
    @ObservationIgnored let undoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()
    /// The change on its way; the next one waits for it, so none is dropped.
    @ObservationIgnored var work: Task<Void, Never>?

    /// A name as the owner keeps it: without invisible characters, trimmed.
    static func cleaned(_ name: String) -> String {
        MarkdownText.cleaned(name, keepNewlines: false).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension NoteDocumentModel {
    /// The speaker of a transcript block when its name can be changed: a live note whose source takes edits.
    func nameableSpeaker(of block: NoteBlock) -> NoteSpeaker? {
        guard layerID == Self.transcriptLayerID, canEditSpeakers, speakerNaming.perform != nil, case .live = id,
            let speakerID = block.speakerID
        else { return nil }
        return speakers.first { $0.id == speakerID }
    }

    /// The question to show: only while both speakers are there and the other one still has that name.
    var mergeOffer: SpeakerMergeOffer? {
        guard canEditSpeakers, let offer = speakerNaming.offer,
            speakers.contains(where: { $0.id == offer.place.speakerID }),
            speakers.first(where: { $0.id == offer.targetID })?.name == offer.targetName
        else { return nil }
        return offer
    }

    /// "Merge".
    func acceptMerge() {
        guard let offer = mergeOffer else { return }
        speakerNaming.offer = nil
        speakerNaming.perform?(.merge(speakerID: offer.place.speakerID, into: offer.targetID))
    }

    /// "Keep Separate": the name is saved at both.
    func keepSpeakersSeparate() {
        guard let offer = mergeOffer else { return }
        speakerNaming.offer = nil
        let speakerID = offer.place.speakerID
        speakerNaming.perform?(
            offer.confirmsSuggestion
                ? .confirmSeparate(speakerID: speakerID, name: offer.name)
                : .keepSeparate(speakerID: speakerID, name: offer.name))
    }

    /// "Cancel" and Escape: nothing is saved.
    func cancelMerge() {
        speakerNaming.offer = nil
    }

    /// The name turns into a field. A field open elsewhere is saved first; a question still waiting is dropped, so
    /// nothing of it is saved.
    func beginRenaming(_ place: SpeakerPlace) {
        speakerNaming.offer = nil
        commitRenaming()
        guard let speaker = speakers.first(where: { $0.id == place.speakerID }) else { return }
        speakerNaming.draft = speaker.name
        speakerNaming.editor = place
    }

    /// Return, or the field loses the keyboard. An empty or unchanged name changes nothing.
    func commitRenaming() {
        guard let place = speakerNaming.editor else { return }
        speakerNaming.editor = nil
        let name = SpeakerNaming.cleaned(speakerNaming.draft)
        guard !name.isEmpty, let speaker = speakers.first(where: { $0.id == place.speakerID }), name != speaker.name
        else { return }
        speakerNaming.perform?(.rename(place, name: name))
    }

    /// Commits only the field of this place: a field that goes away late never closes the next one.
    func commitRenaming(at place: SpeakerPlace) {
        if speakerNaming.editor == place { commitRenaming() }
    }

    /// Escape.
    func cancelRenaming() {
        speakerNaming.editor = nil
    }

    /// "This is me"; nothing while the owner does not offer it.
    func markAsSelf(_ speakerID: String) {
        speakerNaming.offer = nil
        commitRenaming()
        guard speakers.first(where: { $0.id == speakerID })?.canMarkSelf == true else { return }
        speakerNaming.perform?(.markSelf(speakerID: speakerID))
    }
}
