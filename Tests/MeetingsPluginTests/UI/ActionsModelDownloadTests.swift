import CryptoKit
import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
import LintelTestSupport
import LintelUI
import Synchronization
import Testing

@testable import MeetingsPlugin

/// Writes half the bytes, waits for `release`, then writes the rest or fails. A cancelled wait ends the way a cancelled
/// transfer of `URLSession` does. No network.
final class PausingDownloader: FileDownloading {
    let bytes: Data
    let calls = Mutex(0)
    // The shared latch: unlike the recording tests' own one, its wait ends at a cancellation.
    let halfway = LintelTestSupport.Latch()
    let release = LintelTestSupport.Latch()
    let failure = Mutex<URLError.Code?>(nil)

    init(bytes: Data) { self.bytes = bytes }

    var callCount: Int { calls.withLock { $0 } }

    /// A made-up package of `bytes` under the actions model's id, in one file `weights.gguf`.
    static func package(for bytes: Data) -> ModelPackage {
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return ModelPackage(
            id: LLMModelCatalog.actionsModel.id, title: "Rig actions model", license: "MIT",
            attribution: "Made up for tests",
            sources: [
                ModelSource(
                    repository: "test/rig", revision: "rev", into: "",
                    files: [ModelFile(path: "weights.gguf", size: bytes.count, sha256: digest)])
            ])
    }

    func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Int) -> Void) async throws {
        calls.withLock { $0 += 1 }
        let half = bytes.count / 2
        let have = (try? Data(contentsOf: file).count) ?? 0
        if have < half {
            try bytes.prefix(half).write(to: file)
        }
        progress(max(have, half))
        halfway.open()
        let released = await release.wait()
        if !released || Task.isCancelled { throw URLError(.cancelled) }
        if let code = failure.withLock({ $0 }) { throw URLError(code) }
        try bytes.write(to: file)
        progress(bytes.count)
    }
}

/// The card of the running app with the download of a tiny made-up model under the actions model's id.
@MainActor
private struct DownloadRig {
    static let bytes = Data(repeating: 7, count: 4_000)

    let harness: MeetingsHarness
    let settings: MeetingsSettings
    let directory: TemporaryDirectory
    let downloader = PausingDownloader(bytes: DownloadRig.bytes)
    let free = Shared(Int.max)
    let told = Shared(0)
    let manager: ModelManager
    let model: MeetingActionsSettingsModel

    init(_ initial: [String: SettingValue] = [:], memory: UInt64 = 64 << 30, notes: NotesProviderSelection? = nil)
        throws
    {
        harness = try MeetingsHarness(settings: initial)
        let settings = MeetingsSettings(harness.context.settings, physicalMemory: memory)
        self.settings = settings
        directory = try TemporaryDirectory()
        let free = free
        let told = told
        manager = ModelManager(
            directory: directory.url.appending(path: "llm", directoryHint: .isDirectory), downloader: downloader,
            availableSpace: { _ in free.get() })
        model = MeetingActionsSettingsModel(
            settings: settings, notesProvider: { notes }, modelFile: { _ in nil },
            writerChanged: { told.update { $0 += 1 } }, assistantProblem: { nil }, takeStep: { _ in },
            download: ActionsModelDownload(manager: manager, model: Self.model))
    }

    /// A made-up model of `bytes` under the actions model's id.
    static var model: LLMModel {
        LLMModel(package: PausingDownloader.package(for: bytes), residentBytes: 1, minimumMemoryBytes: 48 << 30)
    }

    /// Clicks Download and lets it run to its end.
    func downloadToTheEnd() async {
        downloader.release.open()
        await model.perform(.download)?.value
    }

    var storedWriter: SettingValue? { harness.settings.value(forKey: ActionsCardRig.writerKey) }
}

@MainActor
@Suite("Meetings: the download of the actions model", .timeLimit(.minutes(10)))
struct ActionsModelDownloadTests {
    @Test("nothing is downloaded until the download button is clicked")
    func onlyTheClick() async throws {
        let rig = try DownloadRig()
        await rig.model.refresh()
        #expect(rig.model.state.offers == .download && rig.model.state.offersDownload)
        #expect(rig.model.state.localModel == .downloadable)
        #expect(rig.model.state.modelBytes == Int64(DownloadRig.bytes.count))
        for intent: MeetingActionsSettingsIntent in [
            .change, .showClaudeConsent, .back, .back, .setFindsActions(false), .setFindsActions(true), .notNow,
            .checkSpace,
        ] {
            await rig.model.perform(intent)?.value
        }
        await rig.model.refresh()
        #expect(rig.downloader.callCount == 0)
    }

    @Test("the download shows how far it is, installs, and This Mac finds the actions")
    func progressThenInstalled() async throws {
        let rig = try DownloadRig()
        await rig.model.refresh()
        let task = try #require(rig.model.perform(.download))
        #expect(rig.model.perform(.download) == nil, "a second click starts nothing")
        #expect(await rig.downloader.halfway.wait())
        let half = Int64(DownloadRig.bytes.count / 2)
        #expect(await waitForObserved("half way") { rig.model.state.localModel == .downloading(done: half) })
        #expect(rig.model.state.writer == nil)

        rig.downloader.release.open()
        await task.value
        #expect(rig.model.state.localModel == .installed && rig.model.state.writer == .thisMac)
        #expect(rig.model.state.downloadFailure == nil)
        // Told of the choice at the click and of the model once it is here.
        #expect(rig.told.get() == 2 && rig.storedWriter == .string("thisMac"))
    }

    @Test("with Claude finding the actions, the download changes nobody; Use This Mac does")
    func claudeStays() async throws {
        let rig = try DownloadRig([ActionsCardRig.writerKey: .string("claude")])
        await rig.model.refresh()
        await rig.downloadToTheEnd()
        #expect(rig.model.state.localModel == .installed && rig.model.state.writer == .claude)
        #expect(rig.storedWriter == .string("claude"))
        await rig.model.perform(.useThisMac)?.value
        #expect(rig.model.state.writer == .thisMac)
    }

    @Test("a download started under Change… ends with Use This Mac alone, without the choices")
    func startedAmongTheChoices() async throws {
        let rig = try DownloadRig([ActionsCardRig.writerKey: .string("claude")])
        await rig.model.refresh()
        await rig.model.perform(.change)?.value
        await rig.downloadToTheEnd()
        #expect(rig.model.state.localModel == .installed && rig.model.state.writer == .claude)
        #expect(buttonTitles(rig.model.state) == ["Use This Mac"])
    }

    @Test("Cancel keeps what arrived, says no failure, and the next click continues")
    func cancel() async throws {
        let rig = try DownloadRig()
        await rig.model.refresh()
        let task = try #require(rig.model.perform(.download))
        #expect(await rig.downloader.halfway.wait())
        rig.model.perform(.cancelDownload)
        await task.value
        #expect(rig.model.state.localModel == .downloadable && rig.model.state.downloadFailure == nil)
        #expect(rig.model.state.remainingBytes == Int64(DownloadRig.bytes.count / 2))
        // Told of the choice and of its end.
        #expect(rig.told.get() == 2 && rig.storedWriter == nil)

        await rig.downloadToTheEnd()
        #expect(rig.model.state.localModel == .installed && rig.downloader.callCount == 2)
    }

    @Test("a lost network is said, the actions go to nobody else, and Try Again continues")
    func networkFailure() async throws {
        let rig = try DownloadRig([ActionsCardRig.writerKey: .string("thisMac")])
        await rig.model.refresh()
        rig.downloader.failure.withLock { $0 = .networkConnectionLost }
        await rig.downloadToTheEnd()
        #expect(
            rig.model.state.downloadFailure
                == MeetingsModelMessages.message(for: URLError(.networkConnectionLost)))
        #expect(rig.model.state.localModel == .downloadable && rig.model.state.writer == nil)
        #expect(rig.storedWriter == .string("thisMac") && rig.told.get() == 0)

        rig.downloader.failure.withLock { $0 = nil }
        await rig.downloadToTheEnd()
        #expect(rig.model.state.downloadFailure == nil && rig.model.state.writer == .thisMac)
    }

    @Test("a failed download with Claude writing the notes leaves This Mac chosen, never Claude")
    func failureNeverGoesToClaude() async throws {
        let rig = try DownloadRig(
            [ActionsCardRig.writerKey: .string("thisMac")],
            notes: NotesProviderSelection(provider: .claudeCode, model: "claude-sonnet-5"))
        await rig.model.refresh()
        rig.downloader.failure.withLock { $0 = .notConnectedToInternet }
        await rig.downloadToTheEnd()
        #expect(rig.model.state.writer == nil && rig.storedWriter == .string("thisMac"))
    }

    @Test("a full disk has no download button until Check Again finds room")
    func noSpace() async throws {
        let rig = try DownloadRig()
        rig.free.update { $0 = 1_000 }
        await rig.model.refresh()
        let space = try #require(rig.model.state.spaceShortage)
        #expect(space.available == 1_000 && space.needed > DownloadRig.bytes.count)

        // The disk filled up between the look and the click: nothing is fetched.
        await rig.model.perform(.download)?.value
        #expect(rig.downloader.callCount == 0 && rig.model.state.downloadFailure != nil)

        rig.free.update { $0 = .max }
        await rig.model.perform(.checkSpace)?.value
        #expect(rig.model.state.spaceShortage == nil)
    }

    @Test("a Mac below the memory floor downloads nothing")
    func tooWeak() async throws {
        let rig = try DownloadRig(memory: 32 << 30)
        await rig.model.refresh()
        #expect(rig.model.state.localModel == .tooWeak && !rig.model.state.offersDownload)
        #expect(rig.model.state.memoryFloor >> 30 == 48)
        #expect(rig.model.perform(.download) == nil && rig.downloader.callCount == 0)
    }

    @Test("Settings opened again during the download shows it running, with Cancel, and starts nothing")
    func openedAgain() async throws {
        let rig = try DownloadRig([ActionsCardRig.writerKey: .string("claude")])
        await rig.model.refresh()
        await rig.model.perform(.change)?.value
        let task = try #require(rig.model.perform(.download))
        #expect(await rig.downloader.halfway.wait())

        await rig.model.refresh()
        let half = Int64(DownloadRig.bytes.count / 2)
        #expect(await waitForObserved("half way") { rig.model.state.localModel == .downloading(done: half) })
        #expect(!rig.model.state.isChanging)
        #expect(rig.model.perform(.download) == nil && rig.downloader.callCount == 1)

        rig.model.perform(.cancelDownload)
        await task.value
        #expect(rig.model.state.localModel == .downloadable && rig.model.state.remainingBytes == half)
    }

    @Test("turning Meetings off stops the download and keeps what arrived")
    func meetingsOff() async throws {
        let harness = try MeetingsHarness()
        let directory = try TemporaryDirectory()
        let downloader = PausingDownloader(bytes: DownloadRig.bytes)
        let manager = ModelManager(
            directory: directory.url.appending(path: "llm", directoryHint: .isDirectory), downloader: downloader,
            availableSpace: { _ in Int.max })
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: FakeAuthorizer(.granted), system: .quiet,
            adjustActionsDependencies: { $0.isReleased = true }, physicalMemory: 64 << 30,
            actionsDownload: ActionsModelDownload(manager: manager, model: DownloadRig.model))
        try await plugin.activate()
        let card = try #require(plugin.actionsSettings)
        await card.refresh()
        let task = try #require(card.perform(.download))
        #expect(await downloader.halfway.wait())

        await plugin.deactivate()
        await task.value
        #expect(card.state.localModel == .downloadable && card.state.downloadFailure == nil)
        #expect(card.state.remainingBytes == Int64(DownloadRig.bytes.count / 2))
        #expect(downloader.callCount == 1)
        #expect(await manager.location(of: DownloadRig.model.package).folder == nil)
    }

    @Test(
        "Download clicked on an older meeting's tab searches it once the model is here, not after Cancel",
        arguments: [false, true])
    func theTabsDownload(cancelled: Bool) async throws {
        let harness = try MeetingsHarness(settings: ["plugins.meetings.notesEnabled": .bool(true)])
        let directory = try TemporaryDirectory()
        let downloader = PausingDownloader(bytes: DownloadRig.bytes)
        let manager = ModelManager(
            directory: directory.url.appending(path: "llm", directoryHint: .isDirectory), downloader: downloader,
            availableSpace: { _ in Int.max })
        let here = Shared(false)
        let starts = Shared(0)
        let nothing = PipelineFixtures.answer([]).text
        let scripted = ScriptedLLM { _, _, _ in
            starts.update { $0 += 1 }
            return GenerationResult(text: nothing, stoppedByTokenLimit: false)
        }
        let runner = ProviderFixtures.runner(CountingProviderProcess(), gate: ProviderGate())
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: FakeAuthorizer(.granted), system: .quiet,
            adjustActionsDependencies: { dependencies in
                dependencies.isReleased = true
                dependencies.settings = MeetingsSettings(harness.context.settings, physicalMemory: 64 << 30)
                dependencies.modelFile = { _ in here.get() ? URL(filePath: "/invented/actions.gguf") : nil }
                var detector = ActionsDetector.Dependencies(
                    targets: { PipelineFixtures.targets }, runner: runner, modelFile: dependencies.modelFile)
                detector.lease = LLMLease()
                detector.makeRuntime = { scripted }
                dependencies.detector = ActionsDetector(detector)
            }, physicalMemory: 64 << 30,
            actionsDownload: ActionsModelDownload(manager: manager, model: DownloadRig.model))
        try await plugin.activate()
        let store = try #require(plugin.library.store)
        let ended = Date().addingTimeInterval(-72 * 3600)
        let id = try store.insertMeeting(uuid: "old", startedAt: ended, speechModelID: "m", status: .ready)
        for utterance in NotesFixtures.meeting() {
            try store.insertSegment(
                meetingID: id, channel: .system, startMs: utterance.startMs, endMs: utterance.startMs + 2_000,
                text: utterance.text)
        }
        _ = try store.beginNotes(id)
        try store.finishNotes(
            id, markdown: "Notes.", status: .ok, promptVersion: "p", model: "m", droppedCount: 0, generatedAt: ended)
        try store.write { db in
            try db.execute(
                sql: "UPDATE meeting SET actions_status = 'needsWriter', ended_at = ? WHERE id = ?",
                arguments: [ended.timeIntervalSince1970, id])
        }
        let note = NoteKey(pluginID: MeetingLibraryPresentation.pluginID, id: "old")

        await plugin.actionSource.downloadModel(for: note)
        #expect(await downloader.halfway.wait())
        #expect(starts.get() == 0)
        if cancelled {
            await plugin.actionSource.cancelModelDownload()
        } else {
            here.update { $0 = true }
            downloader.release.open()
            #expect(
                await pollUntil("the meeting searched") {
                    !plugin.actions.isBusy && (try? store.actionsStatus(of: id)) == .empty
                })
        }
        #expect(starts.get() == (cancelled ? 0 : 1))
        if cancelled {
            #expect(await plugin.actionSource.firstSearch(for: note) == nil)
            #expect(try store.actionsStatus(of: id) == .needsWriter)
        }
        await plugin.deactivate()
    }

    nonisolated static let claudeNotes = NotesProviderSelection(provider: .claudeCode, model: "claude-sonnet-5")

    /// Claude writes the notes under words that named the actions: it finds them with no choice of its own.
    nonisolated static let claudeByNotes: [String: SettingValue] = ProviderFixtures.chosen.merging(
        ["plugins.meetings.notesProviderCoversActions": .bool(true)]
    ) { _, new in new }

    @Test("Download with nobody finding the actions chooses This Mac at the click, before a byte is here")
    func theClickChooses() async throws {
        let rig = try DownloadRig()
        await rig.model.refresh()
        #expect(rig.storedWriter == nil)
        let task = try #require(rig.model.perform(.download))
        #expect(rig.storedWriter == .string("thisMac"))
        #expect(await rig.downloader.halfway.wait())
        #expect(rig.model.state.writer == nil, "nothing finds actions before the model is here")
        rig.downloader.release.open()
        await task.value
        #expect(rig.model.state.writer == .thisMac)
    }

    @Test(
        "with somebody finding the actions, Download chooses nobody, also when it fails",
        arguments: [
            (["plugins.meetings.actionsWriter": SettingValue.string("claude")], false),
            (ActionsModelDownloadTests.claudeByNotes, true),
            (
                [
                    "plugins.meetings.actionsWriter": .string("server"),
                    "plugins.meetings.actionsServerURL": .string("http://127.0.0.1:11434"),
                ], false
            ),
        ], [false, true])
    func somebodyFindsThem(finder: (settings: [String: SettingValue], byNotes: Bool), fails: Bool) async throws {
        let rig = try DownloadRig(finder.settings, notes: finder.byNotes ? Self.claudeNotes : nil)
        await rig.model.refresh()
        let before = rig.storedWriter
        let writer = rig.model.state.writer
        #expect(writer != nil && writer != .thisMac)
        if fails { rig.downloader.failure.withLock { $0 = .networkConnectionLost } }
        await rig.downloadToTheEnd()
        #expect(rig.storedWriter == before && rig.model.state.writer == writer)
    }

    @Test("a failed download, or one without room, takes the choice of its click back")
    func failureTakesItBack() async throws {
        let rig = try DownloadRig()
        await rig.model.refresh()
        rig.downloader.failure.withLock { $0 = .networkConnectionLost }
        await rig.downloadToTheEnd()
        #expect(rig.storedWriter == nil && rig.model.state.downloadFailure != nil)

        rig.free.update { $0 = 1_000 }
        await rig.model.refresh()
        // The click of a screen drawn while there was room.
        await rig.model.perform(.download)?.value
        #expect(rig.storedWriter == nil)
    }

    @Test("Cancel takes the choice back at once, before the transfer has ended")
    func cancelTakesItBack() async throws {
        let rig = try DownloadRig()
        await rig.model.refresh()
        let task = try #require(rig.model.perform(.download))
        #expect(await rig.downloader.halfway.wait())
        rig.model.cancelDownload()
        #expect(rig.storedWriter == nil)
        await task.value
        #expect(rig.storedWriter == nil)
    }

    nonisolated enum Meanwhile: CaseIterable {
        case claude, thisMac, notNow, erased
    }

    @Test(
        "what somebody chose while it ran stays when the download fails", arguments: Meanwhile.allCases, [false, true])
    func aLaterChoiceWins(meanwhile: Meanwhile, isCancelled: Bool) async throws {
        let rig = try DownloadRig()
        await rig.model.refresh()
        rig.downloader.failure.withLock { $0 = isCancelled ? nil : .networkConnectionLost }
        let task = try #require(rig.model.perform(.download))
        #expect(await rig.downloader.halfway.wait())
        switch meanwhile {
        case .claude: rig.settings.setActionsWriterChoice(.claude)
        // The same choice again is a choice of its own.
        case .thisMac: rig.settings.setActionsWriterChoice(.thisMac)
        case .notNow: rig.settings.declineActions()
        case .erased: rig.settings.clearActionsWriter()
        }
        let chosen = rig.storedWriter
        if isCancelled { rig.model.perform(.cancelDownload) }
        rig.downloader.release.open()
        await task.value
        #expect(rig.storedWriter == chosen)
        switch meanwhile {
        case .claude: #expect(chosen == .string("claude"))
        case .thisMac: #expect(chosen == .string("thisMac"))
        case .notNow, .erased: #expect(chosen == nil)
        }
    }

    @Test("after Not now during the download, the model that arrives finds nothing")
    func notNowDuringTheDownload() async throws {
        let rig = try DownloadRig()
        await rig.model.refresh()
        let task = try #require(rig.model.perform(.download))
        #expect(await rig.downloader.halfway.wait())
        await rig.model.perform(.notNow)?.value
        rig.downloader.release.open()
        await task.value
        #expect(rig.storedWriter == nil && rig.model.state.writer == nil)
        #expect(rig.model.state.localModel == .installed)
    }

    @Test("a choice of This Mac from before the click stays after a failed download")
    func chosenBefore() async throws {
        let rig = try DownloadRig([ActionsCardRig.writerKey: .string("thisMac")])
        await rig.model.refresh()
        let task = try #require(rig.model.perform(.download))
        #expect(await rig.downloader.halfway.wait())
        rig.model.cancelDownload()
        await task.value
        #expect(rig.storedWriter == .string("thisMac"))
    }

    /// Nobody finds the actions yet: the choice of Claude for the notes named none, and the news was never on screen.
    @Test("before the news about Claude was shown, Download chooses This Mac")
    func beforeTheNews() async throws {
        let rig = try DownloadRig(ProviderFixtures.chosen, notes: Self.claudeNotes)
        await rig.model.refresh()
        #expect(rig.model.state.startsWithTheNotice)
        await rig.downloadToTheEnd()
        #expect(rig.storedWriter == .string("thisMac") && rig.model.state.writer == .thisMac)
    }

    @Test(
        "the sentence under a ready model names who finds actions instead",
        arguments: [
            (MeetingActionsSettingsState.Writer.claude, "Claude"), (.claudeForNotes, "Claude"),
            (.server("127.0.0.1:11434"), "My server"),
        ])
    func namesTheOtherWriter(writer: MeetingActionsSettingsState.Writer, name: String) {
        var state = MeetingActionsSettingsState()
        state.writer = writer
        #expect(state.findsActionsInsteadOfThisMac == name)
    }

    @Test("no sentence when This Mac finds actions, nobody does, the model is not here or the switch is off")
    func noSentence() {
        var state = MeetingActionsSettingsState()
        #expect(state.writer == .thisMac && state.findsActionsInsteadOfThisMac == nil)
        state.writer = nil
        #expect(state.findsActionsInsteadOfThisMac == nil)
        state.writer = .claude
        for localModel: MeetingActionsSettingsState.LocalModel in [.downloadable, .downloading(done: 1), .tooWeak] {
            state.localModel = localModel
            #expect(state.findsActionsInsteadOfThisMac == nil)
        }
        state.localModel = .installed
        state.findsActions = false
        #expect(state.findsActionsInsteadOfThisMac == nil)
    }

    @Test("after the download the sentence stands until This Mac is chosen")
    func sentenceUntilTheClick() async throws {
        let rig = try DownloadRig([ActionsCardRig.writerKey: .string("claude")])
        await rig.model.refresh()
        #expect(rig.model.state.findsActionsInsteadOfThisMac == nil)
        await rig.downloadToTheEnd()
        #expect(rig.model.state.findsActionsInsteadOfThisMac == "Claude")
        // Also when Settings is opened again.
        await rig.model.refresh()
        #expect(rig.model.state.findsActionsInsteadOfThisMac == "Claude")
        await rig.model.perform(.useThisMac)?.value
        #expect(rig.model.state.findsActionsInsteadOfThisMac == nil)
    }
}
