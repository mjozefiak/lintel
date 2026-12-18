import Foundation
import LintelKit
import LintelSpeech
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// What the privacy page says in its row "what can leave" for the notes provider (claim `privacy-meeting-provider`,
/// LIN-117), for the ways other than the retry that the service sends a transcript again while the notes are being
/// written: the user changes who a speaker is, the notes are stored `stale` and the meeting is queued once more. There
/// are four such changes ("To ja", "Tak" on a suggested name, "Połącz" and "Your name" in Settings). In each of them
/// the second request carries the transcript with the new label, goes to the same provider and the same model, and
/// goes out only while that provider is still chosen. The rename of a speaker is in
/// `ProviderRetryPrivacyTests.aRewriteQueuedByTheServiceFollowsTheChoiceAsItIsThen`. Fake process, fictional
/// sentences, no network.
@MainActor
@Suite struct ProviderRewritePrivacyTests {
    /// One change that marks the notes of a running job `stale`, as the UI makes it (the store call it ends in).
    enum Change: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case markSelf
        case acceptSuggestedName
        case mergeSpeakers
        case selfNameInSettings

        var testDescription: String { rawValue }

        /// The line the second request has for the first, the second and the third sentence, and whether it differs.
        var lines: (first: String, second: String, third: String) {
            switch self {
            case .markSelf:
                ("[00:05] Mówca 1: \(Self.one)", "[00:21] Ja: \(Self.two)", "[00:34] Mówca 3: \(Self.three)")
            case .acceptSuggestedName:
                ("[00:05] Ja: \(Self.one)", "[00:21] Mówca 2: \(Self.two)", "[00:34] Ewa: \(Self.three)")
            case .mergeSpeakers:
                ("[00:05] Ja: \(Self.one)", "[00:21] Mówca 2: \(Self.two)", "[00:34] Mówca 2: \(Self.three)")
            case .selfNameInSettings:
                ("[00:05] Tomasz: \(Self.one)", "[00:21] Mówca 2: \(Self.two)", "[00:34] Mówca 3: \(Self.three)")
            }
        }

        static let one = "zatwierdzamy ten budżet bez zmian."
        static let two = "wyślemy ofertę do klienta do piątku."
        static let three = "kto zajmie się umową z dostawcą?"
    }

    /// A diarized meeting: the user's own speaker "Ja" on the microphone and two numbered speakers, the third with
    /// a name waiting as a suggestion. No capitalised word that the speaker names pass would pick up.
    private nonisolated static func seed(_ store: MeetingsStore) throws -> (
        id: Int64, ja: Int64, second: Int64, third: Int64
    ) {
        let id = try store.insertMeeting(
            uuid: UUID().uuidString, startedAt: Date(timeIntervalSince1970: 1_700_000_000), speechModelID: "m",
            status: .ready)
        let ja = try store.insertSpeaker(meetingID: id, label: SpeakerLabels.me, isSelf: true, channel: .mic)
        let second = try store.insertSpeaker(meetingID: id, label: "Mówca 2", isSelf: false, channel: .system)
        let third = try store.insertSpeaker(meetingID: id, label: "Mówca 3", isSelf: false, channel: .system)
        try store.insertSegment(
            meetingID: id, channel: .mic, startMs: 5_000, endMs: 7_000, text: Change.one, speakerID: ja)
        try store.insertSegment(
            meetingID: id, channel: .system, startMs: 21_000, endMs: 23_000, text: Change.two, speakerID: second)
        try store.insertSegment(
            meetingID: id, channel: .system, startMs: 34_000, endMs: 36_000, text: Change.three, speakerID: third)
        try store.write { db in
            try db.execute(
                sql: "UPDATE meeting SET speaker_mode = ?, duration_ms = 40000 WHERE id = ?",
                arguments: [SpeakerMode.diarized.rawValue, id])
            try db.execute(
                sql: """
                    UPDATE meeting_speaker SET name_status = 'suggested', suggested_name = 'Ewa', name_source = 'transcript'
                    WHERE id = ?
                    """,
                arguments: [third])
        }
        return (id, ja, second, third)
    }

    private static func stdin(_ spec: ProviderProcessSpec) -> String { String(decoding: spec.stdin, as: UTF8.self) }

    @Test(arguments: Change.allCases, [false, true])
    private func aRewriteAfterAChangeOfSpeakersFollowsTheChoiceAsItIsThen(
        _ change: Change, choiceRemovedMeanwhile: Bool
    ) async throws {
        let hold = Flag()
        let reached = Flag()
        let holder = Mutex<MeetingsSettings?>(nil)
        hold.set()
        let process = CountingProviderProcess { call, _ in
            if call == 1 {
                reached.set()
                while hold.isSet { try await Task.sleep(for: .milliseconds(2)) }
                if choiceRemovedMeanwhile { holder.withLock { $0 }?.clearNotesProvider() }
            }
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
        let rig = try NotesServiceRig(
            settings: ProviderFixtures.chosen, providerRunner: ProviderFixtures.runner(process))
        holder.withLock { $0 = rig.settings }
        await rig.start()
        let meeting = try await rig.perform { try Self.seed($0) }
        rig.library.meetingReady(meeting.id)
        #expect(await reached.wait("the first provider process"))

        // The change of the user, while the first request is out.
        switch change {
        case .markSelf:
            #expect(try await rig.perform { try $0.markSelf(speakerID: meeting.second) })
        case .acceptSuggestedName:
            #expect(try await rig.perform { try $0.confirmSuggestedName(speakerID: meeting.third, name: "Ewa") })
        case .mergeSpeakers:
            try await rig.perform { try $0.mergeSpeaker(meeting.third, into: meeting.second, meetingID: meeting.id) }
        case .selfNameInSettings:
            // What `MeetingsSettingsModel.saveSelfName` does: store the name, then mark the notes stale.
            #expect((try? rig.settings.setSelfName("Tomasz").get()) == "Tomasz")
            try await rig.perform { try $0.markNotesStaleForSelfName() }
        }
        hold.clear()
        #expect(await rig.settle())

        if choiceRemovedMeanwhile {
            #expect(process.contentRuns == 1, "no second request once the provider is no longer chosen")
            #expect(try rig.record(meeting.id).provider == nil)
            #expect(!rig.llm.calls.isEmpty, "the rewrite is written on this Mac, by the built-in model")
        } else {
            #expect(process.contentRuns == 2, "the notes were stale, so the meeting is written once more")
            let (one, two) = try (#require(process.specs.first), #require(process.specs.last))
            // The same provider, model and flags; the transcript is the one with the new label.
            #expect(one.executable == two.executable)
            #expect(one.arguments == two.arguments)
            #expect(two.arguments.contains("sonnet"))
            let lines = change.lines
            let (before, after) = (Self.stdin(one), Self.stdin(two))
            #expect(before.contains("[00:05] Ja: \(Change.one)"))
            #expect(before.contains("[00:21] Mówca 2: \(Change.two)"))
            #expect(before.contains("[00:34] Mówca 3: \(Change.three)"))
            #expect(after.contains(lines.first))
            #expect(after.contains(lines.second))
            #expect(after.contains(lines.third))
            #expect(before != after)
            #expect(try rig.record(meeting.id).provider == "claude-code")
            #expect(rig.llm.calls.isEmpty, "the built-in model was not used")
        }
    }
}
