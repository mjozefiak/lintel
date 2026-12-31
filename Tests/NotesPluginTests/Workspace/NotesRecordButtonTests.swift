import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// A voice recording that says what the test sets, and records what was asked of it.
@MainActor
private final class ScriptedVoiceRecording: VoiceRecording {
    var state = VoiceRecordingState.idle
    var saved: NoteKey?
    private(set) var starts = 0
    private(set) var stops = 0

    func states() -> AsyncStream<VoiceRecordingState> {
        let state = state
        return AsyncStream {
            $0.yield(state)
            $0.finish()
        }
    }
    func start() async { starts += 1 }
    func stop() async -> NoteKey? {
        stops += 1
        return saved
    }
}

@MainActor
@Suite("Voice notes: the Record button", .timeLimit(.minutes(2)))
struct NotesRecordButtonTests {
    private static let key = Fixtures.key("voicenotes", "v1")
    private static let other = Fixtures.key("meetings", "m1")

    private func rig(recorder: ScriptedVoiceRecording?) async -> NotesWorkspaceModel {
        let voice = ScriptedNoteSource(
            "voicenotes",
            items: [NoteSummary(id: Self.key, kind: .voice, startedAt: Fixtures.epoch.addingTimeInterval(-7200))])
        let meetings = ScriptedNoteSource("meetings", items: [Fixtures.summary("meetings", "m1", secondsAgo: 100)])
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([meetings, voice]), store: FakeOverlayStore()),
            pasteboard: RecordingPasteboard(), now: { Fixtures.epoch })
        environment.voiceRecorder = { recorder }
        let model = NotesWorkspaceModel(environment: environment)
        await model.refresh()
        model.select(row: .live(Self.other))
        return model
    }

    /// The state as the header reads it: the scripted stream says it once and stays.
    private func shows(_ model: NotesWorkspaceModel, _ state: VoiceRecordingState) {
        model.voiceState = state
    }

    @Test func theButtonStandsInAllNotesAndVoiceNotesOnly() async {
        let model = await rig(recorder: ScriptedVoiceRecording())
        shows(model, .idle)
        #expect(model.recordButton == .idle)
        for collection in [NoteCollection.meetings, .dictations] {
            await model.showCollectionFromSidebar(collection)
            #expect(model.recordButton == nil)
        }
        await model.showCollectionFromSidebar(.voice)
        #expect(model.recordButton == .idle)
    }

    @Test func withoutARecorderThereIsNoButton() async {
        let model = await rig(recorder: nil)
        await model.followVoiceRecording()
        #expect(model.recordButton == nil)
    }

    @Test func aPressStartsAndTheNextOneEndsAndShowsTheNote() async {
        let recorder = ScriptedVoiceRecording()
        recorder.saved = Self.key
        let model = await rig(recorder: recorder)

        shows(model, .idle)
        await model.pressRecord()
        #expect(recorder.starts == 1 && recorder.stops == 0)
        #expect(model.explorer.selection == .live(Self.other))

        shows(model, .recording)
        await model.pressRecord()
        #expect(recorder.stops == 1)
        #expect(model.explorer.selection == .live(Self.key))
        #expect(model.openedID == nil)
    }

    /// A recording ended by the shortcut changes only what the button shows.
    @Test func aRecordingEndedElsewhereLeavesTheSelection() async {
        let recorder = ScriptedVoiceRecording()
        recorder.saved = Self.key
        let model = await rig(recorder: recorder)

        shows(model, .recording)
        shows(model, .idle)

        #expect(model.explorer.selection == .live(Self.other))
    }

    @Test(arguments: [
        VoiceRecordingState.starting, .saving, .busy(.meeting), .busy(.dictation),
    ])
    func aButtonThatCannotActAsksNothing(state: VoiceRecordingState) async {
        let recorder = ScriptedVoiceRecording()
        let model = await rig(recorder: recorder)
        shows(model, state)

        await model.pressRecord()

        #expect(recorder.starts == 0 && recorder.stops == 0)
        #expect(!VoiceRecordButton.isEnabled(state))
    }

    @Test func theButtonSaysWhoElseIsRecording() {
        #expect(VoiceRecordButton.title(.busy(.meeting)) == "A meeting is being recorded")
        #expect(VoiceRecordButton.title(.busy(.dictation)) == "Dictation is on")
        #expect(VoiceRecordButton.title(.idle) == "Record")
        #expect(VoiceRecordButton.title(.recording) == "Stop")
    }
}
