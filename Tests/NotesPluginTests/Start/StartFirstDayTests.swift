import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// The voice notes recording as Start sees it: it counts starts and stops, can hold a start and says its state.
@MainActor
final class StartFakeVoice: VoiceRecording {
    private(set) var starts = 0
    private(set) var stops = 0
    /// Held until the test lets the start end.
    var gate: Gate?
    private var current = VoiceRecordingState.idle
    private var continuations: [AsyncStream<VoiceRecordingState>.Continuation] = []

    func states() -> AsyncStream<VoiceRecordingState> {
        let (stream, continuation) = AsyncStream.makeStream(of: VoiceRecordingState.self)
        continuation.yield(current)
        continuations.append(continuation)
        return stream
    }

    func start() async {
        starts += 1
        await gate?.pass()
        set(.recording)
    }

    func stop() async -> NoteKey? {
        stops += 1
        return nil
    }

    func set(_ new: VoiceRecordingState) {
        current = new
        for continuation in continuations { continuation.yield(new) }
    }
}

@MainActor
@Suite("Start: the first day", .serialized)
struct StartFirstDayTests {
    private static let voiceRow = "Record a voice note"

    /// A first day with voice notes on: nothing was ever recorded.
    private func firstDay(
        _ recorder: StartFakeVoice?, shortcut: KeyShortcut? = nil, voice: StartVoiceRecording
    ) async -> StartWindow {
        let model = StartFixtures.model([ScriptedNoteSource("voicenotes", items: [])])
        await model.load()
        #expect(model.isFirstDay)
        let workspace = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: model.environment.library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
                sourceSetChanges: { AsyncStream { $0.finish() } }))
        let host = StartHost(
            voiceNotesReleased: true, voiceRecorder: { recorder }, voiceShortcut: { shortcut })
        return StartWindow(
            StartView(
                model: model, workspace: workspace, recording: StartRecording(recorder: { nil }), host: host,
                voice: voice))
    }

    @Test func theVoiceRowStartsOnceAndNeverStops() async throws {
        let recorder = StartFakeVoice()
        let voice = StartVoiceRecording()
        let window = await firstDay(recorder, voice: voice)
        defer { window.close() }
        let row = try #require(window.button(containing: Self.voiceRow))
        row.press()
        row.press()
        await voice.attempt?.value
        #expect(recorder.starts == 1)
        #expect(recorder.stops == 0)
    }

    @Test func aPressWhileOneStartsDoesNothing() async {
        let recorder = StartFakeVoice()
        let gate = Gate()
        gate.hold()
        recorder.gate = gate
        let voice = StartVoiceRecording()
        voice.press(recorder)
        await gate.held.wait()
        #expect(voice.isBusy)
        let first = voice.attempt
        voice.press(recorder)
        gate.release()
        await first?.value
        await voice.attempt?.value
        #expect(recorder.starts == 1)
        #expect(recorder.stops == 0)
    }

    @Test func theVoiceRowShowsOnlyAShortcutThatIsSet() async {
        let shortcut = KeyShortcut(key: "v", modifiers: [.command, .option])
        let bound = await firstDay(StartFakeVoice(), shortcut: shortcut, voice: StartVoiceRecording())
        #expect(bound.texts.contains(NotesWorkspaceModel.display(shortcut)))
        bound.close()

        let unbound = await firstDay(StartFakeVoice(), voice: StartVoiceRecording())
        defer { unbound.close() }
        #expect(unbound.texts.contains(Self.voiceRow))
        #expect(!unbound.texts.contains("⌘"))
    }

    @Test func withoutARecorderTheVoiceRowIsText() async {
        let window = await firstDay(nil, voice: StartVoiceRecording())
        defer { window.close() }
        #expect(window.texts.contains(Self.voiceRow))
        #expect(window.button(containing: Self.voiceRow) == nil)
    }

    /// What holds the microphone is said in the words of the Record button of the Notes list.
    @Test func aHeldMicrophoneTurnsTheRowOffAndSaysWhy() async {
        let recorder = StartFakeVoice()
        recorder.set(.busy(.meeting))
        let voice = StartVoiceRecording()
        let following = Task { await voice.follow(recorder) }
        defer { following.cancel() }
        #expect(await waitForObserved("the microphone's holder") { voice.isBusy })
        #expect(voice.busySentence == VoiceRecordButton.title(.busy(.meeting)))
        voice.press(recorder)
        await voice.attempt?.value
        #expect(recorder.starts == 0)

        let window = await firstDay(recorder, voice: voice)
        defer { window.close() }
        #expect(window.texts.contains("A meeting is being recorded"))

        recorder.set(.idle)
        #expect(await waitForObserved("the row comes back") { !voice.isBusy })
        #expect(voice.busySentence == nil)
    }

    @Test func thePluginHandsTheRowTheRecorderAndShortcutOfTheContext() {
        let recorder = StartFakeVoice()
        let shortcut = KeyShortcut(key: "v", modifiers: [.command, .option])
        let host = NotesPlugin(
            context: makeStartContext(shortcuts: ["voicenotes.record": shortcut], voiceRecorder: { recorder })
        ).startHost
        #expect(host.voiceRecorder() as? StartFakeVoice === recorder)
        #expect(host.voiceShortcut() == shortcut)

        let bare = NotesPlugin(context: makeStartContext()).startHost
        #expect(bare.voiceRecorder() == nil)
        #expect(bare.voiceShortcut() == nil)
    }

    @Test func oneRowPerFeatureThatIsOn() {
        func rows(dictation: Bool, meetings: Bool, voice: Bool, released: Bool) -> [StartContent.FirstDayFeature] {
            StartContent.firstDayFeatures(
                dictationOn: dictation, meetingsOn: meetings, voiceNotesOn: voice, voiceNotesReleased: released)
        }
        #expect(
            rows(dictation: true, meetings: true, voice: true, released: true) == [.dictation, .meeting, .voiceNote])
        #expect(rows(dictation: true, meetings: false, voice: false, released: true) == [.dictation])
        #expect(rows(dictation: false, meetings: true, voice: false, released: false) == [.meeting])
        // Voice notes need their release flag too.
        #expect(rows(dictation: true, meetings: true, voice: true, released: false) == [.dictation, .meeting])
        #expect(rows(dictation: false, meetings: false, voice: false, released: false).isEmpty)
    }

    @Test func theUsersOwnShortcutIsShown() throws {
        let dictation = KeyShortcut(key: "d", modifiers: [.command, .option])
        let meeting = KeyShortcut(key: "j", modifiers: [.control, .shift])
        let record = CommandInfo(
            title: LocalizedStringResource("Record Meeting / Stop Recording"), shortcut: meeting, run: {})
        let other = CommandInfo(title: LocalizedStringResource("Open Settings"), run: {})
        let plugin = NotesPlugin(
            context: makeStartContext(commands: [other, record], shortcuts: ["dictation.record": dictation]))
        let host = plugin.startHost
        #expect(host.dictationShortcut() == dictation)
        #expect(host.meetingCommand()?.shortcut == meeting)

        // A shortcut that is not set stays unset: no default stands in for it.
        let bare = NotesPlugin(context: makeStartContext()).startHost
        #expect(bare.dictationShortcut() == nil)
        #expect(bare.meetingCommand() == nil)
        #expect(!bare.voiceNotesReleased)
    }
}
