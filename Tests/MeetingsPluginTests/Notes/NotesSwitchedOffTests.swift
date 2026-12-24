import Foundation
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// Automatic notes switched off ends what an automatic job sends to the provider; a job the user asked for goes on.
@MainActor
@Suite struct NotesSwitchedOffTests {
    private typealias W = NamesWiring

    private static let settings = ProviderFixtures.chosen.merging(
        ["plugins.meetings.notesEnabled": .bool(true)]) { _, new in new }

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

    /// Holds the first process at the gate; `failing` makes that attempt one the pipeline would retry.
    private func provider(_ gate: Gate, failing: Bool = false) -> CountingProviderProcess {
        CountingProviderProcess { call, _ in
            if call == 1 {
                try await gate.hold()
                if failing { return ProviderFixtures.output(answer: "", isError: true) }
            }
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
    }

    private func rig(
        _ process: CountingProviderProcess, handler: ScriptedLLM.Handler? = nil
    ) async throws -> NotesServiceRig {
        var settings = Self.settings
        settings["plugins.meetings.selfName"] = .string(W.owner)
        // The names pass has a time limit of its own, which also cancels the process: out of the way here.
        let rig = try NotesServiceRig(
            settings: settings, handler: handler ?? W.answering(),
            providerRunner: ProviderFixtures.runner(process, gate: ProviderGate()),
            configureNames: { $0.timeout = .seconds(600) })
        await rig.start()
        return rig
    }

    /// The switch as the Settings pane writes it: the value, then the service is told.
    private func switchNotes(_ on: Bool, _ rig: NotesServiceRig) async {
        rig.settings.setNotesEnabled(on)
        await rig.service.refreshAvailability()
    }

    private func expectNoError(_ rig: NotesServiceRig, _ id: Int64, sourceLocation: SourceLocation = #_sourceLocation)
        throws
    {
        #expect(try rig.record(id).status == .none, "as before the job", sourceLocation: sourceLocation)
        #expect(rig.service.board.snapshot.providerFailure == nil, sourceLocation: sourceLocation)
    }

    @Test func theRunningProcessOfAnAutomaticJobIsStopped() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let id = try await rig.addMeeting()
        rig.service.meetingBecameReady(id)
        #expect(await gate.reached.wait())
        await switchNotes(false, rig)
        let stopped = await gate.cancelled.wait()
        gate.opened.set()
        #expect(stopped)
        #expect(await rig.settle())
        #expect(process.contentRuns == 1)
        try expectNoError(rig, id)
    }

    /// The service is not told: the authorization alone must say no before the next process.
    @Test func noFurtherPartIsSentOnceTheSwitchIsOff() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let id = try await rig.addMeeting(NotesDeletionStopsSendingTests.longMeeting)
        rig.service.meetingBecameReady(id)
        #expect(await gate.reached.wait())
        rig.settings.setNotesEnabled(false)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 1)
        try expectNoError(rig, id)
    }

    @Test func noSecondAttemptIsMadeOnceTheSwitchIsOff() async throws {
        let gate = Gate()
        let process = provider(gate, failing: true)
        let rig = try await rig(process)
        let id = try await rig.addMeeting()
        rig.service.meetingBecameReady(id)
        #expect(await gate.reached.wait())
        rig.settings.setNotesEnabled(false)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 1)
    }

    @Test func nothingFollowsTheNamesPassThatWasStopped() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let id = try await W.addMeeting(rig)
        rig.service.meetingBecameReady(id)
        #expect(await gate.reached.wait())
        await switchNotes(false, rig)
        let stopped = await gate.cancelled.wait()
        gate.opened.set()
        #expect(stopped)
        #expect(await rig.settle())
        #expect(process.contentRuns == 1, "the notes are not sent after the names")
        try expectNoError(rig, id)
    }

    @Test func theSwitchInSettingsStopsIt() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let directory = try TemporaryDirectory()
        let pane = NotesSettingsModel(
            settings: rig.settings, service: rig.service,
            manager: ModelManager(
                directory: directory.url, downloader: InstantDownloader(data: [:]), availableSpace: { _ in .max }),
            lease: rig.lease)
        let id = try await rig.addMeeting()
        rig.service.meetingBecameReady(id)
        #expect(await gate.reached.wait())
        pane.enabled = false
        let stopped = await gate.cancelled.wait()
        gate.opened.set()
        #expect(stopped)
        #expect(await rig.settle())
        try expectNoError(rig, id)
    }

    @Test func aJobTheUserAskedForGoesOn() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let id = try await rig.addMeeting()
        rig.service.regenerate(id)
        #expect(await gate.reached.wait())
        await switchNotes(false, rig)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(!gate.cancelled.isSet)
        #expect(try rig.record(id).status == .ok)
    }

    @Test func whatTheUserAsksForDuringAnAutomaticJobIsStillWritten() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let id = try await rig.addMeeting()
        rig.service.meetingBecameReady(id)
        #expect(await gate.reached.wait())
        rig.service.regenerate(id)
        await switchNotes(false, rig)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 2)
        #expect(try rig.record(id).status == .ok)
    }

    @Test func whatTheUserAsksForWhileItWaitsIsStillWritten() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let first = try await rig.addMeeting()
        let second = try await rig.addMeeting()
        rig.service.meetingBecameReady(first)
        rig.service.meetingBecameReady(second)
        #expect(await gate.reached.wait())
        rig.service.regenerate(second)
        await switchNotes(false, rig)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 2)
        try expectNoError(rig, first)
        #expect(try rig.record(second).status == .ok)
    }

    /// The second meeting waits its turn when ⌘R is pressed on it, and by its turn the notes are local with no model
    /// on this Mac: it waits for the model as it would have without ⌘R, and is written when the model comes.
    @Test func aRequestOnAWaitingMeetingKeepsItsLaterNotes() async throws {
        let gate = Gate()
        let rig = try await rig(provider(gate))
        let first = try await rig.addMeeting()
        let second = try await rig.addMeeting()
        rig.service.meetingBecameReady(first)
        rig.service.meetingBecameReady(second)
        #expect(await gate.reached.wait())
        rig.service.regenerate(second)
        chooseLocalWithNoModel(rig)
        rig.service.selectionChanged()
        gate.opened.set()
        #expect(await rig.settle())
        #expect(try rig.store.meetingsAwaitingNotesModel().sorted() == [first, second])
        #expect(rig.modelsOpened.get().count == 1, "the request still offers the download")

        rig.file.update { $0 = URL(filePath: "/models/llm/notes-test.gguf") }
        await rig.service.refreshAvailability()
        #expect(await rig.settle())
        #expect(try rig.record(second).status == .ok)
    }

    @Test func aRequestDuringAnAutomaticJobKeepsItsLaterNotes() async throws {
        let gate = Gate()
        let rig = try await rig(provider(gate))
        let id = try await rig.addMeeting()
        rig.service.meetingBecameReady(id)
        #expect(await gate.reached.wait())
        rig.service.regenerate(id)
        chooseLocalWithNoModel(rig)
        rig.service.selectionChanged()
        gate.opened.set()
        #expect(await rig.settle())
        #expect(try rig.store.meetingsAwaitingNotesModel() == [id])
    }

    @Test func aRequestAfterTheSwitchWentOffAndOnLeavesNoWait() async throws {
        let gate = Gate()
        let rig = try await rig(provider(gate))
        let first = try await rig.addMeeting()
        let second = try await rig.addMeeting()
        rig.service.meetingBecameReady(first)
        rig.service.meetingBecameReady(second)
        #expect(await gate.reached.wait())
        rig.service.regenerate(second)
        chooseLocalWithNoModel(rig)
        await switchNotes(false, rig)
        await switchNotes(true, rig)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(try rig.store.meetingsAwaitingNotesModel().isEmpty)
    }

    /// "Write on This Mac" decides for this Mac only: it leaves no wait that a later run by the setting would end.
    @Test func writeOnThisMacOnAWaitingMeetingLeavesNoWait() async throws {
        let gate = Gate()
        let rig = try await rig(provider(gate))
        let first = try await rig.addMeeting()
        let second = try await rig.addMeeting()
        rig.service.meetingBecameReady(first)
        rig.service.meetingBecameReady(second)
        #expect(await gate.reached.wait())
        rig.service.writeOnThisMac(second)
        rig.file.update { $0 = nil }
        gate.opened.set()
        #expect(await rig.settle())
        #expect(try rig.store.meetingsAwaitingNotesModel().isEmpty)
        #expect(rig.service.board.snapshot.awaitingModel.isEmpty)
    }

    private func chooseLocalWithNoModel(_ rig: NotesServiceRig) {
        rig.file.update { $0 = nil }
        rig.settings.clearNotesProvider()
    }

    @Test func offAndOnAgainSendsNothingByItselfForEarlierMeetings() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let first = try await rig.addMeeting()
        let second = try await rig.addMeeting()
        rig.service.meetingBecameReady(first)
        rig.service.meetingBecameReady(second)
        #expect(await gate.reached.wait())
        await switchNotes(false, rig)
        await switchNotes(true, rig)
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 1)
        try expectNoError(rig, first)
        try expectNoError(rig, second)
        // A meeting that becomes ready afterwards is written as usual.
        let third = try await rig.addMeeting()
        rig.service.meetingBecameReady(third)
        #expect(await rig.settle())
        #expect(try rig.record(third).status == .ok)
    }

    /// A rewrite that follows from an automatic job (here: another model was chosen) is not a request of the user.
    @Test func theRewriteThatFollowsAnAutomaticJobStaysAutomatic() async throws {
        let gate = Gate()
        let process = provider(gate)
        let rig = try await rig(process)
        let id = try await rig.addMeeting()
        rig.service.meetingBecameReady(id)
        #expect(await gate.reached.wait())
        rig.settings.setNotesEnabled(false)
        rig.harness.settings.setValue(.string("opus"), forKey: "plugins.meetings.notesProviderModel")
        rig.service.selectionChanged()
        gate.opened.set()
        #expect(await rig.settle())
        #expect(process.contentRuns == 1)
        try expectNoError(rig, id)
    }
}
