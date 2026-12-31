import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// "This is me" from Notes, and its undo (LIN-144): a diarized meeting with written notes and two voices.
@MainActor
private struct SelfMarkRig {
    /// A speaker row as the database has it, every column that "This is me" or a rename writes.
    struct Voice: Equatable {
        var label: String
        var isSelf: Bool
        var source: String
        var status: String
        var suggested: String?
    }

    let base: NoteSourceRig
    let store: MeetingsStore
    let meeting: Int64
    /// The voice the user says is theirs: a default label with a name suggestion waiting.
    let other: Int64
    /// The second voice.
    let second: Int64
    let key = NoteKey(pluginID: "meetings", id: "self-1")

    init(someoneIsMe: Bool) async throws {
        base = try await NoteSourceRig()
        store = try base.store
        meeting = try store.insertMeeting(uuid: "self-1", startedAt: Date(), speechModelID: "m", status: .ready)
        other = try store.insertSpeaker(meetingID: meeting, label: "Mówca 2", isSelf: false, channel: .system)
        second = try store.insertSpeaker(
            meetingID: meeting, label: someoneIsMe ? "Ja" : "Mówca 3", isSelf: someoneIsMe, channel: .mic)
        try store.write { [meeting, other] db in
            try db.execute(
                sql: """
                    UPDATE meeting SET speaker_mode = 'diarized', notes_markdown = 'Notes', notes_status = 'ok',
                        notes_generated_at = 100
                    WHERE id = ?
                    """,
                arguments: [meeting])
            try db.execute(
                sql: """
                    UPDATE meeting_speaker SET name_status = 'suggested', suggested_name = 'Tomek' WHERE id = ?
                    """,
                arguments: [other])
        }
    }

    func speakers() throws -> [Voice] {
        try store.read { [meeting] db in
            try GRDB.Row.fetchAll(
                db, sql: "SELECT * FROM meeting_speaker WHERE meeting_id = ? ORDER BY id", arguments: [meeting]
            ).map {
                Voice(
                    label: $0["label"], isSelf: $0["is_self"], source: $0["name_source"], status: $0["name_status"],
                    suggested: $0["suggested_name"])
            }
        }
    }

    func notesStatus() throws -> String? {
        try store.read { [meeting] db in
            try String.fetchOne(db, sql: "SELECT notes_status FROM meeting WHERE id = ?", arguments: [meeting])
        }
    }

    func markSelf() async throws -> NoteSelfMark {
        try #require(try await base.source.markSelfUndoably(key, speakerID: String(other)))
    }

    func undo(_ mark: NoteSelfMark) async throws {
        try await base.source.undoMarkSelf(key, mark)
    }

    func rename(_ speaker: Int64, to name: String) async throws -> NoteRenameMark {
        try #require(try await base.source.renameSpeakerUndoably(key, speakerID: String(speaker), to: name))
    }

    func undoRename(_ mark: NoteRenameMark) async throws {
        try await base.source.undoRenameSpeaker(key, mark)
    }

    /// The first notes of the meeting are being written: no text yet.
    func startWriting() throws {
        try store.write { [meeting] db in
            try db.execute(
                sql: """
                    UPDATE meeting SET notes_markdown = NULL, notes_generated_at = NULL, notes_status = 'running'
                    WHERE id = ?
                    """,
                arguments: [meeting])
        }
    }
}

@MainActor
@Suite("MeetingNoteSource: This is me and its undo")
struct NoteSelfMarkTests {
    @Test("the user was somebody else: the undo puts both speakers back as they were, and the notes")
    func somebodyElseWasMe() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let before = try rig.speakers()
        let mark = try await rig.markSelf()
        let marked = try rig.speakers()
        #expect(marked.map(\.isSelf) == [true, false])
        #expect(marked[0].label == "Ja" && marked[1].label.hasPrefix(SpeakerLabels.numberedPrefix))
        #expect(try rig.notesStatus() == "stale")
        try await rig.undo(mark)
        #expect(try rig.speakers() == before)
        #expect(try rig.notesStatus() == "ok")
    }

    @Test("nobody was the user: the undo takes the flag off and keeps the suggestion that waited")
    func nobodyWasMe() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: false)
        let before = try rig.speakers()
        let mark = try await rig.markSelf()
        #expect(try rig.speakers().map(\.isSelf) == [true, false])
        try await rig.undo(mark)
        #expect(try rig.speakers() == before)
        #expect(before[0].suggested == "Tomek")
        #expect(try rig.notesStatus() == "ok")
    }

    @Test("a speaker renamed in between refuses the undo and nothing changes")
    func renamedInBetween() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let mark = try await rig.markSelf()
        try await rig.base.source.renameSpeaker(rig.key, speakerID: String(rig.second), to: "Kasia")
        let renamed = try rig.speakers()
        await #expect(throws: MeetingEdits.Failure.refused) { try await rig.undo(mark) }
        #expect(try rig.speakers() == renamed)
        #expect(try rig.notesStatus() == "stale")
    }

    @Test("notes written again in between stay out of date after the undo")
    func notesWrittenInBetween() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let before = try rig.speakers()
        let mark = try await rig.markSelf()
        try rig.store.write { [meeting = rig.meeting] db in
            try db.execute(
                sql: """
                    UPDATE meeting SET notes_markdown = 'Written with the new name', notes_status = 'ok',
                        notes_generated_at = 200
                    WHERE id = ?
                    """,
                arguments: [meeting])
        }
        try await rig.undo(mark)
        #expect(try rig.speakers() == before)
        #expect(try rig.notesStatus() == "stale")
    }

    @Test("the undo refuses a recording and a meeting split into tracks", arguments: ["recording", "channels"])
    func refused(_ state: String) async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let mark = try await rig.markSelf()
        try rig.store.write { [meeting = rig.meeting] db in
            let column = state == "recording" ? "status" : "speaker_mode"
            try db.execute(sql: "UPDATE meeting SET \(column) = ? WHERE id = ?", arguments: [state, meeting])
        }
        let marked = try rig.speakers()
        await #expect(throws: MeetingEdits.Failure.refused) { try await rig.undo(mark) }
        #expect(try rig.speakers() == marked)
    }

    @Test("a rename taken back keeps where the name came from and the suggestion that waited")
    func renameUndone() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let before = try rig.speakers()
        let mark = try await rig.rename(rig.other, to: "Ola")
        #expect(try rig.notesStatus() == "stale")
        try await rig.undoRename(mark)
        #expect(try rig.speakers() == before)
        #expect(before[0].source == "default" && before[0].suggested == "Tomek")
        #expect(try rig.notesStatus() == "ok")
    }

    @Test("This is me, then a rename: one undo after the other puts everything back")
    func markThenRename() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let before = try rig.speakers()
        let mark = try await rig.markSelf()
        let renaming = try await rig.rename(rig.second, to: "Kasia")
        try await rig.undoRename(renaming)
        try await rig.undo(mark)
        #expect(try rig.speakers() == before)
        #expect(try rig.notesStatus() == "ok")
    }

    @Test("a rename of a speaker changed since is not taken back")
    func renamedAgain() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let mark = try await rig.rename(rig.other, to: "Ola")
        try await rig.base.source.renameSpeaker(rig.key, speakerID: String(rig.other), to: "Ewa")
        let renamed = try rig.speakers()
        await #expect(throws: MeetingEdits.Failure.refused) { try await rig.undoRename(mark) }
        #expect(try rig.speakers() == renamed)
    }

    @Test("another speaker renamed since keeps that name, and the notes stay out of date")
    func anotherRenamed() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let mark = try await rig.rename(rig.other, to: "Ola")
        try await rig.base.source.renameSpeaker(rig.key, speakerID: String(rig.second), to: "Kasia")
        try await rig.undoRename(mark)
        #expect(try rig.speakers().map(\.label) == ["Mówca 2", "Kasia"])
        #expect(try rig.notesStatus() == "stale")
    }

    @Test("an undo never says notes are being written again", arguments: [true, false])
    func neverRunningAgain(_ isRename: Bool) async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        try rig.startWriting()
        if isRename {
            let mark = try await rig.rename(rig.other, to: "Ola")
            try await rig.undoRename(mark)
        } else {
            let mark = try await rig.markSelf()
            try await rig.undo(mark)
        }
        #expect(try rig.notesStatus() == "stale")
    }

    @Test("an unchanged name gives no mark, and an unknown rename mark changes nothing")
    func nothingRenamed() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let none = try await rig.base.source.renameSpeakerUndoably(
            rig.key, speakerID: String(rig.other), to: "Mówca 2")
        #expect(none == nil)
        let before = try rig.speakers()
        await #expect(throws: MeetingNoteSourceError.notFound) { try await rig.undoRename(NoteRenameMark()) }
        #expect(try rig.speakers() == before)
    }

    @Test("a speaker who is the user gives no mark, and an unknown mark changes nothing")
    func nothingToUndo() async throws {
        let rig = try await SelfMarkRig(someoneIsMe: true)
        let none = try await rig.base.source.markSelfUndoably(rig.key, speakerID: String(rig.second))
        #expect(none == nil)
        let before = try rig.speakers()
        await #expect(throws: MeetingNoteSourceError.notFound) { try await rig.undo(NoteSelfMark()) }
        #expect(try rig.speakers() == before)
    }
}
