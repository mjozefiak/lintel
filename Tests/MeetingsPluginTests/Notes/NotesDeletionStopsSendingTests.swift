import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// Deleting a meeting, for good or to Recently deleted, ends what is sent to the provider about it. Two locks: the
/// authorization asks for the meeting before every process (tested on the service alone, which is told nothing), and
/// the plugin's own change signal stops the running job (tested on the plugin, one case per way of deleting).
@MainActor
@Suite struct NotesDeletionStopsSendingTests {
    private typealias W = NamesWiring

    /// A transcript above the input budget of the chosen model: it is sent in several parts.
    static let longMeeting: [NotesUtterance] = (0..<40).map {
        NotesUtterance(
            startMs: $0 * 60_000, speaker: "Anna",
            text: String(repeating: "Już to na ten rok mam. ", count: 230))
    }

    private struct Gate: Sendable {
        let reached = Flag()
        let opened = Flag()
        /// The held call ended because it was cancelled.
        let cancelled = Flag()

        func hold() async throws {
            reached.set()
            do {
                while !opened.isSet { try await Task.sleep(for: .milliseconds(2)) }
            } catch {
                cancelled.set()
                throw error
            }
        }
    }

    private func provider(_ gate: Gate) -> CountingProviderProcess {
        CountingProviderProcess { call, _ in
            if call == 1 { try await gate.hold() }
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
    }

    // MARK: The authorization

    @Test func aLongMeetingIsSentInSeveralParts() async throws {
        let process = CountingProviderProcess()
        let rig = try NotesServiceRig(
            settings: ProviderFixtures.chosen, providerRunner: ProviderFixtures.runner(process))
        await rig.start()
        let id = try await rig.addMeeting(Self.longMeeting)
        rig.service.regenerate(id)
        #expect(await rig.settle())
        #expect(process.contentRuns >= 3)
    }

    enum Removal: CaseIterable, Sendable { case recentlyDeleted, forGood }

    private typealias Target = (store: MeetingsStore, spool: any SpoolMaintenance, id: Int64)

    nonisolated private static func remove(_ how: Removal, _ target: Target?) {
        guard let (store, spool, id) = target else { return }
        switch how {
        case .recentlyDeleted:
            guard let uuid = try? store.meetingUUID(id: id) else { return }
            _ = try? store.trash(uuid: uuid, at: Date(timeIntervalSince1970: 1_800_000_000))
        case .forGood:
            _ = try? store.deleteMeeting(id, spool: spool)
        }
    }

    /// The meeting goes while the first process runs; `failing` makes that attempt one the pipeline would retry.
    private func runRemovingDuringTheFirstProcess(
        _ utterances: [NotesUtterance], how: Removal, failing: Bool
    ) async throws -> (runs: Int, rig: NotesServiceRig, id: Int64) {
        let target = Shared<Target?>(nil)
        let process = CountingProviderProcess { call, _ in
            if call == 1 { Self.remove(how, target.get()) }
            return ProviderFixtures.output(answer: failing ? "" : ProviderFixtures.draft, isError: failing)
        }
        let rig = try NotesServiceRig(
            settings: ProviderFixtures.chosen, providerRunner: ProviderFixtures.runner(process))
        await rig.start()
        let id = try await rig.addMeeting(utterances)
        let (store, spool) = (rig.store, rig.library.spoolStorage)
        target.update { $0 = (store, spool, id) }
        rig.service.regenerate(id)
        #expect(await rig.settle())
        return (process.contentRuns, rig, id)
    }

    @Test(arguments: Removal.allCases) func noFurtherPartIsSentForAMeetingThatIsGone(_ how: Removal) async throws {
        let run = try await runRemovingDuringTheFirstProcess(Self.longMeeting, how: how, failing: false)
        #expect(run.runs == 1)
    }

    @Test(arguments: Removal.allCases) func noSecondAttemptIsMadeForAMeetingThatIsGone(_ how: Removal) async throws {
        let run = try await runRemovingDuringTheFirstProcess(NotesFixtures.meeting(), how: how, failing: true)
        #expect(run.runs == 1)
    }

    @Test func theEarlierStatusIsBackAfterARefusal() async throws {
        let run = try await runRemovingDuringTheFirstProcess(Self.longMeeting, how: .recentlyDeleted, failing: false)
        #expect(try run.rig.record(run.id).status == .none, "not left running")
        #expect(run.rig.service.board.snapshot.providerFailure == nil)
    }

    @Test func noExcerptIsSentForAMeetingThatWentBeforeTheNamesPass() async throws {
        let target = Shared<Target?>(nil)
        let process = CountingProviderProcess()
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.selfName"] = .string(W.owner)
        let rig = try NotesServiceRig(
            settings: settings, handler: W.answering(), providerRunner: ProviderFixtures.runner(process),
            configureNames: { _ in Self.remove(.recentlyDeleted, target.get()) })
        await rig.start()
        let id = try await W.addMeeting(rig)
        let (store, spool) = (rig.store, rig.library.spoolStorage)
        target.update { $0 = (store, spool, id) }
        rig.service.regenerate(id)
        #expect(await rig.settle())
        #expect(process.contentRuns == 0)
    }

    // MARK: The running job, in the plugin

    enum Route: CaseIterable, Sendable { case trash, trashAll, delete, libraryDelete, clearLibrary }

    private struct Plugin {
        let plugin: MeetingsPlugin
        let harness: MeetingsHarness
        let store: MeetingsStore
    }

    private func plugin(_ process: CountingProviderProcess) async throws -> Plugin {
        let harness = try MeetingsHarness(settings: ProviderFixtures.chosen)
        var system = MeetingsSystem.quiet
        system.makeProviderRunner = { _, _ in ProviderFixtures.runner(process, gate: ProviderGate()) }
        let plugin = MeetingsPlugin(context: harness.context, authorizer: nil, system: system)
        try await plugin.activate()
        return Plugin(plugin: plugin, harness: harness, store: try #require(plugin.library.store))
    }

    private func addMeeting(
        _ store: MeetingsStore, _ uuid: String, _ utterances: [NotesUtterance]
    ) throws -> Int64 {
        let id = try store.insertMeeting(uuid: uuid, startedAt: .now, speechModelID: "m", status: .ready)
        for utterance in utterances {
            try store.insertSegment(
                meetingID: id, channel: .system, startMs: utterance.startMs, endMs: utterance.startMs + 2_000,
                text: utterance.text)
        }
        return id
    }

    private func key(_ uuid: String) -> NoteKey { NoteKey(pluginID: "meetings", id: uuid) }

    private func remove(_ route: Route, _ rig: Plugin, uuid: String, id: Int64) async throws {
        switch route {
        case .trash: try await rig.plugin.noteSource.trash(key(uuid))
        case .trashAll: _ = try await rig.plugin.noteSource.trashAll(at: .now)
        case .delete: try await rig.plugin.noteSource.delete(key(uuid))
        case .libraryDelete: try await rig.plugin.libraryActions.delete(id)
        case .clearLibrary: _ = rig.plugin.ui.model.clearLibrary(alsoDeleteKeptCopies: false)
        }
    }

    @Test(arguments: Route.allCases) func everyWayOfDeletingStopsTheRunningJob(_ route: Route) async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await plugin(process)
        // Several parts, so a job that goes on after its process was stopped shows as a second run.
        let id = try addMeeting(rig.store, "gone", Self.longMeeting)
        rig.plugin.notes.regenerate(id)
        #expect(await gate.reached.wait())
        try await remove(route, rig, uuid: "gone", id: id)
        #expect(await gate.cancelled.wait("the running process to be stopped"))
        #expect(await waitFor("the job to end") { !rig.plugin.notes.isBusy })
        #expect(process.contentRuns == 1)
        await rig.plugin.deactivate()
    }

    /// The test above can also pass on a signal that something else in the plugin sent. Here each way of deleting has a
    /// signal of its own, so nothing else can count.
    @Test(arguments: Route.allCases) func everyWayOfDeletingAnnouncesIt(_ route: Route) async throws {
        let rig = try NotesServiceRig()
        let id = try await rig.addMeeting(NotesFixtures.meeting())
        let uuid = try #require(try rig.store.meetingUUID(id: id))
        let signals = Shared(0)
        let changed: @Sendable () -> Void = { signals.update { $0 += 1 } }
        let source = MeetingNoteSource(
            library: rig.library, board: nil, hub: NoteChangeHub(), regenerate: nil, openNotesModel: {},
            changed: changed)
        switch route {
        case .trash: try await source.trash(key(uuid))
        case .trashAll: _ = try await source.trashAll(at: .now)
        case .delete: try await source.delete(key(uuid))
        case .libraryDelete:
            try await MeetingsLibraryActions(library: rig.library, pasteboard: InertPasteboard(), changed: changed)
                .delete(id)
        case .clearLibrary:
            _ = try MeetingsPrivacyActions(library: rig.library, spool: rig.library.spoolStorage, changed: changed)
                .clearLibrary()
        }
        #expect(signals.get() == 1)
    }

    @Test func theJobOfAnotherMeetingGoesOn() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await plugin(process)
        let gone = try addMeeting(rig.store, "gone", NotesFixtures.meeting())
        let other = try addMeeting(rig.store, "other", NotesFixtures.meeting())
        rig.plugin.notes.regenerate(gone)
        #expect(await gate.reached.wait())
        rig.plugin.notes.regenerate(other)
        try await rig.plugin.noteSource.trash(key("gone"))
        #expect(await waitFor("both jobs to end") { !rig.plugin.notes.isBusy })
        #expect(process.contentRuns == 2)
        #expect(try rig.store.notesStatus(of: other) == .ok)
        await rig.plugin.deactivate()
    }

    @Test func deletingAnotherMeetingLeavesTheRunningJobAlone() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await plugin(process)
        let kept = try addMeeting(rig.store, "kept", NotesFixtures.meeting())
        _ = try addMeeting(rig.store, "gone", NotesFixtures.meeting())
        rig.plugin.notes.regenerate(kept)
        #expect(await gate.reached.wait())
        try await rig.plugin.noteSource.trash(key("gone"))
        // The look at the library that follows the delete has had its turns.
        for _ in 0..<50 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!gate.cancelled.isSet)
        gate.opened.set()
        #expect(await waitFor("the job to end") { !rig.plugin.notes.isBusy })
        #expect(try rig.store.notesStatus(of: kept) == .ok)
        await rig.plugin.deactivate()
    }

    /// A restore sends nothing, and the job that waited for its turn does not come back with the meeting.
    @Test func aQueuedJobOfADeletedMeetingDoesNotRunAfterARestore() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await plugin(process)
        let first = try addMeeting(rig.store, "first", NotesFixtures.meeting())
        let second = try addMeeting(rig.store, "second", NotesFixtures.meeting())
        rig.plugin.notes.regenerate(first)
        #expect(await gate.reached.wait())
        rig.plugin.notes.regenerate(second)
        try await rig.plugin.noteSource.trash(key("second"))
        #expect(await waitFor("the queued job to be dropped") { rig.plugin.notes.board.phase(of: second) == nil })
        _ = try await rig.plugin.noteSource.restore([key("second")])
        gate.opened.set()
        #expect(await waitFor("the jobs to end") { !rig.plugin.notes.isBusy })
        #expect(process.contentRuns == 1)
        #expect(try rig.store.notesStatus(of: second) == NotesStatus.none)
        await rig.plugin.deactivate()
    }

    @Test func afterARestoreTheNotesCanBeWrittenAgain() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await plugin(process)
        let id = try addMeeting(rig.store, "m", NotesFixtures.meeting())
        rig.plugin.notes.regenerate(id)
        #expect(await gate.reached.wait())
        try await rig.plugin.noteSource.trash(key("m"))
        #expect(await waitFor("the job to end") { !rig.plugin.notes.isBusy })
        _ = try await rig.plugin.noteSource.restore([key("m")])
        #expect(try rig.store.notesStatus(of: id) == NotesStatus.none, "not left running")
        #expect(process.contentRuns == 1, "the restore sent nothing")
        rig.plugin.notes.regenerate(id)
        #expect(await waitFor("the notes") { !rig.plugin.notes.isBusy })
        #expect(try rig.store.notesStatus(of: id) == .ok)
        await rig.plugin.deactivate()
    }

    @Test func theEarlierNotesAreThereAfterARestore() async throws {
        let gate = Gate()
        let process = CountingProviderProcess { call, _ in
            if call == 2 { try await gate.hold() }
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
        let rig = try await plugin(process)
        let id = try addMeeting(rig.store, "m", NotesFixtures.meeting())
        rig.plugin.notes.regenerate(id)
        #expect(await waitFor("the first notes") { !rig.plugin.notes.isBusy })
        rig.plugin.notes.regenerate(id)
        #expect(await gate.reached.wait())
        try await rig.plugin.noteSource.trash(key("m"))
        #expect(await waitFor("the job to end") { !rig.plugin.notes.isBusy })
        _ = try await rig.plugin.noteSource.restore([key("m")])
        let record = try #require(try rig.store.notesRecord(of: id))
        #expect(record.status == .ok)
        #expect(record.hasMarkdown)
        await rig.plugin.deactivate()
    }
}
