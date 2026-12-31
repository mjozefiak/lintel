import Foundation
import GRDB
import LintelKit
import LintelProviders
import LintelSpeech
import LintelTestSupport
import LintelUI
import Testing

@testable import MeetingsPlugin

/// The rig's clock.
private let now = 1_800_000_000.0

/// What choosing Claude for the notes allows for the actions (`ClaudeNotesConsent`), mode by mode. The rig's own mode
/// is `.notesOnly`: a meeting with notes by Claude waits, and not one request is made before the user's yes. The build
/// runs `.newChoicesCoverActions` (`ActionsFollowModelTests`). The settings here are those of somebody who chose Claude
/// for the notes before the actions existed (`ProviderFixtures.chosen`).
@MainActor @Suite struct ActionsNotesConsentTests {
    /// `asked` has one entry per detection; a detection is the only thing that could send.
    private struct Rig {
        let rig: ActionsRig
        let asked = Shared<[(meeting: Int64, writer: ActionsWriter)]>([])
        let clock = LintelTestSupport.TestClock()

        @MainActor init(
            _ consent: ClaudeNotesConsent = .notesOnly, settings: [String: SettingValue] = ProviderFixtures.chosen
        ) throws {
            let asked = asked
            let detector = FakeDetector { material, authorization throws(ActionsDetectionFailure) in
                asked.update { $0.append((material.document.id, authorization.writer)) }
                return ActionsFixtureSet.detection(for: material)
            }
            let clock = clock
            rig = try ActionsRig(detector, settings: settings) {
                $0.notesConsent = consent
                $0.sleep = clock.sleeper
            }
        }

        @MainActor func meeting(ended: Double = now - 3600) async throws -> Int64 {
            let id = try await rig.meeting()
            try rig.store.write {
                try $0.execute(sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [ended, id])
            }
            return id
        }

        @MainActor func stored(_ id: Int64) async {
            rig.notesStored(id)
            await rig.settle()
        }

        /// A meeting whose notes by Claude were just stored.
        @MainActor func withNotes(ended: Double = now - 3600) async throws -> Int64 {
            await rig.service.start()
            let id = try await meeting(ended: ended)
            await stored(id)
            return id
        }

        /// One look of the watch for a writer.
        @MainActor func tick() async {
            guard !rig.service.waitingMeetings.isEmpty else { return }
            await clock.waitForSleepers(1)
            clock.advance(by: .seconds(15))
            await clock.waitForSleepers(1)
            await rig.settle()
        }

        @MainActor func allow(_ id: Int64, at date: Double) async -> Bool {
            rig.chosenAt.update { $0 = date }
            let allowed = (try? await rig.service.allowActions(id, with: .anthropic)) ?? false
            await rig.settle()
            return allowed
        }
    }

    @Test func theBuildLetsANewChoiceOfTheModelCoverActions() {
        #expect(ClaudeNotesConsent.current == .newChoicesCoverActions)
    }

    @Test func nothingIsAskedOfClaudeBeforeTheUsersYes() async throws {
        let it = try Rig()
        let id = try await it.withNotes()
        #expect(try it.rig.status(id) == .needsWriter)
        #expect(await it.rig.service.consentOffer(id) == .anthropic)
        // Not the offer of one meeting: a click on that one would not be a yes to anything.
        #expect(await it.rig.service.searchOffer(id) == nil)

        await it.tick()
        // A restart.
        await it.rig.service.shutDown()
        await it.rig.service.start()
        await it.tick()
        // "Regenerate notes" stores them again.
        await it.stored(id)
        // A stale button, Try Again, another model of the notes and a look at the choice.
        #expect(try await it.rig.service.findActions(id, with: .anthropic) == false)
        #expect(await it.rig.service.retry(id) == false)
        it.rig.settings.setNotesProvider(NotesProviderSelection(provider: .claudeCode, model: "opus"))
        it.rig.service.selectionChanged()
        await it.rig.service.writerChanged()
        await it.rig.settle()
        await it.tick()

        #expect(it.asked.get().isEmpty)
        #expect(try it.rig.status(id) == .needsWriter)
        #expect(it.rig.settings.actionsWriterChoice == .none, "nothing was chosen for the user")
    }

    /// The last check before a request: the policy names no writer, so a job made for Claude is refused.
    @Test func aJobForClaudeIsNotAuthorizedWithoutTheYes() async throws {
        let it = try Rig()
        let settings = it.rig.settings
        let resolver = ActionsWriterResolver(settings: settings, isReleased: true, modelFile: { _ in nil })
        let authorization = ActionsAuthorization(
            writer: .provider(ActionsFixtureSet.selection), isOn: { true },
            currentWriter: { await resolver.writer(for: .claude) }, isMeetingLive: { true })
        #expect(await authorization.decision() == .denied(.noConsent))
    }

    @Test func theYesIsAskedOnceAndStandsForLaterMeetings() async throws {
        let it = try Rig()
        let older = try await it.withNotes(ended: now - 7200)
        let asked = try await it.meeting(ended: now - 3600)
        await it.stored(asked)
        #expect(it.asked.get().isEmpty)

        #expect(await it.allow(asked, at: now - 1800))
        #expect(it.asked.get().map(\.meeting) == [asked])
        #expect(it.asked.get().map(\.writer) == [.provider(ActionsFixtureSet.actionsSelection)])
        #expect(it.rig.settings.actionsWriterChoice == .claude)
        #expect(try it.rig.status(asked) == .ok)
        // The other meeting from before the yes keeps waiting, for the click of its own.
        await it.tick()
        #expect(try it.rig.status(older) == .needsWriter)
        #expect(await it.rig.service.consentOffer(older) == nil)
        #expect(await it.rig.service.searchOffer(older) == .anthropic)

        let next = try await it.meeting(ended: now - 600)
        await it.stored(next)
        #expect(it.asked.get().map(\.meeting) == [asked, next])
    }

    @Test func noQuestionAfterNotNowOrWithAnotherChoiceOrSwitchedOff() async throws {
        let cases: [(String, @MainActor (MeetingsSettings) -> Void)] = [
            ("not now", { $0.setActionsWriterAsked() }),
            ("this Mac", { $0.setActionsWriterChoice(.thisMac) }),
            ("switched off", { $0.setActionsEnabled(false) }),
            ("notes written on this Mac now", { $0.clearNotesProvider() }),
        ]
        for (name, change) in cases {
            let it = try Rig()
            let id = try await it.withNotes()
            change(it.rig.settings)
            await it.rig.service.writerChanged()
            await it.rig.settle()
            #expect(await it.rig.service.consentOffer(id) == nil, "\(name)")
            #expect(await it.allow(id, at: now) == false, "\(name)")
            #expect(it.asked.get().isEmpty, "\(name)")
            #expect(it.rig.settings.actionsWriterChoice != .claude, "a refused yes stored the choice: \(name)")
        }
    }

    // MARK: The other answers of the owner

    /// D11: the choice for the notes is the consent, so the meeting goes by itself and nothing is asked.
    @Test func everyChoiceCoversActionsUnderD11() async throws {
        let it = try Rig(.everyChoiceCoversActions)
        let id = try await it.withNotes()
        #expect(it.asked.get().map(\.meeting) == [id])
        #expect(await it.rig.service.consentOffer(id) == nil)
        #expect(
            it.rig.service.notesChoiceActions
                == NotesChoiceActions(listsWhatActionsSend: true, noticeNamesActions: true))
        #expect(!it.rig.service.newChoiceCoversActions)
    }

    /// New choices cover both: who chose under the earlier words is told (nothing goes until then), a choice marked at
    /// its time goes by itself.
    @Test func onlyANewChoiceCoversActionsUnderTheMiddleAnswer() async throws {
        let earlier = try Rig(.newChoicesCoverActions)
        let waiting = try await earlier.withNotes()
        #expect(earlier.asked.get().isEmpty)
        #expect(await earlier.rig.service.consentOffer(waiting) == nil)
        #expect(earlier.rig.service.searchNotice == .anthropic)
        #expect(earlier.rig.service.notesChoiceActions == NotesChoiceActions(listsWhatActionsSend: true))
        #expect(earlier.rig.service.newChoiceCoversActions)

        let new = try Rig(.newChoicesCoverActions)
        new.rig.settings.setNotesProviderCoversActions(true)
        let id = try await new.withNotes()
        #expect(new.asked.get().map(\.meeting) == [id])
        #expect(
            new.rig.service.notesChoiceActions
                == NotesChoiceActions(listsWhatActionsSend: true, noticeNamesActions: true))
        // Back to this Mac and no mark is left for a later choice.
        new.rig.settings.clearNotesProvider()
        new.rig.settings.setNotesProvider(ActionsFixtureSet.selection)
        #expect(!new.rig.settings.notesChoiceCoversActions(.newChoicesCoverActions))
    }

    @Test func theNoticeSaysNothingOfActionsThatAreOffAndListsAChoiceOfItsOwn() async throws {
        let it = try Rig()
        #expect(it.rig.service.notesChoiceActions == NotesChoiceActions(saysNotesOnly: true))
        it.rig.settings.setActionsWriterChoice(.claude)
        #expect(
            it.rig.service.notesChoiceActions
                == NotesChoiceActions(saysNotesOnly: true, listsWhatActionsSend: true, noticeNamesActions: true))
        it.rig.settings.setActionsEnabled(false)
        #expect(it.rig.service.notesChoiceActions == NotesChoiceActions())

        let unreleased = try ActionsRig(released: false)
        #expect(unreleased.service.notesChoiceActions == NotesChoiceActions())
        #expect(!unreleased.service.newChoiceCoversActions)
    }
}
