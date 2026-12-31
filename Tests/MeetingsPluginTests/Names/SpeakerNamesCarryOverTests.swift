import Foundation
import GRDB
import LintelPersistence
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import MeetingsPlugin

/// A second finalization (`applySpeakerPlan` again, after a crash or "Dokończ") keeps what the user decided about
/// names (spec `2026-11-25-meeting-speaker-names`, Edge Cases, "Ponowna finalizacja"), on the real encrypted store.
/// All names are fictional.
@Suite struct SpeakerNamesCarryOverTests {
    private struct Fixture {
        let store: MeetingsStore
        let directory: TemporaryDirectory
        let meeting: Int64
        let segments: [Int64]
    }

    /// Six segments: 0–1 the owner, 2–3 the first caller, 4–5 the second. `texts` gives the transcript said in
    /// them, by segment index; a segment it does not cover says nothing nameable. `count` adds further callers'
    /// segments after those six.
    private func fixture(texts: [String] = [], count: Int = 6) throws -> Fixture {
        let directory = try TemporaryDirectory()
        let store = try MeetingsStore.open(in: directory.url, keys: testKeys())
        let meeting = try store.insertMeeting(
            uuid: "m", startedAt: Date(timeIntervalSince1970: 1_000), speechModelID: "m", status: .ready)
        var segments: [Int64] = []
        for index in 0..<count {
            let text = texts.indices.contains(index) ? texts[index] : "Synthetic \(index)"
            segments.append(
                try store.insertSegment(
                    meetingID: meeting, channel: index < 2 ? .mic : .system, startMs: index * 1000,
                    endMs: index * 1000 + 900, text: text))
        }
        return Fixture(store: store, directory: directory, meeting: meeting, segments: segments)
    }

    /// One name refresh over the fixture's meeting, as the notes job runs it.
    private func refresh(
        _ f: Fixture, generator: ScriptedGenerator, knownNames: [String] = [], selfName: String = ""
    ) async throws -> MeetingSpeakerNames.Report {
        let document = try #require(try f.store.loadDocument(id: f.meeting))
        let report = await MeetingSpeakerNames.refresh(
            store: f.store, document: document, selfName: selfName,
            pass: SpeakerNamePass(generator: generator, knownNames: knownNames), conditions: .init(),
            knownNames: knownNames)
        return try #require(report)
    }

    private func plan(_ f: Fixture, swapped: Bool = false) -> SpeakerPlan {
        let first = swapped ? 2 : 1
        let second = swapped ? 1 : 2
        return SpeakerPlan(
            mode: .diarized,
            speakers: [
                .init(label: "Ja", isSelf: true, channel: .mic),
                .init(label: "Mówca 1", isSelf: false, channel: .system),
                .init(label: "Mówca 2", isSelf: false, channel: .system),
            ],
            assignments: [
                f.segments[0]: 0, f.segments[1]: 0, f.segments[2]: first, f.segments[3]: first,
                f.segments[4]: second, f.segments[5]: second,
            ])
    }

    /// The state of the speaker that now holds this segment.
    private func state(_ f: Fixture, segment: Int) throws -> MeetingsStore.SpeakerNameState {
        let speaker = try #require(
            try f.store.loadDocument(id: f.meeting)?.segments.first { $0.id == f.segments[segment] }?.speakerID)
        return try #require(try f.store.speakerNameStates(meetingID: f.meeting).first { $0.speakerID == speaker })
    }

    @Test func aUserNameAConfirmedNameAndRejectionsSurviveANewPlan() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        let first = try state(f, segment: 2)
        let second = try state(f, segment: 4)
        try f.store.renameSpeaker(first.speakerID, label: "Zofia Wysocka")
        try f.store.saveSpeakerNames(
            [
                .init(
                    speakerID: second.speakerID, label: "Mówca 2", source: .transcript, status: .suggested,
                    suggestedName: "Bogdan")
            ], evidence: [], meetingID: f.meeting)
        #expect(try f.store.rejectSuggestedName(speakerID: second.speakerID, name: "Bogdan"))
        try f.store.saveSpeakerNames(
            [
                .init(
                    speakerID: second.speakerID, label: "Mówca 2", source: .transcript, status: .suggested,
                    suggestedName: "Celina")
            ], evidence: [], meetingID: f.meeting)

        // The diarizer numbers the two callers the other way round this time: the segments decide, not the order.
        try f.store.applySpeakerPlan(plan(f, swapped: true), meetingID: f.meeting, diarizationModelID: nil)

        let user = try state(f, segment: 2)
        #expect(user.label == "Zofia Wysocka")
        #expect(user.source == .user)
        #expect(user.status == .confirmed)
        let rejected = try state(f, segment: 4)
        #expect(rejected.rejectedNames == ["Bogdan"])
        // An automatic suggestion is not the user's: it is computed again, never carried.
        #expect(rejected.suggestedName == nil)
        #expect(rejected.label == "Mówca 1")
        #expect(rejected.source == .default)
        // The plan still decides who the owner is.
        let owner = try state(f, segment: 0)
        #expect(owner.isSelf && owner.source == .me)
    }

    /// The speakers marked "me", by the segment index each one holds.
    private func owners(_ f: Fixture) throws -> [Int64] {
        try f.store.speakers(meetingID: f.meeting).filter(\.isSelf).map(\.id)
    }

    @Test func toJaSurvivesANewPlanAndTheMicrophoneSpeakerLosesIt() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        #expect(try f.store.markSelf(speakerID: try state(f, segment: 2).speakerID))

        // The diarizer numbers the callers the other way round: the segments say who the user is.
        try f.store.applySpeakerPlan(plan(f, swapped: true), meetingID: f.meeting, diarizationModelID: nil)

        let chosen = try state(f, segment: 2)
        #expect(chosen.isSelf)
        #expect(chosen.label == "Ja")
        #expect(chosen.source == .me && chosen.status == .confirmed)
        let microphone = try state(f, segment: 0)
        #expect(!microphone.isSelf)
        #expect(microphone.label == "Mówca 3")
        #expect(microphone.source == .default)
        #expect(try owners(f) == [chosen.speakerID])

        // Finalized a third time, the choice is still there.
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        #expect(try state(f, segment: 2).isSelf)
        #expect(try owners(f).count == 1)
    }

    @Test func toJaInARoomMeetingSurvivesAPlanThatNamesNobodyAsTheOwner() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        var room = plan(f)
        room.speakers = [
            .init(label: "Mówca 1", isSelf: false, channel: .mic),
            .init(label: "Mówca 2", isSelf: false, channel: .mic),
            .init(label: "Mówca 3", isSelf: false, channel: .mic),
        ]
        try f.store.applySpeakerPlan(room, meetingID: f.meeting, diarizationModelID: nil)
        #expect(try f.store.markSelf(speakerID: try state(f, segment: 4).speakerID))

        try f.store.applySpeakerPlan(room, meetingID: f.meeting, diarizationModelID: nil)

        let chosen = try state(f, segment: 4)
        #expect(chosen.isSelf && chosen.label == "Ja")
        #expect(try owners(f) == [chosen.speakerID])
    }

    @Test func toJaKeepsTheNameTheUserGaveBeforeOrAfterIt() throws {
        for renamedFirst in [true, false] {
            let f = try fixture()
            defer { withExtendedLifetime(f.directory) {} }
            try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
            let speaker = try state(f, segment: 2).speakerID
            if renamedFirst { try f.store.renameSpeaker(speaker, label: "Zofia Wysocka") }
            #expect(try f.store.markSelf(speakerID: speaker))
            if !renamedFirst { try f.store.renameSpeaker(speaker, label: "Zofia Wysocka") }

            try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)

            let chosen = try state(f, segment: 2)
            #expect(chosen.isSelf, "renamed first: \(renamedFirst)")
            #expect(chosen.label == "Zofia Wysocka", "renamed first: \(renamedFirst)")
            #expect(chosen.source == (renamedFirst ? .me : .user), "renamed first: \(renamedFirst)")
            #expect(try owners(f) == [chosen.speakerID])
        }
    }

    /// The notes show `selfName` for the owner on either track, so the refresh that follows a second finalization
    /// gives it to nobody else, however sure the transcript is.
    @Test func anOwnerOnTheSystemTrackKeepsTheirNameToThemselves() async throws {
        let name = "Ala Testowa"
        let texts = (0..<4).map { "Synthetic \($0)" } + ["Dzień dobry, nazywam się Ala Testowa."]
        let f = try fixture(texts: texts)
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        #expect(try f.store.markSelf(speakerID: try state(f, segment: 2).speakerID))
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        #expect(try state(f, segment: 2).isSelf)

        let answer = """
            [{"speaker": "Mówca 2", "name": "Ala Testowa", "kind": "introduction", \
            "quote": "nazywam się Ala Testowa", "confidence": "high"}]
            """
        let report = try await refresh(f, generator: .answering(answer), selfName: name)
        #expect(report.written && report.pass.accepted.count == 1)

        let document = try #require(try f.store.loadDocument(id: f.meeting))
        let named = NotesUtterance.make(from: document, selfName: name).filter { $0.speaker == name }
        #expect(named.map(\.text).joined(separator: " ") == "Synthetic 2 Synthetic 3")
    }

    /// A merge of the user's speaker into another one is the user's choice too. The target keeps its default label
    /// until the next plan, which calls the user's speaker "Ja" like "To ja" does, never by an old number.
    @Test func aMergedOwnerIsStillTheOwnerAfterANewPlan() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        try f.store.mergeSpeaker(
            try state(f, segment: 0).speakerID, into: try state(f, segment: 4).speakerID, meetingID: f.meeting)

        // The diarizer still hears the merged person as two speakers; the one with more of their segments wins.
        var again = plan(f)
        again.assignments[f.segments[1]] = 2
        again.assignments[f.segments[0]] = 0
        try f.store.applySpeakerPlan(again, meetingID: f.meeting, diarizationModelID: nil)

        let chosen = try state(f, segment: 4)
        #expect(chosen.isSelf && chosen.label == "Ja")
        #expect(try owners(f) == [chosen.speakerID])
    }

    @Test func theOwnerThePlanPickedIsNotCarriedOverTheNewPlansPick() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)

        // Nobody pressed "To ja": a new plan that hears the owner in other segments is believed.
        var again = plan(f)
        again.assignments[f.segments[0]] = 1
        again.assignments[f.segments[1]] = 1
        again.assignments[f.segments[2]] = 0
        again.assignments[f.segments[3]] = 0
        try f.store.applySpeakerPlan(again, meetingID: f.meeting, diarizationModelID: nil)

        #expect(try state(f, segment: 2).isSelf)
        #expect(try !state(f, segment: 0).isSelf)
        #expect(try state(f, segment: 0).label == "Mówca 1")
    }

    /// Naming the speaker the plan marked "me" is the user's word that this one is them.
    @Test func theOwnerTheUserNamedStaysTheOwner() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        try f.store.renameSpeaker(try state(f, segment: 0).speakerID, label: "Zofia Wysocka")

        var again = plan(f)
        again.assignments[f.segments[0]] = 1
        again.assignments[f.segments[1]] = 1
        again.assignments[f.segments[2]] = 0
        again.assignments[f.segments[3]] = 0
        try f.store.applySpeakerPlan(again, meetingID: f.meeting, diarizationModelID: nil)

        let named = try state(f, segment: 0)
        #expect(named.isSelf && named.label == "Zofia Wysocka" && named.source == .user)
        #expect(try owners(f) == [named.speakerID])
        #expect(try state(f, segment: 2).label == "Mówca 3")
    }

    /// A plan without an owner of its own that puts each segment, in order, at the speaker with that number.
    private func room(_ f: Fixture, _ speakers: [Int]) -> SpeakerPlan {
        SpeakerPlan(
            mode: .diarized,
            speakers: (0...(speakers.max() ?? 0)).map {
                .init(label: "Mówca \($0 + 1)", isSelf: false, channel: .mic)
            },
            assignments: Dictionary(uniqueKeysWithValues: zip(f.segments, speakers)))
    }

    private func reject(_ f: Fixture, _ name: String, speaker: Int64) throws {
        try f.store.saveSpeakerNames(
            [
                .init(
                    speakerID: speaker, label: "Mówca", source: .transcript, status: .suggested, suggestedName: name)
            ], evidence: [], meetingID: f.meeting)
        #expect(try f.store.rejectSuggestedName(speakerID: speaker, name: name))
    }

    /// "To ja" at one speaker and a name or only a refused name at another, both heard most in the same new
    /// speaker: the other one takes it, and "To ja" goes to the next speaker that has the user's segments.
    @Test func toJaNeverPushesOutANameOrARejection() throws {
        for isNamed in [true, false] {
            let f = try fixture(count: 7)
            defer { withExtendedLifetime(f.directory) {} }
            try f.store.applySpeakerPlan(
                room(f, [0, 0, 0, 0, 0, 1, 1]), meetingID: f.meeting, diarizationModelID: nil)
            #expect(try f.store.markSelf(speakerID: try state(f, segment: 0).speakerID))
            let other = try state(f, segment: 5).speakerID
            try reject(f, "Bogdan", speaker: other)
            if isNamed { try f.store.renameSpeaker(other, label: "Zofia Wysocka") }

            // Three of the user's segments and both of the other speaker's end up in one new speaker, two elsewhere.
            try f.store.applySpeakerPlan(
                room(f, [0, 0, 0, 1, 1, 0, 0]), meetingID: f.meeting, diarizationModelID: nil)

            if isNamed {
                let kept = try state(f, segment: 5)
                #expect(kept.label == "Zofia Wysocka")
                #expect(kept.rejectedNames == ["Bogdan"])
                let chosen = try state(f, segment: 3)
                #expect(chosen.isSelf && chosen.label == "Ja" && chosen.status == .confirmed)
                #expect(try owners(f) == [chosen.speakerID])
            } else {
                // A refused name needs no seat: "To ja" stays on the speaker with three of the user's segments,
                // and the refusal is joined onto it.
                let chosen = try state(f, segment: 5)
                #expect(chosen.isSelf && chosen.label == "Ja" && chosen.status == .confirmed)
                #expect(chosen.rejectedNames == ["Bogdan"])
                #expect(try !state(f, segment: 3).isSelf)
                #expect(try owners(f) == [chosen.speakerID])
            }
        }
    }

    /// A speaker with only refused names needs no seat: "To ja" keeps the new speaker that holds most of its
    /// segments, and the refusals are joined onto it (independent review, second round, finding 1).
    @Test func aRefusedOnlySpeakerNeverTakesTheSeatFromToJa() throws {
        let f = try fixture(count: 21)
        defer { withExtendedLifetime(f.directory) {} }
        // The user is A, with 20 segments; B's one segment has a refused name.
        try f.store.applySpeakerPlan(
            room(f, Array(repeating: 0, count: 20) + [1]), meetingID: f.meeting, diarizationModelID: nil)
        #expect(try f.store.markSelf(speakerID: try state(f, segment: 0).speakerID))
        try reject(f, "Bogdan", speaker: try state(f, segment: 20).speakerID)

        // The new plan hears both as one speaker.
        try f.store.applySpeakerPlan(
            room(f, Array(repeating: 0, count: 21)), meetingID: f.meeting, diarizationModelID: nil)

        let one = try state(f, segment: 0)
        #expect(one.isSelf && one.label == "Ja")
        #expect(one.rejectedNames == ["Bogdan"])
        #expect(try owners(f) == [one.speakerID])
    }

    /// A refused-only speaker does not push "To ja" onto a stray segment when both fit on the shared voice
    /// (independent review, second round, finding 1, second layout).
    @Test func aRefusedOnlySpeakerDoesNotPushToJaToAStraySpeaker() throws {
        let f = try fixture(count: 24)
        defer { withExtendedLifetime(f.directory) {} }
        // A: 20 X segments and one stray Y segment. B: three X segments with a refused name.
        try f.store.applySpeakerPlan(
            room(f, Array(repeating: 0, count: 21) + Array(repeating: 1, count: 3)),
            meetingID: f.meeting, diarizationModelID: nil)
        #expect(try f.store.markSelf(speakerID: try state(f, segment: 0).speakerID))
        try reject(f, "Bogdan", speaker: try state(f, segment: 21).speakerID)

        // The new plan splits the X voice and gives the stray Y segment its own speaker.
        try f.store.applySpeakerPlan(
            room(f, Array(repeating: 0, count: 20) + [1] + Array(repeating: 0, count: 3)),
            meetingID: f.meeting, diarizationModelID: nil)

        let x = try state(f, segment: 0)
        #expect(x.isSelf && x.label == "Ja")
        #expect(x.rejectedNames == ["Bogdan"])
        #expect(try !state(f, segment: 20).isSelf)
        #expect(try owners(f) == [x.speakerID])
    }

    /// Keeping "To ja" and a name when each can have a speaker of its own (independent review, second round,
    /// finding 2, first layout).
    @Test func toJaAndANameBothStayWhenEachCanHaveItsOwnSpeaker() throws {
        let f = try fixture(count: 25)
        defer { withExtendedLifetime(f.directory) {} }
        // A: the user's 20 X segments. B: 3 X segments and 2 Z segments, renamed by the user.
        try f.store.applySpeakerPlan(
            room(f, Array(repeating: 0, count: 20) + Array(repeating: 1, count: 5)),
            meetingID: f.meeting, diarizationModelID: nil)
        #expect(try f.store.markSelf(speakerID: try state(f, segment: 0).speakerID))
        try f.store.renameSpeaker(try state(f, segment: 20).speakerID, label: "Zofia Wysocka")

        try f.store.applySpeakerPlan(
            room(f, Array(repeating: 0, count: 23) + Array(repeating: 1, count: 2)),
            meetingID: f.meeting, diarizationModelID: nil)

        let chosen = try state(f, segment: 0)
        #expect(chosen.isSelf && chosen.label == "Ja")
        let named = try state(f, segment: 23)
        #expect(!named.isSelf && named.label == "Zofia Wysocka")
        #expect(try owners(f) == [chosen.speakerID])
    }

    /// "To ja" is not moved onto a stray speaker to make room for a name when both can stay in place
    /// (independent review, second round, finding 2, second layout).
    @Test func toJaDoesNotMoveToAStraySpeakerToMakeRoomForAName() throws {
        let f = try fixture(count: 26)
        defer { withExtendedLifetime(f.directory) {} }
        // A: 20 X segments and one stray Y segment. B: 3 X and 2 Z segments, renamed.
        try f.store.applySpeakerPlan(
            room(f, Array(repeating: 0, count: 21) + Array(repeating: 1, count: 5)),
            meetingID: f.meeting, diarizationModelID: nil)
        #expect(try f.store.markSelf(speakerID: try state(f, segment: 0).speakerID))
        try f.store.renameSpeaker(try state(f, segment: 21).speakerID, label: "Zofia Wysocka")

        try f.store.applySpeakerPlan(
            room(
                f,
                Array(repeating: 0, count: 20) + [1] + Array(repeating: 0, count: 3)
                    + Array(repeating: 2, count: 2)),
            meetingID: f.meeting, diarizationModelID: nil)

        let chosen = try state(f, segment: 0)
        #expect(chosen.isSelf && chosen.label == "Ja")
        #expect(try !state(f, segment: 20).isSelf)
        let named = try state(f, segment: 24)
        #expect(!named.isSelf && named.label == "Zofia Wysocka")
        #expect(try owners(f) == [chosen.speakerID])
    }

    /// A speaker with both a name and "To ja" and a speaker with only a name, heard as one new speaker: the one
    /// seat keeps the name and the flag together, at 12 and at 13 new speakers (independent review, third round,
    /// finding 1).
    @Test func toJaAndItsNameShareTheOnlySeatAtEveryPlanSize() throws {
        for pads in [11, 12] {
            let f = try fixture(count: 4 + pads)
            defer { withExtendedLifetime(f.directory) {} }
            // A holds one segment, B three; every pad its own speaker.
            try f.store.applySpeakerPlan(
                room(f, [0, 1, 1, 1] + Array(2...(pads + 1))), meetingID: f.meeting, diarizationModelID: nil)
            try f.store.renameSpeaker(try state(f, segment: 0).speakerID, label: "Zofia Wysocka")
            let b = try state(f, segment: 1).speakerID
            try f.store.renameSpeaker(b, label: "Celina Nowak")
            #expect(try f.store.markSelf(speakerID: b))

            // The new plan hears A and B as one speaker: 12 or 13 new speakers in all.
            try f.store.applySpeakerPlan(
                room(f, Array(repeating: 0, count: 4) + Array(1...pads)), meetingID: f.meeting,
                diarizationModelID: nil)

            let kept = try state(f, segment: 1)
            #expect(kept.label == "Celina Nowak", "\(pads) pads")
            #expect(kept.isSelf && kept.source == .me && kept.status == .confirmed, "\(pads) pads")
            #expect(try owners(f) == [kept.speakerID], "\(pads) pads")
            // Zofia had no seat of her own, and the shared one keeps both of B's decisions.
            #expect(
                try !f.store.speakerNameStates(meetingID: f.meeting).contains { $0.label == "Zofia Wysocka" },
                "\(pads) pads")
        }
    }

    /// Speakers the user only refused a name for, sitting before the named ones, must not mix the seating's two
    /// kinds of index (independent review, third round, finding 2): no crash at 13 new speakers, and both names
    /// stay on the voices that hold most of their segments.
    @Test func refusedOnlySpeakersBeforeNamedOnesDoNotBreakTheSeating() throws {
        let f = try fixture(count: 17)
        defer { withExtendedLifetime(f.directory) {} }
        // Two refused-only speakers, then Zofia (three segments) and Celina (three more).
        try f.store.applySpeakerPlan(
            room(f, [0, 1, 2, 2, 2, 3, 3, 3] + Array(4...12)), meetingID: f.meeting, diarizationModelID: nil)
        try reject(f, "Bogdan", speaker: try state(f, segment: 0).speakerID)
        try reject(f, "Bogdan", speaker: try state(f, segment: 1).speakerID)
        try f.store.renameSpeaker(try state(f, segment: 2).speakerID, label: "Zofia Wysocka")
        try f.store.renameSpeaker(try state(f, segment: 5).speakerID, label: "Celina Nowak")

        // One new speaker takes Zofia's three and two of Celina's segments, another her last one: 13 new
        // speakers in all.
        try f.store.applySpeakerPlan(
            room(f, [1, 2, 0, 0, 0, 0, 0, 3] + Array(4...12)), meetingID: f.meeting, diarizationModelID: nil)

        #expect(try state(f, segment: 2).label == "Zofia Wysocka")
        #expect(try state(f, segment: 7).label == "Celina Nowak")
        #expect(try state(f, segment: 0).rejectedNames == ["Bogdan"])
        #expect(try state(f, segment: 1).rejectedNames == ["Bogdan"])
    }

    /// The joint matching picks the placement that keeps all three names with the most shared segments, not the
    /// first free speaker (independent review, second round, finding 3).
    @Test func namesLandOnTheSpeakersThatShareMostSegments() throws {
        let f = try fixture(count: 18)
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(
            room(f, Array(repeating: 0, count: 6) + Array(repeating: 1, count: 5) + Array(repeating: 2, count: 7)),
            meetingID: f.meeting, diarizationModelID: nil)
        try f.store.renameSpeaker(try state(f, segment: 0).speakerID, label: "Zofia Wysocka")
        try f.store.renameSpeaker(try state(f, segment: 6).speakerID, label: "Bogdan Lis")
        try f.store.renameSpeaker(try state(f, segment: 11).speakerID, label: "Celina Nowak")

        // A: X5 Y1, B: X3 W2, C: W4 V3. The new speakers are ordered Y, X, W, V, so taking the first free speaker
        // would put A on Y, B on X and C on W (8 shared segments) instead of A on X, B on W and C on V (10).
        let mapping = [1, 1, 1, 1, 1, 0] + [1, 1, 1, 2, 2] + [2, 2, 2, 2, 3, 3, 3]
        let newPlan = SpeakerPlan(
            mode: .diarized,
            speakers: (0..<4).map { .init(label: "Mówca \($0 + 1)", isSelf: false, channel: .mic) },
            assignments: Dictionary(uniqueKeysWithValues: zip(f.segments, mapping)))
        try f.store.applySpeakerPlan(newPlan, meetingID: f.meeting, diarizationModelID: nil)

        #expect(try state(f, segment: 0).label == "Zofia Wysocka")
        #expect(try state(f, segment: 9).label == "Bogdan Lis")
        #expect(try state(f, segment: 15).label == "Celina Nowak")
        let stray = try state(f, segment: 5)
        #expect(stray.source == .default && stray.label == "Mówca 1")
    }

    /// Merging a speaker into the plan's own pick is the user's choice: the pick becomes `confirmed`, keeps its
    /// label and source, and a later plan keeps "To ja" there (independent review, second round, finding 4).
    @Test func aMergeIntoThePlansOwnerMakesItTheUsersChoice() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        // A name the user typed lands on the plan's own pick: `user`/`applied`.
        try f.store.renameSpeaker(try state(f, segment: 2).speakerID, label: "Zofia Wysocka")
        var picked = plan(f)
        picked.assignments[f.segments[0]] = 1
        picked.assignments[f.segments[1]] = 1
        picked.assignments[f.segments[2]] = 0
        picked.assignments[f.segments[3]] = 0
        try f.store.applySpeakerPlan(picked, meetingID: f.meeting, diarizationModelID: nil)
        let owner = try state(f, segment: 2)
        #expect(owner.isSelf && owner.label == "Zofia Wysocka")
        #expect(owner.source == .user && owner.status == .applied)

        // The user names another speaker and merges it into that owner.
        let other = try state(f, segment: 0).speakerID
        try f.store.renameSpeaker(other, label: "Bogdan Lis")
        try f.store.mergeSpeaker(other, into: owner.speakerID, meetingID: f.meeting)

        let merged = try state(f, segment: 0)
        #expect(merged.speakerID == owner.speakerID)
        #expect(merged.isSelf && merged.label == "Zofia Wysocka")
        #expect(merged.source == .user && merged.status == .confirmed)

        // A later plan hears the owner in another speaker: the user's choice is still the owner.
        var again = plan(f)
        again.assignments[f.segments[0]] = 1
        again.assignments[f.segments[1]] = 1
        again.assignments[f.segments[2]] = 0
        again.assignments[f.segments[3]] = 1
        again.assignments[f.segments[4]] = 2
        again.assignments[f.segments[5]] = 2
        try f.store.applySpeakerPlan(again, meetingID: f.meeting, diarizationModelID: nil)

        let chosen = try state(f, segment: 0)
        #expect(chosen.isSelf && chosen.label == "Zofia Wysocka")
        #expect(try owners(f) == [chosen.speakerID])
        #expect(try !state(f, segment: 2).isSelf)
    }

    /// With one new speaker for both, the name stays and "To ja" is dropped: the plan's own pick stands.
    @Test func toJaWithNoSpeakerLeftGivesWayToTheName() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(room(f, [0, 0, 0, 0, 1, 1]), meetingID: f.meeting, diarizationModelID: nil)
        #expect(try f.store.markSelf(speakerID: try state(f, segment: 0).speakerID))
        try f.store.renameSpeaker(try state(f, segment: 4).speakerID, label: "Zofia Wysocka")

        var again = room(f, [0, 0, 0, 0, 0, 0])
        again.speakers.append(.init(label: "Ja", isSelf: true, channel: .mic))
        try f.store.applySpeakerPlan(again, meetingID: f.meeting, diarizationModelID: nil)

        let named = try state(f, segment: 0)
        #expect(named.label == "Zofia Wysocka" && !named.isSelf)
        let pick = try #require(try f.store.speakerNameStates(meetingID: f.meeting).first { $0.isSelf })
        #expect(pick.label == "Ja" && pick.status == .applied)
    }

    /// Two names heard most in the same new speaker both stay when one of them has another speaker to go to.
    @Test func twoNamesBothStayWhenOneCanMove() throws {
        let f = try fixture(count: 7)
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(room(f, [0, 0, 0, 0, 0, 1, 1]), meetingID: f.meeting, diarizationModelID: nil)
        try f.store.renameSpeaker(try state(f, segment: 0).speakerID, label: "Zofia Wysocka")
        try f.store.renameSpeaker(try state(f, segment: 5).speakerID, label: "Bogdan Lis")

        try f.store.applySpeakerPlan(room(f, [0, 0, 0, 1, 1, 0, 0]), meetingID: f.meeting, diarizationModelID: nil)

        #expect(try state(f, segment: 3).label == "Zofia Wysocka")
        #expect(try state(f, segment: 5).label == "Bogdan Lis")
    }

    /// A new plan that hears two people as one keeps the name, even of the one with fewer segments, and what the
    /// user refused for either of them.
    @Test func rejectionsOfSpeakersHeardAsOneAreAllKept() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(room(f, [0, 0, 1, 1, 1, 1]), meetingID: f.meeting, diarizationModelID: nil)
        let first = try state(f, segment: 0).speakerID
        try reject(f, "Bogdan", speaker: first)
        try f.store.renameSpeaker(first, label: "Zofia Wysocka")
        let second = try state(f, segment: 2).speakerID
        try reject(f, "bogdan", speaker: second)
        try reject(f, "Celina", speaker: second)

        try f.store.applySpeakerPlan(room(f, [0, 0, 0, 0, 0, 0]), meetingID: f.meeting, diarizationModelID: nil)

        let one = try state(f, segment: 0)
        #expect(one.label == "Zofia Wysocka")
        #expect(one.rejectedNames == ["Bogdan", "Celina"])
    }

    /// The tracks of a plan without diarization take no "To ja", but the name the user typed for that speaker stays.
    @Test func theNameOfTheChosenSpeakerSurvivesAPlanOfTracks() throws {
        for renamedFirst in [true, false] {
            let f = try fixture()
            defer { withExtendedLifetime(f.directory) {} }
            try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
            let speaker = try state(f, segment: 2).speakerID
            if renamedFirst { try f.store.renameSpeaker(speaker, label: "Zofia Wysocka") }
            #expect(try f.store.markSelf(speakerID: speaker))
            if !renamedFirst { try f.store.renameSpeaker(speaker, label: "Zofia Wysocka") }

            let tracks = SpeakerAssigner.channels(segments: try f.store.segmentRefs(meetingID: f.meeting))
            try f.store.applySpeakerPlan(tracks, meetingID: f.meeting, diarizationModelID: nil)

            let named = try state(f, segment: 2)
            #expect(named.label == "Zofia Wysocka", "renamed first: \(renamedFirst)")
            #expect(named.source == .user && named.status == .confirmed, "renamed first: \(renamedFirst)")
            #expect(!named.isSelf)
            #expect(try state(f, segment: 0).isSelf)
        }
    }

    /// A name carried onto the speaker the plan picked as the owner does not make that pick the user's choice: a
    /// later plan may pick somebody else, and the name stays with its speaker.
    @Test func aNamedSpeakerThePlanPicksAsOwnerIsNotTheUsersChoice() throws {
        for confirmedAutomaticName in [false, true] {
            let f = try fixture()
            defer { withExtendedLifetime(f.directory) {} }
            try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
            let speaker = try state(f, segment: 2).speakerID
            try f.store.renameSpeaker(speaker, label: "Zofia Wysocka")
            if confirmedAutomaticName {
                try f.store.write { db in
                    try db.execute(
                        sql: "UPDATE meeting_speaker SET name_source = 'transcript' WHERE id = ?",
                        arguments: [speaker])
                }
            }

            var picked = plan(f)
            picked.assignments[f.segments[0]] = 1
            picked.assignments[f.segments[1]] = 1
            picked.assignments[f.segments[2]] = 0
            picked.assignments[f.segments[3]] = 0
            try f.store.applySpeakerPlan(picked, meetingID: f.meeting, diarizationModelID: nil)
            let owner = try state(f, segment: 2)
            #expect(owner.isSelf && owner.label == "Zofia Wysocka")
            #expect(owner.source == .user && owner.status == .applied, "\(confirmedAutomaticName)")

            try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)

            #expect(try state(f, segment: 0).isSelf, "\(confirmedAutomaticName)")
            let named = try state(f, segment: 2)
            #expect(!named.isSelf && named.label == "Zofia Wysocka", "\(confirmedAutomaticName)")
            #expect(named.source == .user && named.status == .confirmed, "\(confirmedAutomaticName)")
        }
    }

    /// Tracks are not people: "To ja" is refused in `channels` mode, so a plan of that mode keeps its own "Ja", and
    /// the "Ja" of an earlier one (stored as `confirmed` by a build before this rule) is not a choice.
    @Test func channelsModeNeitherTakesNorGivesTheChoice() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        let tracks = SpeakerAssigner.channels(segments: try f.store.segmentRefs(meetingID: f.meeting))
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        #expect(try f.store.markSelf(speakerID: try state(f, segment: 2).speakerID))

        try f.store.applySpeakerPlan(tracks, meetingID: f.meeting, diarizationModelID: nil)
        #expect(try state(f, segment: 0).isSelf)
        #expect(try !state(f, segment: 2).isSelf)

        try f.store.write { db in
            try db.execute(sql: "UPDATE meeting_speaker SET name_status = 'confirmed' WHERE is_self = 1")
        }
        var again = plan(f)
        again.assignments[f.segments[0]] = 1
        again.assignments[f.segments[1]] = 1
        again.assignments[f.segments[2]] = 0
        again.assignments[f.segments[3]] = 0
        try f.store.applySpeakerPlan(again, meetingID: f.meeting, diarizationModelID: nil)
        #expect(try state(f, segment: 2).isSelf)
        #expect(try !state(f, segment: 0).isSelf)
    }

    @Test func aConfirmedAutomaticNameSurvivesAndAnAppliedOneDoesNot() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        let first = try state(f, segment: 2)
        let second = try state(f, segment: 4)
        try f.store.saveSpeakerNames(
            [
                .init(
                    speakerID: first.speakerID, label: "Zofia", source: .transcript, status: .applied,
                    suggestedName: nil)
            ], evidence: [], meetingID: f.meeting)
        // A confirmed automatic name, as a newer flow could write it.
        try f.store.write { db in
            try db.execute(
                sql: """
                    UPDATE meeting_speaker SET label = 'Bogdan', name_source = 'transcript', name_status = 'confirmed'
                    WHERE id = ?
                    """, arguments: [second.speakerID])
        }

        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)

        let applied = try state(f, segment: 2)
        #expect(applied.label == "Mówca 1")
        #expect(applied.source == .default)
        let confirmed = try state(f, segment: 4)
        #expect(confirmed.label == "Bogdan")
        #expect(confirmed.source == .transcript)
        #expect(confirmed.status == .confirmed)
    }

    @Test func oneUserNameGoesToOneNewSpeakerOnly() throws {
        let f = try fixture()
        defer { withExtendedLifetime(f.directory) {} }
        // First plan: the first caller holds segments 2, 3 and 4, the second only 5.
        var first = plan(f)
        first.assignments[f.segments[4]] = 1
        try f.store.applySpeakerPlan(first, meetingID: f.meeting, diarizationModelID: nil)
        try f.store.renameSpeaker(try state(f, segment: 2).speakerID, label: "Zofia Wysocka")
        // The new plan splits those segments: 3 and 4 go to one speaker, 2 to the other (with 5). The speaker with
        // more of them takes the name, and only that one.
        var split = plan(f)
        split.assignments[f.segments[2]] = 2
        split.assignments[f.segments[3]] = 1
        split.assignments[f.segments[4]] = 1
        split.assignments[f.segments[5]] = 2
        try f.store.applySpeakerPlan(split, meetingID: f.meeting, diarizationModelID: nil)
        #expect(try state(f, segment: 3).label == "Zofia Wysocka")
        #expect(try state(f, segment: 3).source == .user)
        #expect(try state(f, segment: 2).label == "Mówca 2")
        #expect(try state(f, segment: 2).source == .default)
    }

    /// A later pass whose reply the token limit cut can add a name and never takes one back (review m2): a reply
    /// that stopped mid-entry is missing names, not denying them, so the names the conversation gave earlier stay
    /// with their evidence. An answer that ends by itself and names nobody is a denial. Every name is fictional.
    @Test func aCutReplyNeverTakesBackTheNamesFromTheConversation() async throws {
        let f = try fixture(texts: [
            "Zaczynamy spotkanie.", "Dziękuję wszystkim.", "Dzień dobry, nazywam się Marek.",
            "Zaczynamy od budżetu.", "Cześć, jestem Bogdan.", "Omawiamy harmonogram projektu.",
        ])
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        let first = """
            [{"speaker": "Mówca 1", "name": "Marek", "kind": "introduction", \
            "quote": "nazywam się Marek", "confidence": "high"}]
            """
        #expect(try await refresh(f, generator: .answering(first)).written)
        #expect(try state(f, segment: 2).label == "Marek")

        // A looping model answers one complete entry and is cut inside the next one.
        let cut = ScriptedGenerator { _, _ in
            GenerationResult(
                text: """
                    [{"speaker": "Mówca 2", "name": "Bogdan", "kind": "introduction", \
                    "quote": "jestem Bogdan", "confidence": "high"}, {"speaker": "Mówca 1", "name": "Ma
                    """, stoppedByTokenLimit: true)
        }
        let truncated = try await refresh(f, generator: cut)
        #expect(truncated.pass.truncated)
        #expect(truncated.written)
        // The complete entry still lands, and the name the earlier reply gave stays with its evidence.
        #expect(try state(f, segment: 4).label == "Bogdan")
        let kept = try state(f, segment: 2)
        #expect(kept.label == "Marek")
        #expect(kept.source == .transcript && kept.status == .applied)
        #expect(try f.store.nameEvidence(meetingID: f.meeting).count == 2)

        // An answer that ends by itself and names nobody is a denial: both go back to their default labels.
        let complete = try await refresh(f, generator: .answering("[]"))
        #expect(!complete.pass.truncated)
        #expect(try state(f, segment: 2).label == "Mówca 1")
        #expect(try state(f, segment: 4).label == "Mówca 2")
        #expect(try f.store.nameEvidence(meetingID: f.meeting).isEmpty)
    }

    /// A cut reply may add a name, but a name the conversation already gave to one speaker is reserved in that run
    /// too (review m3): the same name never ends up applied at two speakers. The same two entries in a complete
    /// answer are the conflict state instead, a suggestion at each. Every name is fictional.
    @Test func aCutReplyCannotGiveTheNameTheConversationAlreadyGaveToAnotherSpeaker() async throws {
        let f = try fixture(texts: [
            "Zaczynamy spotkanie.", "Dziękuję wszystkim.", "Dzień dobry, nazywam się Marek.",
            "Zaczynamy od budżetu.", "Hej, tu Marek, ruszamy.", "Omawiamy harmonogram projektu.",
        ])
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        let first = """
            [{"speaker": "Mówca 1", "name": "Marek", "kind": "introduction", \
            "quote": "nazywam się Marek", "confidence": "high"}]
            """
        #expect(try await refresh(f, generator: .answering(first)).written)
        #expect(try state(f, segment: 2).label == "Marek")

        // The model loops on the same name and is cut after one complete entry for the other speaker.
        let cut = ScriptedGenerator { _, _ in
            GenerationResult(
                text: """
                    [{"speaker": "Mówca 2", "name": "Marek", "kind": "introduction", \
                    "quote": "tu Marek", "confidence": "high"}]
                    """, stoppedByTokenLimit: true)
        }
        let truncated = try await refresh(f, generator: cut)
        #expect(truncated.pass.truncated)
        #expect(truncated.written)
        // The name the conversation gave stays with its speaker, and only there: the cut reply cannot give it away.
        let kept = try state(f, segment: 2)
        #expect(kept.label == "Marek")
        #expect(kept.source == .transcript && kept.status == .applied)
        let other = try state(f, segment: 4)
        #expect(other.label == "Mówca 2")
        #expect(other.suggestedName == nil)
        #expect(other.source == .default)

        // The same two entries in a complete answer are the conflict state: a suggestion at each, applied at none.
        let both = """
            [{"speaker": "Mówca 1", "name": "Marek", "kind": "introduction", \
            "quote": "nazywam się Marek", "confidence": "high"}, \
            {"speaker": "Mówca 2", "name": "Marek", "kind": "introduction", \
            "quote": "tu Marek", "confidence": "high"}]
            """
        #expect(try await refresh(f, generator: .answering(both)).written)
        let one = try state(f, segment: 2)
        let two = try state(f, segment: 4)
        #expect(one.label == "Mówca 1" && one.suggestedName == "Marek" && one.status == .suggested)
        #expect(two.label == "Mówca 2" && two.suggestedName == "Marek" && two.status == .suggested)
    }

    /// A suggestion a cut reply leaves frozen holds its name like an applied one (review n1 of rv6): while one
    /// speaker still asks "Marek?", a cut reply cannot apply "Marek" at another. Every name is fictional.
    @Test func aCutReplyCannotApplyTheNameAFrozenSuggestionShows() async throws {
        let f = try fixture(texts: [
            "Zaczynamy spotkanie.", "Dziękuję wszystkim.", "Chyba jestem Marek, zobaczymy.",
            "Zaczynamy od budżetu.", "Hej, tu Marek, ruszamy.", "Omawiamy harmonogram projektu.",
        ])
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        let unsure = """
            [{"speaker": "Mówca 1", "name": "Marek", "kind": "introduction", \
            "quote": "jestem Marek", "confidence": "low"}]
            """
        #expect(try await refresh(f, generator: .answering(unsure)).written)
        let suggested = try state(f, segment: 2)
        #expect(suggested.label == "Mówca 1" && suggested.suggestedName == "Marek" && suggested.status == .suggested)

        // A cut reply is sure the other speaker is Marek.
        let cut = ScriptedGenerator { _, _ in
            GenerationResult(
                text: """
                    [{"speaker": "Mówca 2", "name": "Marek", "kind": "introduction", \
                    "quote": "tu Marek", "confidence": "high"}]
                    """, stoppedByTokenLimit: true)
        }
        let truncated = try await refresh(f, generator: cut)
        #expect(truncated.pass.truncated)
        // The frozen suggestion stays as it was, and the other speaker does not get the name it asks about.
        let kept = try state(f, segment: 2)
        #expect(kept.label == "Mówca 1" && kept.suggestedName == "Marek" && kept.status == .suggested)
        #expect(kept.source == .transcript)
        let other = try state(f, segment: 4)
        #expect(other.label == "Mówca 2")
        #expect(other.status != .applied)
        #expect(other.suggestedName == nil)
        #expect(other.source == .default)
    }

    /// The known name list reaches the resolver through `Resolution` (review n1): a sure self introduction is only
    /// a suggestion when its name is not on the list the platform or the calendar gave.
    @Test func theKnownNamesDecideASureIntroduction() async throws {
        let f = try fixture(texts: [
            "Zaczynamy spotkanie.", "Dziękuję bardzo.", "Tak, tu Marek. Budżet jest gotowy.",
            "Zaczynamy od harmonogramu.", "Omawiamy jeszcze szczegóły.", "Do zobaczenia.",
        ])
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        let answer = """
            [{"speaker": "Mówca 1", "name": "Marek", "kind": "introduction", "quote": "tu Marek", \
            "confidence": "high"}]
            """

        // Outside the list the name is only a suggestion.
        #expect(try await refresh(f, generator: .answering(answer), knownNames: ["Anna"]).written)
        let suggested = try state(f, segment: 2)
        #expect(suggested.label == "Mówca 1")
        #expect(suggested.suggestedName == "Marek")
        #expect(suggested.source == .transcript && suggested.status == .suggested)

        // With the name on the list the same answer applies it.
        #expect(try await refresh(f, generator: .answering(answer), knownNames: ["Marek"]).written)
        let applied = try state(f, segment: 2)
        #expect(applied.label == "Marek")
        #expect(applied.suggestedName == nil)
        #expect(applied.source == .transcript && applied.status == .applied)
    }

    /// An announced name is written nowhere, also when the list holds it.
    @Test(arguments: [[], ["Marek"]])
    func anAnnouncementAloneWritesNoName(knownNames: [String]) async throws {
        let f = try fixture(texts: [
            "Zaczynamy spotkanie.", "Dziękuję, głos ma Marek.", "Tak, budżet jest gotowy.",
            "Zaczynamy od harmonogramu.", "Omawiamy jeszcze szczegóły.", "Do zobaczenia.",
        ])
        defer { withExtendedLifetime(f.directory) {} }
        try f.store.applySpeakerPlan(plan(f), meetingID: f.meeting, diarizationModelID: nil)
        let answer = """
            [{"speaker": "Mówca 2", "name": "Marek", "kind": "announced", "quote": "głos ma Marek", \
            "confidence": "high"}]
            """

        #expect(try await refresh(f, generator: .answering(answer), knownNames: knownNames).written)
        let state = try state(f, segment: 2)
        #expect(state.label == "Mówca 1")
        #expect(state.suggestedName == nil)
        #expect(state.source == .default)
    }
}

/// The joint matching of carried speakers to new ones (`matchCarried`) against a brute-force reference.
@Suite struct SpeakerNameMatchingTests {
    /// SplitMix64, so the layouts repeat exactly.
    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct Goals: Equatable {
        var names: Int
        var keepsSelf: Bool
        var shared: Int
    }

    private func carriedName(_ index: Int, keepsName: Bool, keepsSelf: Bool) -> MeetingsStore.CarriedName {
        MeetingsStore.CarriedName(
            speakerID: Int64(index + 1), label: "Osoba \(index + 1)", source: "user", status: "confirmed",
            rejectedNames: [], keepsName: keepsName, keepsSelf: keepsSelf, segments: [])
    }

    /// A speaker the user only refused a name for: not a decision, but it sits in the carried list all the same.
    private func refusedName(_ index: Int) -> MeetingsStore.CarriedName {
        MeetingsStore.CarriedName(
            speakerID: Int64(index + 1), label: "Osoba \(index + 1)", source: "default", status: "confirmed",
            rejectedNames: ["Nie Osoba \(index + 1)"], keepsName: false, keepsSelf: false, segments: [])
    }

    private func goalIsBetter(_ goal: Goals, than other: Goals) -> Bool {
        if goal.names != other.names { return goal.names > other.names }
        if goal.keepsSelf != other.keepsSelf { return goal.keepsSelf && !other.keepsSelf }
        return goal.shared > other.shared
    }

    /// The goals reached by a seating (`newSpeakerCount` is implicit in the candidates).
    private func goals(
        of seats: [Int: Int], carried: [MeetingsStore.CarriedName],
        candidates: [[(new: Int, count: Int)]], flag: Int?
    ) -> Goals {
        var goals = Goals(names: 0, keepsSelf: false, shared: 0)
        for (new, old) in seats {
            goals.shared += candidates[old].first { $0.new == new }?.count ?? 0
            if carried[old].keepsName { goals.names += 1 }
            if old == flag { goals.keepsSelf = true }
        }
        return goals
    }

    /// Every injective partial assignment, by recursion (the reference for at most six decisions).
    private func bruteForceGoals(
        carried: [MeetingsStore.CarriedName], candidates: [[(new: Int, count: Int)]], flag: Int?
    ) -> Goals {
        let decisions = carried.indices.filter { carried[$0].keepsName || $0 == flag }
        var best = Goals(names: 0, keepsSelf: false, shared: 0)
        var used: Set<Int> = []
        func visit(_ position: Int, _ goals: Goals) {
            guard position < decisions.count else {
                if goalIsBetter(goals, than: best) { best = goals }
                return
            }
            let old = decisions[position]
            visit(position + 1, goals)
            for edge in candidates[old] where !used.contains(edge.new) {
                used.insert(edge.new)
                var next = goals
                if carried[old].keepsName { next.names += 1 }
                if old == flag { next.keepsSelf = true }
                next.shared += edge.count
                visit(position + 1, next)
                used.remove(edge.new)
            }
        }
        visit(0, Goals(names: 0, keepsSelf: false, shared: 0))
        return best
    }

    /// The joint matching reaches the brute-force goals at every plan size: 3-6 carried speakers with
    /// refused-only ones mixed in, 1-6 real new speakers, and the same layout padded past any earlier bound with
    /// new speakers that share nothing.
    @Test func theJointMatchingReachesTheBruteForceGoals() {
        var rng = SplitMix64(state: 0x402B_2026)
        for _ in 0..<200 {
            let speakerCount = Int.random(in: 3...6, using: &rng)
            let newSpeakerCount = Int.random(in: 1...speakerCount, using: &rng)
            // A speaker with only refused names is no decision; it may sit before the named ones.
            let refusedOnly = (0..<speakerCount).map { _ in Int.random(in: 0..<4, using: &rng) == 0 }
            let speaking = (0..<speakerCount).filter { !refusedOnly[$0] }
            let flag = Bool.random(using: &rng) ? speaking.randomElement(using: &rng) : nil
            let carried = (0..<speakerCount).map { index in
                refusedOnly[index]
                    ? refusedName(index)
                    : carriedName(index, keepsName: Bool.random(using: &rng), keepsSelf: index == flag)
            }
            // An edge exists only where the two share at least one segment.
            let candidates = carried.indices.map { _ in
                (0..<newSpeakerCount).compactMap { new -> (new: Int, count: Int)? in
                    guard Bool.random(using: &rng) else { return nil }
                    return (new: new, count: Int.random(in: 1...20, using: &rng))
                }.sorted { ($0.count, -$0.new) > ($1.count, -$1.new) }
            }
            let expected = bruteForceGoals(carried: carried, candidates: candidates, flag: flag)
            // Once at the real size, and once padded to 13 or more new speakers that share nothing.
            let padded = 13 + Int.random(in: 0...2, using: &rng)
            for count in [newSpeakerCount, padded] {
                let matched = MeetingsStore.matchCarried(
                    carried, candidates: candidates, newSpeakerCount: count)
                // One carried speaker per new one and a seat only on a shared segment.
                #expect(Set(matched.names.keys).count == matched.names.count)
                #expect(Set(matched.names.values).count == matched.names.count)
                for (new, old) in matched.names {
                    #expect(candidates[old].contains { $0.new == new })
                }
                #expect(
                    goals(of: matched.names, carried: carried, candidates: candidates, flag: flag) == expected,
                    "size: \(count), names: \(carried.map(\.keepsName)), refused: \(refusedOnly), self: \(String(describing: flag)), candidates: \(candidates)"
                )
                if let flag {
                    #expect(matched.owner == matched.names.first { $0.value == flag }?.key)
                } else {
                    #expect(matched.owner == nil)
                }
            }
        }
    }

    /// People keep the voice they shared most, at 12 and at 13 new speakers (independent review, third round,
    /// finding 3): A keeps the 200-segment voice instead of moving to its one stray segment so that B can leave
    /// its own 20-segment voice for the 30-segment one.
    @Test func namesPreferTheMostSharedVoiceAtEveryPlanSize() {
        for pads in [9, 10] {
            let carried = [
                carriedName(0, keepsName: true, keepsSelf: false),
                carriedName(1, keepsName: true, keepsSelf: false),
            ]
            // A: 200 segments with X and one stray with Y. B: 30 with X and 20 with Z.
            let candidates = [
                [(new: 0, count: 200), (new: 1, count: 1)],
                [(new: 0, count: 30), (new: 2, count: 20)],
            ]
            let matched = MeetingsStore.matchCarried(
                carried, candidates: candidates, newSpeakerCount: 3 + pads)
            #expect(matched.names[0] == 0, "\(pads) pads")
            #expect(matched.names[2] == 1, "\(pads) pads")
            #expect(matched.names[1] == nil, "\(pads) pads")
            #expect(matched.owner == nil, "\(pads) pads")
        }
    }

    /// A dense plan of 40 carried speakers, every pair sharing segments, matched exactly: the shared count falls
    /// with the distance, so the unique best seating is the diagonal, at a size the exhaustive search could never
    /// reach. The result is asserted, not the time.
    @Test func aDenseFortySpeakerPlanIsMatchedExactly() {
        let count = 40
        let carried = (0..<count).map { index in
            carriedName(index, keepsName: true, keepsSelf: index == 0)
        }
        let candidates = (0..<count).map { row in
            (0..<count).map { column in (new: column, count: count - abs(row - column)) }
                .sorted { ($0.count, -$0.new) > ($1.count, -$1.new) }
        }
        let matched = MeetingsStore.matchCarried(
            carried, candidates: candidates, newSpeakerCount: count)
        #expect(matched.names == Dictionary(uniqueKeysWithValues: (0..<count).map { ($0, $0) }))
        #expect(matched.owner == 0)
    }
}

/// The glue between the store rows and the resolver (`MeetingSpeakerNames`), pure parts.
@Suite struct MeetingSpeakerNamesTests {
    private func speaker(_ id: Int64, _ label: String, isSelf: Bool = false) -> MeetingDocument.Speaker {
        MeetingDocument.Speaker(id: id, label: label, isSelf: isSelf, channel: isSelf ? .mic : .system)
    }

    private func state(
        _ id: Int64, _ label: String, isSelf: Bool = false, source: NameSource?, status: SpeakerNameStatus?
    ) -> MeetingsStore.SpeakerNameState {
        MeetingsStore.SpeakerNameState(
            speakerID: id, label: label, isSelf: isSelf, source: source, status: status, suggestedName: nil,
            rejectedNames: [])
    }

    @Test func theStoresNoNameStateIsNotAConfirmedName() {
        let cluster = MeetingSpeakerNames.cluster(
            for: speaker(1, "Mówca 1"), state: state(1, "Mówca 1", source: .default, status: .confirmed))
        #expect(cluster.source == .default)
        #expect(cluster.status == .suggested)
    }

    @Test func theOwnerCalledJaIsLeftToTheResolverAndANamedOwnerIsKept() {
        let ja = MeetingSpeakerNames.cluster(
            for: speaker(1, "Ja", isSelf: true), state: state(1, "Ja", isSelf: true, source: .me, status: .confirmed))
        #expect(ja.source == .me && ja.status == .suggested)
        let named = MeetingSpeakerNames.cluster(
            for: speaker(1, "Zofia", isSelf: true),
            state: state(1, "Zofia", isSelf: true, source: .me, status: .confirmed))
        #expect(named.source == .user && named.status == .confirmed)
    }

    @Test func aValueOfANewerBuildIsUntouchable() {
        let newer = MeetingSpeakerNames.cluster(
            for: speaker(1, "Zofia"), state: state(1, "Zofia", source: nil, status: .applied))
        #expect(newer.source == .user && newer.status == .confirmed)
        #expect(!MeetingSpeakerNames.isWritable(state(1, "Zofia", source: nil, status: .applied)))
    }

    @Test func theWritableTestIsTheStoresGuard() {
        let cases: [(NameSource?, SpeakerNameStatus?, Bool, Bool)] = [
            (.default, .confirmed, false, true), (.default, .suggested, false, true),
            (.transcript, .applied, false, true), (.transcript, .suggested, false, true),
            (.platform, .applied, false, true), (.calendar, .suggested, false, true),
            (.transcript, .confirmed, false, false), (.user, .confirmed, false, false),
            (.me, .confirmed, false, false), (.default, .confirmed, true, false), (nil, .confirmed, false, false),
        ]
        for (source, status, isSelf, writable) in cases {
            #expect(
                MeetingSpeakerNames.isWritable(state(1, "x", isSelf: isSelf, source: source, status: status))
                    == writable, "\(String(describing: source)) \(String(describing: status)) self=\(isSelf)")
        }
    }

    private func document(_ speakers: [MeetingDocument.Speaker], firsts: [Int64: Int]) -> MeetingDocument {
        MeetingDocument(
            id: 1, uuid: "u", startedAt: Date(timeIntervalSince1970: 0), durationMs: 0, title: nil, status: .ready,
            speakerMode: .diarized, audioState: .deleted, notesMarkdown: nil, notesStatus: .none,
            notesDroppedCount: 0, speakers: speakers,
            segments: firsts.sorted { $0.value < $1.value }.enumerated().map { index, entry in
                MeetingDocument.Segment(
                    id: Int64(index + 1), channel: .system, startMs: entry.value, endMs: entry.value + 500,
                    speakerID: entry.key, text: "Synthetic")
            })
    }

    @Test func aWithdrawnNameGetsTheNumberOfItsFirstAppearance() {
        let doc = document(
            [speaker(1, "Ja", isSelf: true), speaker(2, "Zofia"), speaker(3, "Mówca 1"), speaker(4, "Bogdan")],
            firsts: [1: 0, 3: 1_000, 2: 2_000, 4: 3_000])
        let labels = MeetingSpeakerNames.defaultLabels(for: doc, reverting: [2, 3, 4])
        #expect(labels[3] == "Mówca 1")
        #expect(labels[2] == "Mówca 2")
        #expect(labels[4] == "Mówca 3")
    }

    @Test func aTakenNumberGivesTheLowestFreeOne() {
        // Speaker 3 shows "Mówca 1" (after "To ja" moved the owner), so Zofia's first-appearance number is taken.
        let doc = document(
            [speaker(1, "Ja", isSelf: true), speaker(2, "Zofia"), speaker(3, "Mówca 1")],
            firsts: [1: 0, 2: 1_000, 3: 2_000])
        let labels = MeetingSpeakerNames.defaultLabels(for: doc, reverting: [2])
        #expect(labels[2] == "Mówca 2")
    }

    @Test func thePassReadsTheOwnersLabelNeverAName() {
        // The owner renamed their own speaker ("To ja", then a name): the pass must still read "Ja", the prompt
        // says a label is never a name.
        let doc = document(
            [speaker(1, "Zofia Wysocka", isSelf: true), speaker(2, "Mówca 1")], firsts: [1: 0, 2: 1_000])
        #expect(MeetingSpeakerNames.passLabels(for: doc)[1] == SpeakerLabels.me)
        #expect(MeetingSpeakerNames.Snapshot(document: doc).passSegments.first?.speaker == SpeakerLabels.me)
    }

    @Test func evidenceWhoseSpeakerIsGoneIsDropped() {
        let before = document(
            [speaker(1, "Ja", isSelf: true), speaker(2, "Mówca 1"), speaker(3, "Mówca 2")],
            firsts: [1: 0, 2: 1_000, 3: 2_000])
        // The meeting after the pass: "Mówca 2" is gone (a new speaker plan, or a merge into another speaker).
        let after = document([speaker(1, "Ja", isSelf: true), speaker(2, "Mówca 1")], firsts: [1: 0, 2: 1_000])
        let evidence = NameEvidence(
            source: .calendar, name: "Marek", speaker: "Mówca 2", kind: nil, segment: nil, startMs: nil, endMs: nil,
            strength: 1, confidence: nil)
        let from = MeetingSpeakerNames.Snapshot(document: before)
        let to = MeetingSpeakerNames.Snapshot(document: after)

        // A label without its speaker would name nobody: the evidence is dropped, never kept with the pass's label.
        #expect(to.remapping([evidence], from: from).isEmpty)

        // A speaker that is still there keeps its evidence, under the label it has now.
        var kept = evidence
        kept.speaker = "Mówca 1"
        #expect(to.remapping([kept], from: from).map(\.speaker) == ["Mówca 1"])
    }
}

/// How the pass reports its end, and the time limit around the open of the writer.
@Suite struct SpeakerNamePassStatusTests {
    private static let lines = [
        NameSegment(speaker: "Mówca 1", startMs: 0, endMs: 900, text: "Dzień dobry, nazywam się Zofia."),
        NameSegment(speaker: "Mówca 2", startMs: 1000, endMs: 1900, text: "Witam wszystkich."),
    ]

    @Test func theStatusSaysWhatHappened() async {
        let answered = await SpeakerNamePass(generator: ScriptedGenerator.answering("[]"))
            .run(segments: Self.lines, conditions: .init())
        #expect(answered.status == .answered)

        let failing = ScriptedGenerator { _, _ in throw NotesFake.Failure() }
        #expect(
            await SpeakerNamePass(generator: failing).run(segments: Self.lines, conditions: .init()).status == .failed)

        // A cut answer is an answer (its complete entries count; here there are none).
        let cut = ScriptedGenerator { _, _ in GenerationResult(text: "[", stoppedByTokenLimit: true) }
        #expect(
            await SpeakerNamePass(generator: cut).run(segments: Self.lines, conditions: .init()).status == .answered)

        let off = await SpeakerNamePass(generator: ScriptedGenerator.answering("[]"))
            .run(segments: Self.lines, conditions: .init(namesFromConversation: false))
        #expect(off.status == .notAsked)

        let plain = [NameSegment(speaker: "Mówca 1", startMs: 0, endMs: 900, text: "witam wszystkich")]
        let nothing = await SpeakerNamePass(generator: ScriptedGenerator.answering("[]"))
            .run(segments: plain, conditions: .init())
        #expect(nothing.status == .noExcerpts)
    }

    @Test func theRequestTimeIsMeasuredOnTheInjectedClock() async {
        let base = ContinuousClock.now
        let ticks = Mutex(0)
        let now: @Sendable () -> ContinuousClock.Instant = {
            base
                + .milliseconds(
                    1500
                        * ticks.withLock { tick in
                            defer { tick += 1 }
                            return tick
                        })
        }
        let outcome = await SpeakerNamePass(generator: ScriptedGenerator.answering("[]"), now: now)
            .run(segments: Self.lines, conditions: .init())
        #expect(outcome.elapsedMs == 1500)
    }

    @Test func aStuckOpenIsBoundedByTheLimit() async {
        let clock = LintelTestSupport.TestClock()
        let generator = StuckOpenGenerator()
        let pass = SpeakerNamePass(generator: generator, sleep: clock.sleeper)
        let task = Task { await pass.run(segments: Self.lines, conditions: .init()) }
        await clock.waitForSleepers(1, dueWithin: .seconds(60))
        clock.advance(by: .seconds(60))
        let outcome = await task.value
        #expect(outcome.status == .failed)
        #expect(outcome.accepted.isEmpty)
        #expect(generator.requests == 0)
        // The open comes back later (a load that ignores cancellation) and is released, never kept.
        generator.letGo()
        #expect(await pollUntil("the stuck writer to be released") { generator.released == 1 })
        clock.finish()
    }
}

/// A writer whose open waits until the test lets it go, ignoring cancellation like a model load.
final class StuckOpenGenerator: NotesGenerating, @unchecked Sendable {
    let profile = NotesGeneratorProfile(strategy: .quotedChunks, inputBudgetTokens: 8192, promptFormat: "test")
    private let state = Mutex(
        (opened: false, released: 0, requests: 0, opener: CheckedContinuation<Void, Never>?.none))

    var released: Int { state.withLock { $0.released } }
    var requests: Int { state.withLock { $0.requests } }

    /// Ends the open, which ignores cancellation: it suspends until here, never spins.
    func letGo() {
        let opener = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.opened = true
            defer { state.opener = nil }
            return state.opener
        }
        opener?.resume()
    }

    func open() async throws {
        await withCheckedContinuation { continuation in
            let alreadyOpen = state.withLock { state -> Bool in
                guard !state.opened else { return true }
                state.opener = continuation
                return false
            }
            if alreadyOpen { continuation.resume() }
        }
    }

    func release() async { state.withLock { $0.released += 1 } }

    func generateResult(
        messages: [ChatMessage], maxTokens: Int, onPhase: (@Sendable (GenerationPhase) -> Void)?
    ) async throws -> GenerationResult {
        state.withLock { $0.requests += 1 }
        return GenerationResult(text: "[]", stoppedByTokenLimit: false)
    }
}
