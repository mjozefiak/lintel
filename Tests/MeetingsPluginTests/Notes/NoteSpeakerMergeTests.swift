import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// "… is already in this meeting. Merge?" asked from Notes (LIN-144): the meeting window's rule for "the same name".
@MainActor
private struct MergeRig {
    let base: NoteSourceRig
    let store: MeetingsStore
    let meeting: Int64
    let named: Int64
    let other: Int64
    let key = NoteKey(pluginID: "meetings", id: "merge-1")

    init(named label: String = "Łucja Żak", namedIsSelf: Bool = false, mode: String = "diarized") async throws {
        base = try await NoteSourceRig()
        store = try base.store
        meeting = try store.insertMeeting(uuid: "merge-1", startedAt: Date(), speechModelID: "m", status: .ready)
        named = try store.insertSpeaker(meetingID: meeting, label: label, isSelf: namedIsSelf, channel: .mic)
        other = try store.insertSpeaker(meetingID: meeting, label: "Mówca 2", isSelf: false, channel: .system)
        try store.write { [meeting] db in
            try db.execute(sql: "UPDATE meeting SET speaker_mode = ? WHERE id = ?", arguments: [mode, meeting])
        }
    }

    func holder(of name: String, besides speaker: Int64? = nil) async throws -> String? {
        try await base.source.speakerHolding(key, name: name, besides: String(speaker ?? other))
    }
}

@MainActor
@Suite("MeetingNoteSource: the speaker who has a name already")
struct NoteSpeakerMergeTests {
    @Test(
        "case, invisible characters and the way an accent is written do not make a second person",
        arguments: ["Łucja Żak", "łucja żak", "  ŁUCJA ŻAK\u{200B} ", "Łucja Z\u{307}ak"])
    func same(_ name: String) async throws {
        let rig = try await MergeRig()
        #expect(try await rig.holder(of: name) == String(rig.named))
    }

    @Test("a name without its accents is another name", arguments: ["Lucja Zak", "Łucja", "Kasia", "", "   "])
    func different(_ name: String) async throws {
        let rig = try await MergeRig()
        #expect(try await rig.holder(of: name) == nil)
    }

    @Test("the speaker who is named is not their own match")
    func itself() async throws {
        let rig = try await MergeRig()
        #expect(try await rig.holder(of: "Łucja Żak", besides: rig.named) == nil)
    }

    @Test("the user under the label Ja is asked about by nobody, whatever the name in Settings")
    func userByDefaultLabel() async throws {
        let rig = try await MergeRig(named: "Ja", namedIsSelf: true)
        #expect(try await rig.holder(of: "Ja") == nil)
    }

    @Test("the user under their own name is asked about like anyone, and stays the user after the merge")
    func userByOwnName() async throws {
        let rig = try await MergeRig(named: "Łucja Żak", namedIsSelf: true)
        #expect(try await rig.holder(of: "łucja żak") == String(rig.named))
        // The other way round: the user's own speaker takes the name another one has.
        #expect(try await rig.holder(of: "Mówca 2", besides: rig.named) == nil, "a default label is no name")
        try await rig.base.source.renameSpeaker(rig.key, speakerID: String(rig.other), to: "Ola")
        #expect(try await rig.holder(of: "ola", besides: rig.named) == String(rig.other))
        try await rig.base.source.mergeSpeakers(rig.key, speakerID: String(rig.named), into: String(rig.other))
        let speakers = try rig.store.speakers(meetingID: rig.meeting)
        #expect(speakers.map(\.label) == ["Ola"] && speakers.map(\.isSelf) == [true])
    }

    @Test("a meeting split into tracks cannot be merged, so nothing is asked")
    func tracks() async throws {
        let rig = try await MergeRig(mode: "channels")
        #expect(try await rig.holder(of: "Łucja Żak") == nil)
    }
}
