import Foundation
import LintelAudio
import LintelKit
import LintelSpeech
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// What the privacy page says in its row "what can leave" for the notes provider (claim `privacy-meeting-provider`,
/// LIN-117), for the one change that `ProviderRewritePrivacyTests` only imitates: the user types their own name in
/// Settings ("Your name"). Here the change goes through `MeetingsSettingsModel.saveSelfName`, the call the field's
/// submit makes, over the same library, settings and notes service as a running job. The notes being written are
/// marked `stale`, the meeting is written once more with the new name in the transcript, to the same provider and
/// model as the first time, and only while that provider is still chosen. Fake process, fictional sentences, no
/// network.
@MainActor
@Suite struct ProviderSelfNamePrivacyTests {
    private nonisolated static let first = "zatwierdzamy ten budżet bez zmian."
    private nonisolated static let second = "wyślemy ofertę do klienta do piątku."

    /// A diarized meeting: the user's own speaker "Ja" on the microphone and one numbered speaker.
    private nonisolated static func seed(_ store: MeetingsStore) throws -> Int64 {
        let id = try store.insertMeeting(
            uuid: UUID().uuidString, startedAt: Date(timeIntervalSince1970: 1_700_000_000), speechModelID: "m",
            status: .ready)
        let ja = try store.insertSpeaker(meetingID: id, label: SpeakerLabels.me, isSelf: true, channel: .mic)
        let other = try store.insertSpeaker(meetingID: id, label: "Mówca 2", isSelf: false, channel: .system)
        try store.insertSegment(
            meetingID: id, channel: .mic, startMs: 5_000, endMs: 7_000, text: first, speakerID: ja)
        try store.insertSegment(
            meetingID: id, channel: .system, startMs: 21_000, endMs: 23_000, text: second, speakerID: other)
        try store.write { db in
            try db.execute(
                sql: "UPDATE meeting SET speaker_mode = ?, duration_ms = 40000 WHERE id = ?",
                arguments: [SpeakerMode.diarized.rawValue, id])
        }
        return id
    }

    /// The Settings model over the rig's own library, settings and service, with fakes for everything else.
    private static func settingsModel(_ rig: NotesServiceRig) throws -> MeetingsSettingsModel {
        let speechModels = try ModelRig(id: "rig-speech")
        let diarizationModels = try ModelRig(id: "rig-diarization")
        let llmModels = try ModelRig(id: "rig-llm")
        let usage = MeetingsModelUsage { _ in false }
        let settings = rig.settings
        let backend = FakeBackend()
        let tone = FakeTonePlayer()
        return MeetingsSettingsModel(
            settings: settings, library: rig.library,
            privacy: MeetingsPrivacyActions(
                library: rig.library, spool: SpoolStorage(pluginDirectory: rig.harness.pluginDirectory),
                activity: MeetingActivity(), changed: {}),
            speech: MeetingsModelCardModel(
                package: speechModels.package, manager: speechModels.manager, usage: usage,
                customFolder: { settings.speechModelFolder },
                setCustomFolder: { settings.setSpeechModelFolder($0) }, pickFolder: { nil }),
            diarization: MeetingsModelCardModel(
                package: diarizationModels.package, manager: diarizationModels.manager, usage: usage,
                customFolder: { settings.diarizationModelFolder },
                setCustomFolder: { settings.setDiarizationModelFolder($0) }, pickFolder: { nil }),
            systemAudioTest: SystemAudioTestModel(makeTest: {
                SystemAudioSelfTest(backend: backend, player: tone, settle: .zero, sleeper: { _ in })
            }),
            notes: NotesSettingsModel(
                settings: settings, service: rig.service, manager: llmModels.manager, lease: LLMLease()),
            provider: ProviderChoiceRig(settings: settings, service: rig.service).model,
            speechPackages: [speechModels.package], authorizer: FakeAuthorizer(.granted),
            listDevices: { [] }, openURL: { _ in })
    }

    private static func stdin(_ spec: ProviderProcessSpec) -> String { String(decoding: spec.stdin, as: UTF8.self) }

    @Test(arguments: [false, true])
    func theNameTypedInSettingsMarksTheNotesInProgressStaleAndWritesThemAgainToTheSameProvider(
        choiceRemovedMeanwhile: Bool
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
        let model = try Self.settingsModel(rig)
        await rig.start()
        let meeting = try await rig.perform { try Self.seed($0) }
        rig.library.meetingReady(meeting)
        #expect(await reached.wait("the first provider process"))
        #expect(try rig.record(meeting).status == .running, "the first request is out and the notes are in progress")

        // The user submits the field "Your name" while that request is out.
        #expect(model.saveSelfName("Tomasz"))
        #expect(model.selfNameError == nil)
        #expect(rig.settings.selfName == "Tomasz")
        #expect(try rig.record(meeting).status == .stale, "the notes in progress were marked stale at once")

        hold.clear()
        #expect(await rig.settle())

        if choiceRemovedMeanwhile {
            #expect(process.contentRuns == 1, "no second request once the provider is no longer chosen")
            #expect(try rig.record(meeting).provider == nil)
            #expect(!rig.llm.calls.isEmpty, "the rewrite is written on this Mac, by the built-in model")
        } else {
            #expect(process.contentRuns == 2, "the notes were stale, so the meeting is written once more")
            let (one, two) = try (#require(process.specs.first), #require(process.specs.last))
            #expect(one.executable == two.executable)
            #expect(one.arguments == two.arguments)
            #expect(two.arguments.contains("sonnet"))
            let (before, after) = (Self.stdin(one), Self.stdin(two))
            #expect(before.contains("[00:05] Ja: \(Self.first)"))
            #expect(!before.contains("Tomasz"))
            #expect(after.contains("[00:05] Tomasz: \(Self.first)"))
            #expect(after.contains("[00:21] Mówca 2: \(Self.second)"))
            let record = try rig.record(meeting)
            #expect(record.provider == "claude-code")
            #expect(record.providerModel == "sonnet")
            #expect(record.status != .stale)
            #expect(rig.llm.calls.isEmpty, "the built-in model was not used")
        }
    }
}
