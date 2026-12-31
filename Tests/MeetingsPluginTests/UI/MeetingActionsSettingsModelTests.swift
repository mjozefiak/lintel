import AppKit
import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Synchronization
import Testing

@testable import MeetingsPlugin

/// The "Actions" card of Settings → Meetings as the running app builds it: its state from the settings and the disk,
/// and what its clicks store.
@MainActor
struct ActionsCardRig {
    static let enabledKey = "plugins.meetings.actionsEnabled"
    static let writerKey = "plugins.meetings.actionsWriter"
    static let askedKey = "plugins.meetings.actionsWriterAsked"

    let harness: MeetingsHarness
    let settings: MeetingsSettings
    let looks = Shared(0)
    let told = Shared(0)
    /// What the look at Claude's program finds, and how often it was asked.
    let problem = Shared<ActionAssistantProblem?>(nil)
    let checks = Shared(0)
    let steps = Shared<[ActionsAssistantProblemView.Step]>([])
    let model: MeetingActionsSettingsModel

    init(
        _ initial: [String: SettingValue] = [:], downloaded: Bool = false, memory: UInt64 = 64 << 30,
        consent: ClaudeNotesConsent = .current, apps: Shared<[ActionTarget]> = Shared([]),
        appChanges: AsyncStream<Void> = AsyncStream { $0.finish() }, macModelReleased: Bool = true
    ) throws {
        harness = try MeetingsHarness(settings: initial)
        let settings = MeetingsSettings(harness.context.settings, physicalMemory: memory)
        self.settings = settings
        let looks = looks
        let told = told
        let problem = problem
        let checks = checks
        let steps = steps
        model = MeetingActionsSettingsModel(
            settings: settings, notesProvider: { settings.notesProviderSelection },
            modelFile: { _ in
                looks.update { $0 += 1 }
                return downloaded ? URL(filePath: "/dev/null") : nil
            },
            writerChanged: { told.update { $0 += 1 } },
            assistantProblem: { [problem, checks] in
                checks.update { $0 += 1 }
                return problem.get()
            },
            takeStep: { [steps] step in steps.update { $0.append(step) } }, notesConsent: consent,
            targets: { apps.get() }, appChanges: { appChanges }, isMacModelReleased: macModelReleased)
    }

    /// Whether any of the keys a click of the card can write is stored.
    var stored: [String] {
        [Self.enabledKey, Self.writerKey, Self.askedKey].filter { harness.settings.value(forKey: $0) != nil }
    }
}

@MainActor
@Suite("Meetings: what the actions switch promises", .timeLimit(.minutes(10)))
struct ActionsCardPromiseTests {
    nonisolated private static let mail = ActionTarget(
        connectorID: ConnectorID(rawValue: "mail.draft"), appName: "Mail", content: .native(.mail))
    nonisolated private static let event = ActionTarget(
        connectorID: ConnectorID(rawValue: "calendar.mac"), appName: "Calendar", content: .native(.event))
    nonisolated private static let tracker = ActionTarget(
        connectorID: ConnectorID(rawValue: "linear"), appName: "Linear", content: .native(.task))

    @Test(
        "tickets are promised only with an app that takes tasks",
        arguments: [
            ([ActionTarget](), false), ([mail, event], false), ([tracker], true), ([mail, event, tracker], true),
        ])
    func targetsDecide(targets: [ActionTarget], takesTasks: Bool) async throws {
        let rig = try ActionsCardRig(apps: Shared(targets))
        await rig.model.refresh()
        #expect(rig.model.state.takesTasks == takesTasks)
    }

    @Test("connecting or disconnecting an app changes the promise while the card is on screen")
    func follows() async throws {
        let apps = Shared([Self.mail, Self.event])
        let (changes, changed) = AsyncStream<Void>.makeStream()
        let rig = try ActionsCardRig(apps: apps, appChanges: changes)
        let following = Task { await rig.model.followApps() }

        apps.update { $0.append(Self.tracker) }
        changed.yield()
        #expect(await waitForObserved("tickets in the help") { rig.model.state.takesTasks })

        apps.update { $0.removeLast() }
        changed.yield()
        #expect(await waitForObserved("no tickets in the help") { !rig.model.state.takesTasks })

        changed.finish()
        await following.value
    }
}

extension MeetingActionsSettingsModel {
    /// A card whose look at Claude's program finds it usable.
    convenience init(
        settings: MeetingsSettings, notesProvider: @escaping @MainActor () -> NotesProviderSelection?,
        modelFile: @escaping @Sendable (LLMModel) async -> URL?,
        writerChanged: @escaping @MainActor () async -> Void
    ) {
        self.init(
            settings: settings, notesProvider: notesProvider, modelFile: modelFile, writerChanged: writerChanged,
            assistantProblem: { nil }, takeStep: { _ in })
    }
}

@MainActor
@Suite struct MeetingActionsSettingsModelTests {
    @Test(
        "Use Claude stores nothing when the program cannot be used, and says why with one next step",
        arguments: [ActionAssistantProblem.notInstalled, .notSignedIn, .outdated, .tooNew])
    func useClaudeStoresNothingWithoutTheProgram(found: ActionAssistantProblem) async throws {
        let rig = try ActionsCardRig()
        await rig.model.refresh()
        rig.problem.update { $0 = found }
        rig.model.perform(.showClaudeConsent)
        #expect(rig.checks.get() == 0, "opening the consent looks at nothing")
        await rig.model.perform(.useClaude)?.value
        #expect(rig.stored.isEmpty && rig.told.get() == 0)
        #expect(rig.model.state.problem == found && !rig.model.state.isChecking)
        #expect(rig.model.state.choiceStep == .claudeConsent && rig.model.state.writer != .claude)

        let step = try #require(ActionsAssistantProblemView.step(for: found))
        #expect(rig.model.perform(.nextStep(step)) == nil)
        #expect(rig.steps.get() == [step])

        // Fixed: the same button chooses Claude.
        rig.problem.update { $0 = nil }
        await rig.model.perform(.useClaude)?.value
        #expect(rig.stored == [ActionsCardRig.writerKey] && rig.told.get() == 1)
        #expect(rig.model.state.problem == nil && rig.model.state.writer == .claude)
    }

    @Test("Back while the program is looked at stores nothing")
    func backStopsTheChoice() async throws {
        let rig = try ActionsCardRig()
        await rig.model.refresh()
        rig.model.perform(.showClaudeConsent)
        let check = rig.model.perform(.useClaude)
        #expect(rig.model.state.isChecking)
        #expect(rig.model.perform(.useClaude) == nil, "one look at a time")
        rig.model.perform(.back)
        await check?.value
        #expect(rig.stored.isEmpty && rig.told.get() == 0)
        #expect(!rig.model.state.isChecking && rig.model.state.choiceStep == .options)
    }

    @Test("before the look on the disk only the switch is known, and the card offers nothing the app cannot do")
    func beforeTheLook() throws {
        let rig = try ActionsCardRig()
        #expect(!rig.model.state.knowsWriter)
        #expect(rig.model.state.findsActions)
        #expect(rig.model.state.offers == [])
        #expect(rig.looks.get() == 0)
        #expect(rig.stored.isEmpty)
    }

    @Test("who finds actions follows the model on the disk, the Mac and the writer of the notes")
    func theWriterFromTheSettings() async throws {
        func state(
            _ initial: [String: SettingValue] = [:], downloaded: Bool = false, memory: UInt64 = 64 << 30,
            consent: ClaudeNotesConsent = .current
        ) async throws -> MeetingActionsSettingsState {
            let rig = try ActionsCardRig(initial, downloaded: downloaded, memory: memory, consent: consent)
            await rig.model.refresh()
            #expect(rig.model.state.knowsWriter)
            #expect(rig.stored.allSatisfy { initial[$0] != nil }, "looking stores nothing")
            return rig.model.state
        }

        let missing = try await state()
        #expect(missing.localModel == .downloadable && missing.writer == nil && missing.notesOnThisMac)
        #expect(!missing.offersDownload, "no download in the app yet")

        let installed = try await state(downloaded: true)
        #expect(installed.localModel == .installed && installed.writer == nil, "the file alone chooses nothing")
        #expect(installed.modelName == LLMModelCatalog.actionsModel.package.title)
        let chosenHere = try await state([ActionsCardRig.writerKey: .string("thisMac")], downloaded: true)
        #expect(chosenHere.writer == .thisMac)

        let weak = try await state(downloaded: true, memory: 16 << 30)
        #expect(weak.localModel == .tooWeak && weak.writer == nil)

        let notesByClaude = try await state(ProviderFixtures.chosen)
        #expect(notesByClaude.writer == nil && !notesByClaude.notesOnThisMac, "the notes choice is no consent")
        let covered = try await state(ProviderFixtures.chosen, consent: .everyChoiceCoversActions)
        #expect(covered.writer == .claudeForNotes)

        let chosen = try await state([ActionsCardRig.writerKey: .string("claude")])
        #expect(chosen.writer == .claude)

        let server = try await state([
            ActionsCardRig.writerKey: .string("server"),
            "plugins.meetings.actionsServerURL": .string("http://127.0.0.1:11434"),
        ])
        #expect(server.writer == .server("127.0.0.1:11434"))
    }

    @Test("the switch is stored and told to the service")
    func theSwitch() async throws {
        let rig = try ActionsCardRig(downloaded: true)
        await rig.model.refresh()
        await rig.model.perform(.setFindsActions(false))?.value
        #expect(!rig.model.state.findsActions && !rig.settings.actionsEnabled)
        #expect(rig.told.get() == 1)
        await rig.model.perform(.setFindsActions(true))?.value
        #expect(rig.model.state.findsActions && rig.told.get() == 2)
    }

    @Test("Use This Mac takes the actions from Claude, and Stop Using Claude takes the choice back")
    func leavingClaude() async throws {
        let here = try ActionsCardRig(ProviderFixtures.chosen, downloaded: true)
        await here.model.refresh()
        await here.model.perform(.useThisMac)?.value
        #expect(here.settings.actionsWriterChoice == .thisMac)
        #expect(here.model.state.writer == .thisMac && here.told.get() == 1)

        let away = try ActionsCardRig([ActionsCardRig.writerKey: .string("claude")])
        await away.model.refresh()
        await away.model.perform(.stopUsingClaude)?.value
        #expect(away.settings.actionsWriterChoice == .none)
        #expect(away.model.state.writer == nil && away.told.get() == 1)
    }

    @Test("until Use Claude is clicked nothing is stored: not by opening the consent, Back or closing the card")
    func nothingBeforeTheConsent() async throws {
        let rig = try ActionsCardRig()
        await rig.model.refresh()
        // Without the consent on the screen there is nothing to click.
        #expect(rig.model.perform(.useClaude) == nil)
        #expect(rig.model.perform(.showClaudeConsent) == nil)
        #expect(rig.model.state.choiceStep == .claudeConsent)
        #expect(rig.model.perform(.back) == nil)
        #expect(rig.model.state.choiceStep == .options)
        #expect(rig.model.perform(.useClaude) == nil)
        // The card closed with the consent open and opened again.
        rig.model.perform(.showClaudeConsent)
        await rig.model.refresh()
        #expect(rig.model.state.choiceStep == .options)
        #expect(rig.model.perform(.useClaude) == nil)
        #expect(rig.stored.isEmpty && rig.told.get() == 0)

        rig.model.perform(.showClaudeConsent)
        await rig.model.perform(.useClaude)?.value
        #expect(rig.stored == [ActionsCardRig.writerKey])
        #expect(rig.settings.actionsWriterChoice == .claude && rig.told.get() == 1)
        #expect(rig.model.state.writer == .claude && rig.model.state.choiceStep == .options)
    }

    @Test("Not now is asked once: the card opened again shows only the quiet line, and Choose brings the choice back")
    func notNowAsksOnce() async throws {
        let rig = try ActionsCardRig()
        await rig.model.refresh()
        #expect(!rig.model.state.saidNotNow)
        await rig.model.perform(.notNow)?.value
        #expect(rig.stored == [ActionsCardRig.askedKey] && rig.told.get() == 1)

        let again = MeetingActionsSettingsModel(
            settings: rig.settings, notesProvider: { nil }, modelFile: { _ in nil }, writerChanged: {})
        await again.refresh()
        #expect(again.state.saidNotNow && !again.state.isChanging && again.state.writer == nil)
        again.perform(.choose)
        #expect(again.state.isChanging)
        #expect(rig.stored == [ActionsCardRig.askedKey])
    }

    @Test("a waiting meeting goes to Claude only after Use Claude, and not after Stop Using Claude")
    func claudeGetsNothingBeforeTheClickAndAfterTheWithdrawal() async throws {
        let rig = try ActionsRig(settings: ["plugins.meetings.notesEnabled": .bool(true)])
        await rig.service.start()
        let service = rig.service
        let card = MeetingActionsSettingsModel(
            settings: rig.settings, notesProvider: { nil }, modelFile: { _ in nil },
            writerChanged: { await service.writerChanged() })
        await card.refresh()
        let waiting = try await rig.meeting(provider: nil)
        service.notesStored(waiting, origin: .builtIn)
        await rig.settle()
        #expect(try rig.status(waiting) == .needsWriter)

        card.perform(.showClaudeConsent)
        card.perform(.back)
        card.perform(.showClaudeConsent)
        await card.refresh()
        await rig.settle()
        #expect(rig.detector.meetings.isEmpty, "nothing is sent before the click")

        card.perform(.showClaudeConsent)
        await card.perform(.useClaude)?.value
        await rig.settle()
        #expect(rig.detector.meetings == [waiting])

        await card.perform(.stopUsingClaude)?.value
        let later = try await rig.meeting(provider: nil)
        service.notesStored(later, origin: .builtIn)
        await rig.settle()
        #expect(rig.detector.meetings == [waiting], "nothing is sent after the choice is taken back")
        #expect(try rig.status(later) == .needsWriter)
    }

    @Test("Not now pauses the waiting meeting too: its tab is told the question was answered")
    func notNowReachesTheTab() async throws {
        let rig = try ActionsRig(settings: ["plugins.meetings.notesEnabled": .bool(true)])
        await rig.service.start()
        let service = rig.service
        let card = MeetingActionsSettingsModel(
            settings: rig.settings, notesProvider: { nil }, modelFile: { _ in nil },
            writerChanged: { await service.writerChanged() })
        await card.refresh()
        let waiting = try await rig.meeting(provider: nil)
        service.notesStored(waiting, origin: .builtIn)
        await rig.settle()
        let uuid = try rig.uuid(waiting)
        #expect(service.board.status(of: uuid) == .needsWriter(asked: false))

        await card.perform(.notNow)?.value
        #expect(service.board.status(of: uuid) == .needsWriter(asked: true))
        #expect(rig.detector.meetings.isEmpty)
    }

    @Test("Change and Back only open and close; download and own server do nothing")
    func nothingElseIsStored() async throws {
        let rig = try ActionsCardRig(downloaded: true)
        await rig.model.refresh()
        #expect(rig.model.perform(.change) == nil && rig.model.state.isChanging)
        #expect(rig.model.perform(.back) == nil && !rig.model.state.isChanging)
        for intent: MeetingActionsSettingsIntent in [
            .download, .cancelDownload, .showServerAddress, .useServer("http://127.0.0.1:11434"),
            .setInboxDays(1), .setUsesCalendar(true),
        ] {
            #expect(rig.model.perform(intent) == nil)
        }
        #expect(rig.stored.isEmpty && rig.told.get() == 0)
        #expect(rig.settings.actionsServerURL == nil)
    }

    @Test("switched off, the next meeting is not looked at; on again, the one after it is")
    func theSwitchWorksFromTheNextSearch() async throws {
        let rig = try ActionsRig()
        await rig.service.start()
        let service = rig.service
        let card = MeetingActionsSettingsModel(
            settings: rig.settings, notesProvider: { rig.settings.notesProviderSelection }, modelFile: { _ in nil },
            writerChanged: { await service.writerChanged() })
        await card.perform(.setFindsActions(false))?.value
        let first = try await rig.meeting()
        rig.notesStored(first)
        await rig.settle()
        #expect(rig.detector.meetings.isEmpty)
        #expect(try rig.status(first) == ActionsStatus.none)

        await card.perform(.setFindsActions(true))?.value
        let second = try await rig.meeting()
        rig.notesStored(second)
        await rig.settle()
        #expect(rig.detector.meetings == [second])
    }

    @Test("with the actions not released the plugin has no card; released, it has one")
    func theGate() throws {
        let closed = try MeetingsHarness()
        let without = MeetingsPlugin(
            context: closed.context, authorizer: FakeAuthorizer(.granted),
            adjustActionsDependencies: { $0.isReleased = false })
        #expect(without.actionsSettings == nil)

        let open = try MeetingsHarness(releasedFeatures: [MeetingsPlugin.actionsFeature])
        let with = MeetingsPlugin(context: open.context, authorizer: FakeAuthorizer(.granted))
        #expect(with.actionsSettings != nil)
    }

    @Test("a pane of a plugin that is off does not look for the model")
    func anInactivePaneLooksAtNothing() async throws {
        let pane = try SettingsRig()
        let rig = try ActionsCardRig()
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 800), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: MeetingsSettingsPane(model: pane.model, recorder: nil, isActive: false, actions: rig.model))
        window.show()
        defer { window.close() }
        for _ in 0..<50 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(rig.looks.get() == 0)
        #expect(rig.stored.isEmpty && rig.told.get() == 0)
    }
}
