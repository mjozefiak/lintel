import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import LintelUI
@testable import MeetingsPlugin

/// The suggestion as a pill with Hum (LIN-145, step 3): what it shows, what its buttons do, where it stands and that
/// it is the one pill with Hum. No panel is built and nothing is put on screen.
@MainActor
@Suite struct SuggestionPillTests {
    private static let meeting = SuggestionPrompt.meeting(bundleID: "us.zoom.xos", appName: "Zoom")
    private static let end = SuggestionPrompt.endRecording(appName: "Zoom")
    private static let longName = "Microsoft Teams (work or school)"

    private final class Actions {
        var all: [SuggestionAction] = []
    }

    private func buttonIDs(_ content: PillContent) -> [String] {
        var ids = [content.action?.id].compactMap { $0 }
        ids += content.hoverActions.map(\.id)
        ids += [content.stop?.id, content.close?.id].compactMap { $0 }
        return ids
    }

    // MARK: What it shows

    @Test func theMeetingPillHasRecordTheLinkAndTheClose() {
        let content = Self.meeting.pill
        #expect(content.glyph == .person)
        #expect(content.text == "Meeting in Zoom")
        #expect(content.truncation == .tail)
        #expect(content.action == PillAction(id: "record", title: "Record", style: .primary))
        #expect(content.hoverActions.map(\.id) == ["muteApp"])
        #expect(content.hoverActions.first?.title == "Don't ask again")
        #expect(content.hoverActions.first?.accessibilityName == "Don't ask again for Zoom")
        #expect(content.hoverActions.first?.style == .link)
        #expect(content.close == PillClose(id: "notNow", accessibilityName: "Not now"))
        #expect(content.stop == nil)
    }

    @Test func theEndPillHasEndAndKeep() {
        let content = Self.end.pill
        #expect(content.glyph == .live(dot: true))
        #expect(content.text == "End the recording?")
        #expect(content.action == PillAction(id: "endRecording", title: "End", style: .primary))
        #expect(content.hoverActions.isEmpty)
        // The ✕ answers "keep recording": closing the question never ends a recording.
        #expect(content.close == PillClose(id: "keepRecording", accessibilityName: "Keep recording"))
        #expect(content.stop == nil)
    }

    @Test func theFullAppNameIsInTheLabel() {
        let content = SuggestionPrompt.meeting(bundleID: "com.microsoft.teams2", appName: Self.longName).pill
        #expect(content.text?.contains(Self.longName) == true)
        #expect(content.accessibilityLabel == "Meeting in \(Self.longName)")
        #expect(content.hoverActions.first?.accessibilityName == "Don't ask again for \(Self.longName)")
    }

    // MARK: Buttons

    @Test func everyButtonOfThePillPerformsItsAction() {
        for prompt in [Self.meeting, Self.end] {
            let actions = Actions()
            let model = SuggestionHUDModel(stage: HumStage())
            model.onAction = { actions.all.append($0) }
            model.show(prompt)
            let ids = buttonIDs(prompt.pill)
            for id in ids { model.perform(id) }
            #expect(actions.all.map(\.rawValue) == ids)
            #expect(Set(actions.all.map(\.rawValue)) == Set(prompt.actions.map(\.rawValue)))
        }
    }

    @Test func aButtonOfAnotherQuestionDoesNothing() {
        let actions = Actions()
        let model = SuggestionHUDModel(stage: HumStage())
        model.onAction = { actions.all.append($0) }
        model.show(Self.meeting)
        model.perform("endRecording")
        model.perform("nothing")
        #expect(actions.all.isEmpty)
    }

    // MARK: Where it stands

    private let visibleFrame = CGRect(x: 100, y: 40, width: 1440, height: 875)

    /// The pill's own rectangle: it is centred in the transparent panel.
    private func pill(_ model: SuggestionHUDModel, _ size: TextSize) -> CGRect {
        let origin = model.origin(visibleFrame: visibleFrame, textSize: size)
        let height = PillMetrics.height(size)
        return CGRect(
            x: origin.x, y: origin.y + (PillMetrics.panelSize.height - height) / 2,
            width: PillMetrics.panelSize.width, height: height)
    }

    @Test func thePillsTopEdgeIsEightPointsBelowTheMenuBar() {
        let model = SuggestionHUDModel(stage: HumStage())
        model.show(Self.meeting)
        for size in TextSize.allCases {
            #expect(pill(model, size).maxY == visibleFrame.maxY - 8, "\(size)")
            #expect(pill(model, size).midX == visibleFrame.midX, "\(size)")
        }
        // The suggestion keeps its place while something is recorded; only the question moves.
        model.meetingPillHeight = 44
        #expect(pill(model, .medium).maxY == visibleFrame.maxY - 8)
    }

    @Test func theEndQuestionIsNeverCoveredByTheMeetingPill() {
        let model = SuggestionHUDModel(stage: HumStage())
        model.show(Self.end)
        #expect(pill(model, .medium).maxY == visibleFrame.maxY - 8, "without a meeting pill: the usual place")
        for height in TextSize.allCases.map(PillMetrics.height) {
            model.meetingPillHeight = height
            // The meeting pill stands 8 pt under the menu bar.
            let meetingBottom = visibleFrame.maxY - 8 - height
            for size in TextSize.allCases {
                #expect(pill(model, size).maxY == meetingBottom - 8, "\(size), \(height)")
            }
        }
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOf: TestPaths.meetingsSources.appending(path: path), encoding: .utf8)
    }

    @Test func onlyAStateThatStaysCountsAsTheMeetingPill() {
        let recording = MeetingHUDState.recording(.init(elapsedSeconds: 5, micLevel: 0, systemLevel: 0))
        let height = PillMetrics.height(AppTextSize.current())
        #expect(SuggestionPlacement.meetingPillHeight(recording) == height)
        #expect(SuggestionPlacement.meetingPillHeight(.finishing) == height)
        #expect(SuggestionPlacement.meetingPillHeight(nil) == nil)
        #expect(SuggestionPlacement.meetingPillHeight(.saved) == nil)
        #expect(SuggestionPlacement.meetingPillHeight(.problem(.failed)) == nil)
    }

    @Test func theMeetingPillOfTheRecordingReachesTheSuggestion() async throws {
        let harness = try MeetingsHarness()
        let plugin = MeetingsPlugin(context: harness.context)
        let clock = ManualClock()
        plugin.adjustControllerDependencies = { dependencies in
            dependencies.authorizer = FakeAuthorizer(.granted)
            dependencies.speechModel = { .ready(modelID: "parakeet-ultra", folder: URL(filePath: "/tmp/lintel-model")) }
            dependencies.makeSession = { _ in ScriptedSession(ScriptedSession.Behaviour()) }
            dependencies.clock = clock
            dependencies.shutdownTimeout = .seconds(5)
            dependencies.stateChanged = { ChangeSignal.shared.fire() }
        }
        try await plugin.activate()
        let presenter = try #require(plugin.suggestionHUD as? RecordingSuggestionPresenter)
        plugin.controller?.toggle()
        await eventually("the question knows the meeting pill") { (presenter.meetingPillHeights.last ?? nil) != nil }
        await plugin.deactivate()
        await eventually("and that it is gone") { presenter.meetingPillHeights.last == .some(nil) }
    }

    // MARK: Hum and hover

    @Test func theEndQuestionAndAMeetingPillLeaveOneHum() {
        let stage = HumStage()
        // Stands for the meeting pill: whatever appeared before the question.
        let meetingPill = NSObject()
        stage.pillAppeared(meetingPill)
        let model = SuggestionHUDModel(stage: stage)
        model.show(Self.end)
        #expect(stage.allowsHum(ObjectIdentifier(model)))
        #expect(!stage.allowsHum(ObjectIdentifier(meetingPill)))
        model.hide()
        #expect(stage.allowsHum(ObjectIdentifier(meetingPill)))
        stage.pillLeft(meetingPill)
        #expect(stage.windowsMayDrawHum, "the suggestion's report left with its panel")
    }

    @Test func thePanelReportsThroughItsModel() throws {
        let panel = try source("Suggestions/SuggestionHUD.swift")
        #expect(panel.contains("model.show(prompt)"))
        #expect(panel.contains("model.hide()"))
        #expect(panel.contains("HumPillScope(model.stage, pill: model)"))
    }

    @Test func aNewPromptCollapsesTheHover() {
        let model = SuggestionHUDModel(stage: HumStage())
        model.show(Self.meeting)
        let first = model.presentation
        model.hover.settle(expanded: true)
        model.show(Self.meeting)
        #expect(model.hover.isExpanded, "the same question again changes nothing")
        model.show(.meeting(bundleID: "com.google.Chrome", appName: "Google Chrome"))
        #expect(!model.hover.isExpanded)
        #expect(model.presentation == first)
        model.hover.settle(expanded: true)
        model.hide()
        model.show(Self.meeting)
        #expect(!model.hover.isExpanded)
        #expect(model.presentation != first, "a pill that appears again is a new one")
    }
}
