import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import LintelUI
import Testing

@testable import MeetingsPlugin

private let model = LLMModelCatalog.actionsModel
private let serverText = "http://127.0.0.1:8080"
/// The rig's clock.
private let now = 1_800_000_000.0
private let day = 86_400.0

/// Claude and the user's server take by themselves only meetings that end after they were chosen for actions; an
/// earlier one goes when the user asks for it on its tab (spec `2026-12-09-post-meeting-actions`).
@MainActor @Suite struct ActionsBacklogTests {
    /// Notes written on this Mac, so only a choice names a writer. `writers` has one entry per request.
    private struct Rig {
        let rig: ActionsRig
        let downloaded: Shared<Bool>
        let asked: Shared<[(meeting: Int64, writer: ActionsWriter)]>
        let release = LintelTestSupport.Latch()
        let clock = LintelTestSupport.TestClock()

        @MainActor init(downloaded isThere: Bool = false, held: Bool = false, sendsLastDay: Bool? = nil) throws {
            let downloaded = Shared(isThere)
            let asked = Shared<[(meeting: Int64, writer: ActionsWriter)]>([])
            self.downloaded = downloaded
            self.asked = asked
            let release = release
            let detector = FakeDetector { material, authorization throws(ActionsDetectionFailure) in
                asked.update { $0.append((material.document.id, authorization.writer)) }
                if held { guard await release.wait() else { throw ActionsDetectionFailure.cancelled } }
                return ActionsFixtureSet.detection(for: material)
            }
            let clock = clock
            rig = try ActionsRig(detector, settings: [:]) {
                $0.modelFile = { _ in downloaded.get() ? URL(filePath: "/invented/actions.gguf") : nil }
                $0.sleep = clock.sleeper
                if let sendsLastDay { $0.sendsLastDay = sendsLastDay }
            }
            #expect(rig.settings.setActionsServerURL(serverText))
        }

        /// A meeting that ended then, with notes by the built-in model; not handed to the service yet.
        @MainActor func meeting(ended: Double) async throws -> Int64 {
            let id = try await rig.meeting(provider: nil)
            try rig.store.write {
                try $0.execute(sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [ended, id])
            }
            return id
        }

        @MainActor func stored(_ id: Int64) async {
            rig.service.notesStored(id, origin: .builtIn)
            await rig.settle()
        }

        /// A meeting that ended then and waits, because nothing was chosen when its notes were stored.
        @MainActor func waiting(ended: Double) async throws -> Int64 {
            await rig.service.start()
            let id = try await meeting(ended: ended)
            await stored(id)
            return id
        }

        @MainActor func choose(_ choice: ActionsWriterPolicy.UserChoice, at date: Double) async {
            rig.chosenAt.update { $0 = date }
            rig.settings.setActionsWriterChoice(choice)
            await rig.service.writerChanged()
            await rig.settle()
        }

        /// One look of the watch for a writer; the watch ends once nothing waits.
        @MainActor func tick() async {
            guard !rig.service.waitingMeetings.isEmpty else { return }
            await clock.waitForSleepers(1)
            clock.advance(by: .seconds(15))
            await clock.waitForSleepers(1)
            await rig.settle()
        }

        func requests(for id: Int64) -> Int { asked.get().count { $0.meeting == id } }
    }

    @Test(arguments: [ActionsWriterPolicy.UserChoice.claude, .server])
    func aMeetingFromBeforeTheChoiceNeverGoesByItself(choice: ActionsWriterPolicy.UserChoice) async throws {
        let it = try Rig()
        let old = try await it.waiting(ended: now - 3600)

        await it.choose(choice, at: now - 1800)
        await it.tick()
        // A restart.
        await it.rig.service.shutDown()
        await it.rig.service.start()
        #expect(it.rig.service.waitingMeetings == [old])
        await it.tick()
        // The choice there and back.
        await it.choose(.thisMac, at: now - 1500)
        await it.choose(.none, at: now - 1400)
        await it.choose(choice, at: now - 1200)
        await it.tick()
        // Its notes written again.
        await it.stored(old)
        #expect(it.asked.get().isEmpty)
        #expect(try it.rig.status(old) == .needsWriter)

        // The next meeting goes by itself, and takes nothing else with it.
        let next = try await it.meeting(ended: now - 600)
        await it.stored(next)
        #expect(it.requests(for: next) == 1)
        #expect(it.asked.get().count == 1)

        // One click, one meeting, one request.
        let assistant: ActionAssistant = choice == .claude ? .anthropic : .server
        #expect(await it.rig.service.searchOffer(old) == assistant)
        #expect(await it.rig.service.searchOffer(next) == nil)
        #expect(try await it.rig.service.findActions(old, with: assistant))
        _ = try await it.rig.service.findActions(old, with: assistant)
        await it.rig.settle()
        await it.tick()
        #expect(it.requests(for: old) == 1)
        #expect(try it.rig.status(old) == .ok)
        #expect(await it.rig.service.searchOffer(old) == nil)
    }

    /// The notes of a meeting that ended before the choice may be written after it.
    @Test func notesStoredAfterTheChoiceDoNotSendAnEarlierMeeting() async throws {
        let it = try Rig()
        await it.rig.service.start()
        await it.choose(.claude, at: now - 1800)
        let old = try await it.meeting(ended: now - 3600)
        await it.stored(old)
        #expect(it.asked.get().isEmpty)
        #expect(try it.rig.status(old) == .needsWriter)
        #expect(await it.rig.service.searchOffer(old) == .anthropic)
    }

    /// A stored choice with no time (written by hand) sends nothing by itself.
    @Test func aChoiceOfUnknownTimeHoldsEveryMeeting() async throws {
        let it = try Rig()
        await it.rig.service.start()
        it.rig.harness.context.settings.set("claude", for: "actionsWriter")
        let id = try await it.meeting(ended: now - 60)
        await it.stored(id)
        #expect(it.asked.get().isEmpty)
        #expect(try it.rig.status(id) == .needsWriter)
    }

    @Test func aJobRunningOnThisMacDoesNotMoveToClaude() async throws {
        let it = try Rig(downloaded: true, held: true)
        it.rig.settings.setActionsWriterChoice(.thisMac)
        await it.rig.service.start()
        let old = try await it.meeting(ended: now - 3600)
        it.rig.service.notesStored(old, origin: .builtIn)
        await it.rig.detector.started.wait(atLeast: 1)
        it.rig.chosenAt.update { $0 = now - 1800 }
        it.rig.settings.setActionsWriterChoice(.claude)
        await it.rig.service.writerChanged()
        it.release.open()
        await it.rig.settle()
        #expect(it.asked.get().map(\.writer) == [.localModel(model)])
        #expect(try it.rig.status(old) == .needsWriter)
    }

    @Test func theModelOnThisMacTakesAnEarlierMeeting() async throws {
        let it = try Rig()
        let old = try await it.waiting(ended: now - 3600)
        await it.choose(.claude, at: now - 1800)
        it.downloaded.update { $0 = true }
        await it.choose(.thisMac, at: now - 1200)
        #expect(it.asked.get().map(\.writer) == [.localModel(model)])
        #expect(try it.rig.status(old) == .ok)
    }

    @Test func aClickForOneWriterSendsNothingToAnother() async throws {
        let it = try Rig()
        let old = try await it.waiting(ended: now - 3600)
        await it.choose(.server, at: now - 1800)
        #expect(try await it.rig.service.findActions(old, with: .anthropic) == false)
        await it.choose(.thisMac, at: now - 1200)
        #expect(await it.rig.service.searchOffer(old) == nil)
        #expect(try await it.rig.service.findActions(old, with: .anthropic) == false)
        await it.rig.settle()
        #expect(it.asked.get().isEmpty)
    }

    /// A click still in the queue when the writer changes: it named the earlier one.
    @Test func aClickStillQueuedDoesNotGoToAnotherWriter() async throws {
        let it = try Rig(held: true)
        let old = try await it.waiting(ended: now - 3600)
        await it.choose(.claude, at: now - 1800)
        let busy = try await it.meeting(ended: now - 600)
        it.rig.service.notesStored(busy, origin: .builtIn)
        await it.rig.detector.started.wait(atLeast: 1)
        #expect(try await it.rig.service.findActions(old, with: .anthropic))
        it.rig.chosenAt.update { $0 = now - 300 }
        it.rig.settings.setActionsWriterChoice(.server)
        await it.rig.service.writerChanged()
        it.release.open()
        await it.rig.settle()
        #expect(it.requests(for: old) == 0)
        #expect(try it.rig.status(old) == .needsWriter)
    }

    /// The owner's other answer: with the rule on, the choice also takes the waiting meetings of the 24 hours before
    /// it, the date in between or not. It is off.
    @Test(arguments: [false, true])
    func theLastDayGoesOnlyWithTheRuleOn(sendsLastDay: Bool) async throws {
        #expect(ActionsBacklog.sendsLastDay == false)
        let it = try Rig(sendsLastDay: sendsLastDay)
        // Ten minutes after midnight, UTC.
        let choice = (now / day).rounded(.down) * day + 600
        await it.rig.service.start()
        let yesterday = try await it.meeting(ended: choice - 1200)
        let oneDay = try await it.meeting(ended: choice - day)
        let older = try await it.meeting(ended: choice - day - 1)
        for id in [yesterday, oneDay, older] { await it.stored(id) }
        await it.choose(.claude, at: choice)
        #expect(it.asked.get().map(\.meeting) == (sendsLastDay ? [yesterday, oneDay] : []))
        #expect(try it.rig.status(older) == .needsWriter)
    }

    /// Every change of the choice for actions is a new moment of choosing, its removal too: with Claude still writing
    /// the notes, "Stop Using Claude" sends no earlier meeting, and the next one goes as the row in Settings says.
    @Test(arguments: [ActionsWriterPolicy.UserChoice.claude, .server], [false, true])
    func takingTheChoiceBackSendsNoEarlierMeeting(choice: ActionsWriterPolicy.UserChoice, sendsLastDay: Bool)
        async throws
    {
        // Claude writes the notes.
        let rig = try ActionsRig { $0.sendsLastDay = sendsLastDay }
        #expect(rig.settings.setActionsServerURL(serverText))
        func meeting(ended: Double) async throws -> Int64 {
            let id = try await rig.meeting()
            try rig.store.write {
                try $0.execute(sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [ended, id])
            }
            rig.notesStored(id)
            await rig.settle()
            return id
        }
        func choose(_ choice: ActionsWriterPolicy.UserChoice, at date: Double) async {
            rig.chosenAt.update { $0 = date }
            rig.settings.setActionsWriterChoice(choice)
            await rig.service.writerChanged()
            await rig.settle()
        }
        await rig.service.start()
        // Older than the 24 hours the other answer of the owner would take.
        await choose(choice, at: now - 2 * day)
        await choose(.thisMac, at: now - 2 * day + 60)
        await choose(choice, at: now - 3600)
        let old = try await meeting(ended: now - 3 * day)
        #expect(rig.detector.meetings.isEmpty)

        await choose(.none, at: now - 1800)
        await rig.service.shutDown()
        await rig.service.start()
        await rig.settle()
        #expect(rig.detector.meetings.isEmpty)
        #expect(try rig.status(old) == .needsWriter)

        // Its notes written again, and one more that ended before the button.
        rig.notesStored(old)
        let justBefore = try await meeting(ended: now - 2400)
        #expect(rig.detector.meetings.isEmpty, "also within 24 hours of a removal")
        #expect(try rig.status(justBefore) == .needsWriter)

        let next = try await meeting(ended: now - 60)
        #expect(rig.detector.meetings == [next])

        #expect(await rig.service.searchOffer(old) == .anthropic)
        #expect(try await rig.service.findActions(old, with: .anthropic))
        await rig.settle()
        #expect(rig.detector.meetings == [next, old])
    }

    /// Who never chose an assistant for actions has Claude from the notes alone, as before.
    @Test func withNoChoiceEverClaudeOfTheNotesTakesEveryMeeting() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        rig.settings.setActionsWriterChoice(.none)
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(rig.settings.actionsWriterChosenAt == nil)
        #expect(rig.detector.meetings == [id])
    }

    @Test func theConsentSaysTheLastDayOnlyWithTheRuleOn() {
        #expect(
            ActionsClaudeConsent.paragraphs(includesBacklog: false).map(\.key) == [ActionsClaudeConsent.summary.key])
        #expect(
            ActionsClaudeConsent.paragraphs(includesBacklog: true).map(\.key)
                == [ActionsClaudeConsent.summary.key, ActionsClaudeConsent.backlog.key])
    }

    @Test func everyChangeOfTheChoiceStoresItsTime() throws {
        let it = try Rig()
        let settings = it.rig.settings
        func choose(_ choice: ActionsWriterPolicy.UserChoice, at date: Double) -> Double? {
            it.rig.chosenAt.update { $0 = date }
            settings.setActionsWriterChoice(choice)
            return settings.actionsWriterChosenAt?.timeIntervalSince1970
        }
        #expect(choose(.none, at: 50) == nil, "nothing was ever chosen")
        #expect(choose(.claude, at: 100) == 100)
        #expect(choose(.claude, at: 200) == 100, "the same choice again keeps its time")
        #expect(choose(.server, at: 300) == 300)
        #expect(choose(.thisMac, at: 400) == 400)
        #expect(choose(.claude, at: 500) == 500)
        #expect(choose(.none, at: 600) == 600)
        #expect(choose(.none, at: 650) == 600)
        settings.clearActionsWriter()
        #expect(settings.actionsWriterChosenAt == nil)
    }

    /// The stored moment is a line a meeting has to end after, so it is never before the moment of the choice.
    @Test func theMomentOfAChoiceIsNeverStoredEarlierThanItWasMade() throws {
        let it = try Rig()
        let settings = it.rig.settings
        let at = 1_800_000_000.000_2
        it.rig.chosenAt.update { $0 = at }
        settings.setActionsWriterChoice(.claude)
        let stored = try #require(settings.actionsWriterChosenAt).timeIntervalSince1970
        #expect(stored >= at && stored - at < 0.001_01, "\(stored - at)")
    }
}
