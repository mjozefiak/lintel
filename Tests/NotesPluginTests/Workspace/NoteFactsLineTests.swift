import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// The line under a note's title, in the full window and in the preview.
@MainActor
struct NoteFactsLineTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let people = [
        NoteSpeaker(id: "1", name: "You", isSelf: true), NoteSpeaker(id: "2", name: "Marek Lis"),
        NoteSpeaker(id: "3", name: " "), NoteSpeaker(id: "4", name: "Sigrid Dahl"),
    ]

    private let model: NotesWorkspaceModel

    init() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([])), pasteboard: RecordingPasteboard())
        environment.calendar = calendar
        environment.locale = Locale(identifier: "en_US")
        let now = Self.now
        environment.now = { now }
        model = NotesWorkspaceModel(environment: environment)
    }

    private func summary(
        _ plugin: PluginID, kind: NoteKind, hoursAgo: Double = 0, durationMs: Int? = nil, app: String? = nil
    ) -> NoteSummary {
        NoteSummary(
            id: NoteKey(pluginID: plugin, id: "a"), kind: kind, title: "Orchard",
            startedAt: Self.now.addingTimeInterval(-hoursAgo * 3600), durationMs: durationMs, sourceApp: app,
            state: .ready)
    }

    private func parts(_ summary: NoteSummary, _ speakers: [NoteSpeaker] = []) -> [String] {
        NoteFactsLine.parts(model: model, summary: summary, speakers: speakers)
    }

    @Test("a meeting says when, its kind, how long and who, and leaves its app to Details")
    func meeting() {
        let summary = summary("meetings", kind: .meeting, durationMs: 2_520_000, app: "Zoom")
        let time = model.presentation.time(summary.startedAt)
        let length = model.presentation.duration(milliseconds: 2_520_000, kind: .meeting)
        #expect(parts(summary, Self.people) == ["Today, \(time)", "Meeting", length, "You, Marek Lis, Sigrid Dahl"])
    }

    @Test("a meeting without a length or people has no part for them")
    func meetingWithoutLengthOrPeople() {
        let summary = summary("meetings", kind: .meeting, hoursAgo: 24, durationMs: 0)
        let time = model.presentation.time(summary.startedAt)
        #expect(parts(summary) == ["Yesterday, \(time)", "Meeting"])
    }

    @Test("a dictation ends with the app it was dictated into")
    func dictation() {
        let summary = summary("dictation", kind: .dictation, hoursAgo: 240, durationMs: 18_000, app: "Mail")
        let length = model.presentation.duration(milliseconds: 18_000, kind: .dictation)
        #expect(
            parts(summary) == [model.presentation.dateTime(summary.startedAt), "Dictation", length, "Mail"])
    }

    @Test("a note you wrote says when and what it is")
    func manualNote() {
        let summary = summary("notes", kind: .manual)
        let time = model.presentation.time(summary.startedAt)
        #expect(parts(summary) == ["Today, \(time)", "Note"])
    }

    @Test("Hide content covers the people")
    func hiddenContent() {
        let summary = summary("meetings", kind: .meeting, durationMs: 60_000)
        model.hidesContent = true
        let hidden = parts(summary, Self.people)
        #expect(hidden.last == NotesWorkspaceModel.maskedTitle)
        #expect(!hidden.joined().contains("Marek"))
        #expect(!hidden.joined().contains("Sigrid"))
        #expect(hidden.count == 4)
    }
}
