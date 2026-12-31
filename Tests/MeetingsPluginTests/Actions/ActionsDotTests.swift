import Foundation
import LintelKit
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// The menu bar dot of the actions (spec `2026-12-09-post-meeting-actions`, step 2.8): on while a card of any live
/// meeting waits that was never on screen, after the "Ready" pill had its turn.
@MainActor
@Suite("Meetings: the menu bar dot of the actions", .timeLimit(.minutes(3)))
struct ActionsDotTests {
    enum PillEnd: CaseIterable {
        case time, close, open
    }

    @Test(arguments: PillEnd.allCases)
    func theDotComesAfterThePill(_ end: PillEnd) async throws {
        let rig = try await PillRig()
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        await rig.settleDot()
        // The pill says it.
        #expect(rig.dot == .none)

        switch end {
        case .time:
            await rig.waitForPillTimer()
            rig.clock.advance(by: .seconds(8))
        case .close: rig.plugin.controller?.perform(.close)
        case .open: rig.plugin.controller?.perform(.openMeeting)
        }

        await rig.waitForDot(.actionsWaiting)
    }

    @Test(arguments: [RecordingClaim.Holder.meeting, .voiceNote, .dictation])
    func whileSomethingRecordsOnlyTheDotIsThere(_ holder: RecordingClaim.Holder) async throws {
        let rig = try await PillRig()
        let token = try rig.claim.take(holder)
        let id = try await rig.meeting()

        await rig.finishNotes(id)

        await rig.waitForDot(.actionsWaiting)
        #expect(rig.hud.states.isEmpty)
        withExtendedLifetime(token) {}
    }

    @Test func seeingTheActionsPutsItOutForEveryMeetingInTurn() async throws {
        let rig = try await PillRig()
        let token = try rig.claim.take(.dictation)
        let first = try await rig.meeting()
        let second = try await rig.meeting()
        await rig.finishNotes(first)
        await rig.finishNotes(second)
        await rig.waitForDot(.actionsWaiting)

        await rig.plugin.actionSource.markSeen(try rig.note(first))
        await rig.settleDot()
        // The other meeting's cards were not on screen.
        #expect(rig.dot == .actionsWaiting)

        await rig.plugin.actionSource.markSeen(try rig.note(second))
        await rig.waitForDot(.none)
        withExtendedLifetime(token) {}
    }

    @Test func cardsNewerThanTheLastLookLightItAgain() async throws {
        let rig = try await PillRig()
        let token = try rig.claim.take(.dictation)
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        await rig.plugin.actionSource.markSeen(try rig.note(id))
        await rig.waitForDot(.none)

        try #require(rig.plugin.library.store).write {
            try $0.execute(
                sql: """
                    UPDATE meeting_action
                    SET created_at = (SELECT actions_seen_at FROM meeting WHERE id = ?) + 1 WHERE meeting_id = ?
                    """, arguments: [id, id])
        }
        rig.plugin.changed()

        await rig.waitForDot(.actionsWaiting)
        withExtendedLifetime(token) {}
    }

    @Test func aCardThatNoLongerWaitsPutsItOut() async throws {
        let rig = try await PillRig()
        let token = try rig.claim.take(.dictation)
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        await rig.waitForDot(.actionsWaiting)

        for card in try await rig.cards(id) { _ = try await rig.plugin.actionSource.dismiss(card.key) }

        await rig.waitForDot(.none)
        withExtendedLifetime(token) {}
    }

    @Test func aMeetingThatIsDeletedHasNoDot() async throws {
        let rig = try await PillRig()
        let token = try rig.claim.take(.dictation)
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        await rig.waitForDot(.actionsWaiting)
        let note = try rig.note(id)

        _ = try await rig.plugin.noteSource.trash(note)
        await rig.waitForDot(.none)

        _ = try await rig.plugin.noteSource.restore([note])
        await rig.waitForDot(.actionsWaiting)

        try await rig.plugin.noteSource.delete(note)
        await rig.waitForDot(.none)
        withExtendedLifetime(token) {}
    }

    /// Switched off there is no dot; the next start reads it from the database again, with no pill.
    @Test func afterAStartTheDotComesFromTheDatabase() async throws {
        // The seeded meeting is old: without this the library's retention deletes it at the second open.
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.retentionDays"] = .integer(0)
        let rig = try await PillRig(settings: settings)
        let id = try await rig.meeting()
        await rig.finishNotes(id)
        rig.plugin.controller?.perform(.close)
        await rig.waitForDot(.actionsWaiting)
        let states = rig.hud.states

        await rig.plugin.deactivate()
        #expect(rig.dot == .none)

        try await rig.plugin.activate()
        await rig.waitForDot(.actionsWaiting)
        #expect(rig.hud.states == states)
    }

    @Test func withTheGateOffTheMenuBarIsNeverAskedForAnything() async throws {
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.retentionDays"] = .integer(0)
        let rig = try await PillRig(released: false, settings: settings)
        let store = try #require(rig.plugin.library.store)
        let id = try await rig.meeting()
        // A card that waits and was never seen, as a try-out of an earlier start may have left.
        _ = try store.beginDetection(id)
        let content = NewActionContent(
            kind: .mail, connector: ConnectorID(rawValue: "google"), title: "Send the offer", fields: [])
        let evidence = ActionEvidence(quote: "I will send it", speakerName: "Speaker 1", speakerRole: .unsure)
        _ = try store.finishDetection(
            id, actions: [DetectedAction(content: content, evidence: evidence)], writer: "cli:x",
            promptVersion: "actions1", at: Date())
        #expect(try store.waitingActionCount() == 1)

        // Neither a change of the library nor the next start reads them for the menu bar.
        rig.plugin.changed()
        await rig.settleDot()
        await rig.plugin.deactivate()
        try await rig.plugin.activate()
        await rig.settleDot()
        await rig.plugin.deactivate()

        #expect(rig.attention.get().isEmpty)
    }
}
