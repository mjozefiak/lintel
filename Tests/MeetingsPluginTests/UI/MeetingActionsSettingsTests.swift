import Testing

@testable import MeetingsPlugin

@Suite @MainActor struct MeetingActionsSettingsTests {
    @Test("Change is offered only when it has something to offer")
    func offersAChange() {
        var state = MeetingActionsSettingsState()
        state.offers = []
        state.localModel = .downloadable
        state.writer = .claudeForNotes
        #expect(!state.offersAChange, "no model, no server: nothing else to choose")
        state.localModel = .installed
        #expect(!state.offersAChange, "Use This Mac alone, which stands under the sentence")
        state.writer = .claude
        #expect(!state.offersAChange, "the same with Claude chosen for the actions")
        state.offers = .server
        #expect(state.offersAChange, "Use My Server…")
        state.offers = []
        state.writer = .server("127.0.0.1:11434")
        #expect(state.offersAChange, "Use Claude…")
        state.writer = .thisMac
        #expect(state.offersAChange, "Use Claude…")
        state.localModel = .tooWeak
        state.writer = .claude
        #expect(state.offersAChange, "Stop Using Claude")
        state.writer = .claudeForNotes
        state.offers = .server
        #expect(state.offersAChange)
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
                "app-on", "app-tracker", "app-off", "app-only-claude", "app-offer", "app-model-ready",
                "app-model-chosen", "app-paused-can-run-the-model", "app-only-claude-notes-away",
                "app-claude-writes-notes-before-the-news", "app-paused", "app-consent",
                "app-consent-checking", "app-consent-missing",
                "app-consent-signed-out", "app-change", "app-server", "strong", "strongdl",
                "downloading", "weak", "paused", "choice-claude", "choice-claude-expanded",
                "choice-server", "claude",
                "server",
            ])
        #expect(MeetingPillGallery.scene.id == "actions.pill")
        #expect(MeetingPillGallery.scene.states.map(\.id) == ["ready-1", "ready-3", "ready-5", "no-actions"])
    }
    #endif
}
