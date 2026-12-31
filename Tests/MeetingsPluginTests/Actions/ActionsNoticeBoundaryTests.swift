import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// A choice of Claude made without words that name the actions: only a meeting that ended after the information was
/// on screen goes by itself (2026-12-28). Every case counts what the sender was given, before and after a restart.
@MainActor
@Suite struct ActionsNoticeBoundaryTests {
    /// When the information is shown: a whole second, which the settings keep exactly.
    private static let shown = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))

    private static func at(_ seconds: TimeInterval) -> Date { shown.addingTimeInterval(seconds) }

    /// The app was started with the actions two days before the information is shown.
    private static func rig() async throws -> FollowRig { try await FollowRig(at: at(-48 * 3600)) }

    private static func show(_ rig: FollowRig) async {
        rig.move(to: shown)
        await rig.showNotice()
    }

    /// The notes of a meeting are written now and whatever follows them runs.
    private static func writeNotes(_ rig: FollowRig, _ id: Int64) async {
        rig.plugin.library.meetingReady(id)
        await rig.settle()
    }

    @Test(arguments: [false, true])
    func aMeetingThatEndedBeforeTheInformationWaitsForItsClick(restarts: Bool) async throws {
        let rig = try await Self.rig()
        var waiting: [Int64] = []
        for seconds in [-23 * 3600, -3600, -1, 0] as [TimeInterval] {
            waiting.append(try await rig.meeting(endedAt: Self.at(seconds)))
        }
        await Self.show(rig)
        if restarts { try await rig.restart() }
        await rig.plugin.actions.writerChanged()
        await rig.settle()
        rig.provider.chooseModel("opus")
        await rig.settle()
        rig.plugin.notes.regenerate(waiting[2])
        await rig.settle()

        #expect(rig.actionRuns == 0)
        for id in waiting {
            let key = try rig.key(id)
            #expect(try rig.store.actionsStatus(of: id) == .needsWriter, "\(id)")
            #expect(await rig.source.searchWait(for: key) == .olderThanAutomaticSearch, "\(id)")
            #expect(await rig.source.searchOffer(for: key) == .anthropic, "\(id)")
        }

        let key = try rig.key(waiting[1])
        try await rig.source.findActions(for: key, with: .anthropic)
        await rig.settle()
        #expect(rig.actionRuns == 1)
        await #expect(throws: (any Error).self) { try await rig.source.findActions(for: key, with: .anthropic) }
        try await rig.restart()
        await rig.plugin.actions.writerChanged()
        await rig.settle()
        #expect(rig.actionRuns == 1, "once")
        await rig.stop()
    }

    /// The moment is kept in whole milliseconds, rounded up: a meeting that ended a fraction of one before the
    /// information is not after it.
    @Test func aMeetingThatEndedWithinTheMillisecondBeforeTheInformationWaits() async throws {
        let rig = try await Self.rig()
        let before = try await rig.meeting(endedAt: Self.at(0.0002))
        rig.move(to: Self.at(0.0004))
        await rig.showNotice()
        #expect(rig.actionRuns == 0)
        #expect(try rig.store.actionsStatus(of: before) == .needsWriter)
        #expect(await rig.source.searchWait(for: try rig.key(before)) == .olderThanAutomaticSearch)

        try await rig.meeting(endedAt: Self.at(0.002))
        #expect(rig.actionRuns == 1, "the later one only")
        await rig.stop()
    }

    /// The notes of a meeting that ended before are ready only afterwards, with a start of Lintel between or not.
    @Test(arguments: [false, true])
    func notesReadyAfterTheInformationDoNotMakeAnEarlierMeetingNew(restarts: Bool) async throws {
        let rig = try await Self.rig()
        let earlier = try rig.insert(endedAt: Self.at(-3600))
        let atOnce = try rig.insert(endedAt: Self.at(0))
        await Self.show(rig)
        if restarts { try await rig.restart() }
        await Self.writeNotes(rig, earlier)
        await Self.writeNotes(rig, atOnce)

        #expect(rig.process.contentRuns == 2, "the notes only")
        #expect(rig.actionRuns == 0)
        #expect(try rig.store.actionsStatus(of: earlier) == .needsWriter)
        #expect(try rig.store.actionsStatus(of: atOnce) == .needsWriter)
        await rig.stop()
    }

    @Test(arguments: [false, true])
    func aMeetingRecordedWhileTheInformationWasShownGoesOnce(restarts: Bool) async throws {
        let rig = try await Self.rig()
        let id = try rig.insert(endedAt: Self.at(-600), status: .recording)
        await Self.show(rig)
        try rig.store.setStatus(id, status: .ready, endedAt: Self.at(60), durationMs: 660_000)
        if restarts { try await rig.restart() }
        await Self.writeNotes(rig, id)
        #expect(rig.actionRuns == 1)

        try await rig.restart()
        await rig.plugin.actions.writerChanged()
        await rig.settle()
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    @Test(arguments: [false, true])
    func aMeetingThatEndedAfterTheInformationGoesOnce(restarts: Bool) async throws {
        let rig = try await Self.rig()
        await Self.show(rig)
        let id = try rig.insert(endedAt: Self.at(1))
        if restarts { try await rig.restart() }
        await Self.writeNotes(rig, id)
        #expect(rig.actionRuns == 1)

        try await rig.restart()
        await rig.plugin.actions.writerChanged()
        await rig.settle()
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    @Test(arguments: [false, true])
    func afterTheSwitchIsOffNothingGoesNotEvenByAClick(restarts: Bool) async throws {
        let rig = try await Self.rig()
        let before = try await rig.meeting(endedAt: Self.at(-3600))
        await Self.show(rig)
        await (await rig.card()).perform(.setFindsActions(false))?.value
        let after = try await rig.meeting(endedAt: Self.at(1))
        if restarts { try await rig.restart() }

        for id in [before, after] {
            let key = try rig.key(id)
            #expect(await rig.source.searchOffer(for: key) == nil, "\(id)")
            #expect(await rig.source.firstSearch(for: key) == nil, "\(id)")
            await #expect(throws: (any Error).self) { try await rig.source.findActions(for: key, with: .anthropic) }
            await #expect(throws: (any Error).self) {
                try await rig.source.findFirstActions(for: key, with: .anthropic)
            }
        }
        await rig.settle()
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }
}
