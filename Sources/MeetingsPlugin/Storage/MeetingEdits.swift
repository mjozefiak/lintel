import Foundation
import LintelCore

/// The edits a person makes to a meeting that must stay in the owner: the title, a speaker's name and "this is
/// me", as the Notes workspace asks for them (`MeetingNoteSource`, `NoteSourceEditing` semantics: an unknown
/// speaker is `notFound`, "this is me" on a recording is `refused`). The meeting window keeps its own earlier
/// behaviour (it guards in the model and calls the store directly); only `visible` is shared.
enum MeetingEdits {
    enum Failure: Error, Equatable {
        /// There is no such meeting or speaker.
        case notFound
        /// The edit is not allowed now (a recording in progress, tracks instead of speakers).
        case refused
    }

    /// The text without invisible characters, trimmed.
    static func visible(_ text: String) -> String {
        MarkdownText.cleaned(text, keepNewlines: false).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Two names are the same person's when they read the same, whatever the case or invisible characters.
    static func sameName(_ lhs: String, _ rhs: String) -> Bool {
        let left = visible(lhs)
        let right = visible(rhs)
        return !left.isEmpty && left.compare(right, options: [.caseInsensitive], locale: nil) == .orderedSame
    }

    /// The other speaker that already has `name`, when merging is possible: never for a generic label, a meeting
    /// with tracks instead of speakers or one that is recorded or processed. The meeting window and Notes ask this.
    static func speakerHolding(_ name: String, besides speakerID: Int64, in document: MeetingDocument)
        -> MeetingDocument.Speaker?
    {
        guard document.speakerMode != .channels, !document.status.isActive, !NotesGuard.isGenericLabel(visible(name))
        else { return nil }
        return document.speakers.first { $0.id != speakerID && sameName($0.label, name) }
    }

    /// Sets the title; a blank one clears it. The notes stay current (the title is not part of them).
    static func renameTitle(_ id: Int64, to title: String, in store: MeetingsStore) throws {
        try store.renameMeeting(id, title: visible(title))
    }

    /// Renames a speaker of the meeting; the notes become `stale`. A blank name or the same name changes nothing.
    static func renameSpeaker(_ speakerID: Int64, of meetingID: Int64, to name: String, in store: MeetingsStore)
        throws
    {
        guard let speaker = try store.speakers(meetingID: meetingID).first(where: { $0.id == speakerID }) else {
            throw Failure.notFound
        }
        let trimmed = visible(name)
        guard !trimmed.isEmpty, trimmed != speaker.label else { return }
        try store.renameSpeaker(speakerID, label: trimmed)
    }

    /// `renameSpeaker` with the record `undoRename` needs; `nil` when nothing changes.
    static func renameSpeakerRecording(
        _ speakerID: Int64, of meetingID: Int64, to name: String, in store: MeetingsStore
    ) throws -> MeetingsStore.SelfMarkRecord? {
        guard let speaker = try store.speakers(meetingID: meetingID).first(where: { $0.id == speakerID }) else {
            throw Failure.notFound
        }
        let trimmed = visible(name)
        guard !trimmed.isEmpty, trimmed != speaker.label else { return nil }
        return try store.renameSpeakerRecording(speakerID, label: trimmed)
    }

    /// Takes a rename of this meeting back (`MeetingsStore.undoRename`); `refused` when it must not.
    static func undoRename(
        _ record: MeetingsStore.SelfMarkRecord, speaker speakerID: Int64, of meetingID: Int64,
        in store: MeetingsStore
    ) throws {
        guard record.meetingID == meetingID else { throw Failure.notFound }
        guard try store.undoRename(record, speakerID: speakerID) else { throw Failure.refused }
    }

    /// Marks the speaker as the user and sets the notes `stale`. Refused for a meeting that is being recorded
    /// or has tracks instead of speakers; a speaker that is already the user changes nothing.
    static func markSelf(_ speakerID: Int64, of meetingID: Int64, in store: MeetingsStore) throws {
        guard try needsSelfMark(speakerID, of: meetingID, in: store) else { return }
        guard try store.markSelf(speakerID: speakerID) else { throw Failure.refused }
    }

    /// `markSelf` with the record `undoMarkSelf` needs; `nil` when the speaker is the user already.
    static func markSelfRecording(_ speakerID: Int64, of meetingID: Int64, in store: MeetingsStore) throws
        -> MeetingsStore.SelfMarkRecord?
    {
        guard try needsSelfMark(speakerID, of: meetingID, in: store) else { return nil }
        guard let record = try store.markSelfRecording(speakerID: speakerID) else { throw Failure.refused }
        return record
    }

    /// Takes a "To ja" of this meeting back (`MeetingsStore.undoMarkSelf`); `refused` when it must not.
    static func undoMarkSelf(_ record: MeetingsStore.SelfMarkRecord, of meetingID: Int64, in store: MeetingsStore)
        throws
    {
        guard record.meetingID == meetingID else { throw Failure.notFound }
        guard try store.undoMarkSelf(record) else { throw Failure.refused }
    }

    /// The checks both ways of "To ja" make first: `false` when the speaker is the user already.
    private static func needsSelfMark(_ speakerID: Int64, of meetingID: Int64, in store: MeetingsStore) throws -> Bool {
        guard let speaker = try store.speakers(meetingID: meetingID).first(where: { $0.id == speakerID }) else {
            throw Failure.notFound
        }
        guard !speaker.isSelf else { return false }
        guard try store.speakerMode(of: meetingID) != .channels,
            try store.recoverableMeeting(id: meetingID)?.status != .recording
        else { throw Failure.refused }
        return true
    }

    /// "Tak" on a suggestion: `name` becomes the speaker's name (the user's own) and the notes become `stale`.
    /// `notFound` when the speaker is not in the meeting or no longer suggests `name` (the screen was older than
    /// the row); `refused` while the meeting is recorded or processed.
    static func confirmName(_ name: String, speaker speakerID: Int64, of meetingID: Int64, in store: MeetingsStore)
        throws
    {
        try requireEditable(speakerID, of: meetingID, in: store)
        guard try store.confirmSuggestedName(speakerID: speakerID, name: name) else { throw Failure.notFound }
    }

    /// "Nie" on a suggestion: the speaker never gets `name` again and keeps its label; the notes stay current.
    /// The same refusals as `confirmName`.
    static func rejectName(_ name: String, speaker speakerID: Int64, of meetingID: Int64, in store: MeetingsStore)
        throws
    {
        try requireEditable(speakerID, of: meetingID, in: store)
        guard try store.rejectSuggestedName(speakerID: speakerID, name: name) else { throw Failure.notFound }
    }

    /// "Połącz": `speakerID` and `targetID` are one person (`MeetingsStore.mergeSpeaker`). `notFound` for a
    /// speaker that is not in the meeting, `refused` while it is recorded or processed or in `channels` mode.
    static func mergeSpeaker(_ speakerID: Int64, into targetID: Int64, of meetingID: Int64, in store: MeetingsStore)
        throws
    {
        do {
            try store.mergeSpeaker(speakerID, into: targetID, meetingID: meetingID)
        } catch MeetingsStore.MergeRefusal.notFound {
            throw Failure.notFound
        } catch MeetingsStore.MergeRefusal.refused {
            throw Failure.refused
        }
    }

    /// The speaker belongs to the meeting, and the meeting is not being recorded or processed (the finalization
    /// writes the speakers then).
    private static func requireEditable(_ speakerID: Int64, of meetingID: Int64, in store: MeetingsStore) throws {
        guard try store.speakers(meetingID: meetingID).contains(where: { $0.id == speakerID }) else {
            throw Failure.notFound
        }
        guard let status = try store.status(of: meetingID) else { throw Failure.notFound }
        guard status != .recording, status != .processing else { throw Failure.refused }
    }
}
