import Testing

@testable import MeetingsPlugin

@Suite @MainActor struct MeetingActionsSettingsTests {
    @Test("a writer is needed only without the installed model and without a chosen writer")
    func needsWriter() {
        var state = MeetingActionsSettingsState()
        #expect(!state.needsWriter)
        for model in [MeetingActionsSettingsState.LocalModel.downloadable, .downloading(done: 1), .tooWeak] {
            state.localModel = model
            state.writer = nil
            #expect(state.needsWriter)
            state.writer = .claude
            #expect(!state.needsWriter)
            state.writer = .server("127.0.0.1:11434")
            #expect(!state.needsWriter)
        }
    }

    @Test("the defaults of the spec: on, 7 days, no calendar; 0 days means forever")
    func defaults() {
        let state = MeetingActionsSettingsState()
        #expect(state.findsActions && !state.usesCalendar && !state.saidNotNow)
        #expect(state.inboxDays == 7)
        #expect(MeetingActionsSettingsState.inboxChoices == [1, 7, 30, 0])
        #expect(MeetingActionsSection.daysTitle(0) == "Forever")
    }

    #if DEBUG
    @Test("the gallery has the states of the spec and the Ready pill")
    func scenes() {
        #expect(MeetingActionsSettingsGallery.scene.id == "settings.meetings.actions")
        #expect(
            MeetingActionsSettingsGallery.scene.states.map(\.id) == [
                "strong", "strongdl", "downloading", "weak", "paused", "choice-claude", "choice-server", "claude",
                "server",
            ])
        #expect(MeetingPillGallery.scene.id == "actions.pill")
        #expect(MeetingPillGallery.scene.states.map(\.id) == ["ready-1", "ready-3", "ready-5", "no-actions"])
    }
    #endif
}
