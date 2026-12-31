import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelUI
@testable import NotesPlugin

/// The empty places of the Notes section (spec `2026-12-23-settings-welcome`, "Empty places"): which figure stands
/// where, the two buttons drawn anew ("Record Meeting", "Clear") and Hum keeping out of the way. Views are drawn in a
/// window that is never ordered in; the recorder is a fake.
@MainActor
@Suite("Empty places", .timeLimit(.minutes(2))) struct EmptyPlacesTests {
    @MainActor private struct Rig {
        let meetings: ScriptedNoteSource
        let recorder = RecordingPanelTests.PanelRecorder()
        let actions = ScriptedActionSource()
        let model: NotesWorkspaceModel

        init(items: Int = 0, meetingsOn: Bool = true, hasRecorder: Bool = true) async {
            let notes = (0..<items).map { index in
                NoteSummary(
                    id: Fixtures.key("meetings", "m\(index)"), kind: .meeting, title: "Budget review",
                    startedAt: Fixtures.epoch.addingTimeInterval(-3600), state: .ready)
            }
            meetings = ScriptedNoteSource("meetings", items: notes)
            var environment = NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: SourceBox(meetingsOn ? [meetings] : [])), pasteboard: RecordingPasteboard())
            let (recorder, actions) = (recorder, actions)
            if hasRecorder { environment.liveRecorder = { recorder } }
            environment.actionSources = { [actions] }
            model = NotesWorkspaceModel(environment: environment)
            model.recording.isTyping = { false }
            model.recording.isOnScreen = { true }
            model.recording.announce = { _ in }
            await model.refresh()
            await model.setCollection(.meetings)
        }
    }

    private final class Pill {}

    // MARK: What stands where

    @Test func theEmptyMeetingsListPromisesActionsOnlyWhileTheyAreLookedFor() async {
        let rig = await Rig()
        await rig.model.actions.readNewMeetingSearch()
        let content = rig.model.emptyContent
        #expect(content.figure == .hum)
        #expect(content.message == "Your meetings will show up here")
        #expect(content.hint == "Record a conversation. Notes and actions follow a moment later.")
        #expect(content.action == .recordMeeting)
        rig.actions.looks = false
        await rig.model.actions.readNewMeetingSearch()
        #expect(rig.model.emptyContent.hint == "Record a conversation. Notes follow a moment later.")
    }

    /// The actions are on and nobody is chosen to find them: nothing is promised, also before the first read.
    @Test func actionsThatNobodyWillFindAreNotPromised() async {
        let rig = await Rig()
        #expect(rig.model.emptyContent.hint == "Record a conversation. Notes follow a moment later.")
        rig.actions.finds = false
        await rig.model.actions.readNewMeetingSearch()
        #expect(rig.actions.looksForActions)
        #expect(rig.model.emptyContent.hint == "Record a conversation. Notes follow a moment later.")
    }

    @Test func theHintFollowsAChangeOfWhoFindsActionsWhileTheSectionIsOpen() async {
        let rig = await Rig()
        let follow = Task { await rig.model.actions.followSearchNotice() }
        #expect(await waitForObserved("the promise") { rig.model.actions.findsNewMeetingActions })
        #expect(rig.model.emptyContent.hint == "Record a conversation. Notes and actions follow a moment later.")

        rig.actions.finds = false
        rig.actions.announce()
        #expect(await waitForObserved("the promise gone") { !rig.model.actions.findsNewMeetingActions })
        #expect(rig.model.emptyContent.hint == "Record a conversation. Notes follow a moment later.")
        follow.cancel()
        await follow.value
    }

    @Test func recordMeetingIsNotOfferedWhileSomethingRecords() async {
        let rig = await Rig()
        rig.model.recording.take(.starting)
        #expect(rig.model.emptyContent.action == nil)
        rig.model.recording.take(.idle)
        #expect(rig.model.emptyContent.action == .recordMeeting)
        for state in [VoiceRecordingState.starting, .recording, .saving] {
            rig.model.voiceState = state
            #expect(rig.model.emptyContent.action == nil, "\(state)")
        }
        rig.model.voiceState = .idle
        #expect(rig.model.emptyContent.action == .recordMeeting)
    }

    @Test func recordMeetingIsNotOfferedWhileMeetingsAreOff() async {
        let off = await Rig(meetingsOn: false, hasRecorder: false)
        #expect(off.model.emptyContent.action == .openSettings)
        #expect(off.model.emptyContent.figure == .none)
        let noRecorder = await Rig(hasRecorder: false)
        #expect(noRecorder.model.emptyContent.action == nil)
    }

    @Test func aFeatureThatIsOffHasNoFigureAndAProblemHasASymbol() {
        let dictations = ExplorerEmptyContent.library(
            collection: .dictations, meetingsOn: true, dictationOn: false, shortcut: nil)
        #expect(dictations.figure == .none)
        #expect(ExplorerEmptyContent.locked.figure == .symbol("exclamationmark.triangle"))
        // Recording off altogether is still "nothing yet".
        let all = ExplorerEmptyContent.library(collection: .all, meetingsOn: false, dictationOn: false, shortcut: nil)
        #expect(all.figure == .hum)
        for collection in NoteCollection.allCases {
            #expect(ExplorerEmptyContent.noResults(collection: collection).figure == .hum)
        }
        #expect(EmptyStateView(message: Text(verbatim: "x")).figure == .ring)
    }

    // MARK: The buttons

    @Test func recordMeetingStartsOneRecordingAndNeverStopsOne() async {
        let rig = await Rig()
        await rig.model.perform(.recordMeeting)
        await rig.model.recording.attempt?.value
        #expect(rig.recorder.starts == 1)
        #expect(rig.recorder.stops.isEmpty)
        // A second press once it records does nothing: the command would have stopped it.
        rig.model.recording.take(.starting)
        await rig.model.perform(.recordMeeting)
        await rig.model.recording.attempt?.value
        #expect(rig.recorder.starts == 1)
        #expect(rig.recorder.stops.isEmpty)
    }

    @Test func clearEmptiesTheFieldAndBringsTheListBack() async {
        let rig = await Rig(items: 1)
        rig.model.searchText = "invoice"
        await rig.model.runSearch()
        #expect(rig.model.screen == .noResults("invoice"))
        await rig.model.perform(.clearSearch)
        #expect(rig.model.searchText.isEmpty)
        #expect(rig.model.screen == .list)
        #expect(rig.model.rows.count == 1)
    }

    // MARK: Hum

    private func hums(in view: NSView) -> Int {
        (view is HumLayerView ? 1 : 0) + view.subviews.reduce(0) { $0 + hums(in: $1) }
    }

    /// The empty list as the window draws it, with the test's own stage.
    private func humCount(_ content: ExplorerEmptyContent, _ model: NotesWorkspaceModel, _ stage: HumStage) -> Int {
        let view = NSHostingView(
            rootView: HumStageScope(stage) {
                ExplorerEmptyView(content: content, model: model).frame(width: 300, height: 500)
            })
        // Never ordered in, so a test run shows nothing.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 500), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return withExtendedLifetime(window) { hums(in: view) }
    }

    @Test func theEmptyListHasOneHumAndNoneWhileAPillOrTheWelcomeWindowHasIt() async {
        let rig = await Rig()
        let content = rig.model.emptyContent
        let stage = HumStage()
        #expect(humCount(content, rig.model, stage) == 1)
        let pill = Pill()
        stage.pillAppeared(pill)
        #expect(humCount(content, rig.model, stage) == 0)
        stage.pillLeft(pill)
        stage.welcomeAppeared(pill)
        #expect(humCount(content, rig.model, stage) == 0)
    }

    @Test func noHumStandsBesideAProblem() async {
        let rig = await Rig()
        let stage = HumStage()
        #expect(humCount(.locked, rig.model, stage) == 0)
        rig.recorder.refusal = .lowDisk
        await rig.model.perform(.recordMeeting)
        await rig.model.recording.attempt?.value
        #expect(rig.model.recording.failure == .lowDisk)
        #expect(rig.model.showsProblem)
        #expect(humCount(rig.model.emptyContent, rig.model, stage) == 0)
    }

    @Test func thePlaceStaysWhenHumIsNotDrawn() {
        let view = EmptyStateView(figure: .hum, message: Text(verbatim: "Nothing yet"))
        let drawn = NSHostingView(rootView: view.frame(width: 250)).fittingSize
        let kept = NSHostingView(rootView: view.environment(\.lintelHumAllowed, false).frame(width: 250)).fittingSize
        #expect(drawn == kept)
        let without = EmptyStateView(figure: .none, message: Text(verbatim: "Nothing yet"))
        #expect(NSHostingView(rootView: without.frame(width: 250)).fittingSize.height < drawn.height - 80)
    }

    // MARK: Polish, narrow lists

    private static func polish(_ key: String) throws -> String {
        var root = URL(filePath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any]
        let unit = (localizations?["pl"] as? [String: Any])?["stringUnit"] as? [String: Any]
        return try #require(unit?["value"] as? String, "no Polish for \(key)")
    }

    private func width(_ view: some View) -> CGFloat { NSHostingView(rootView: view).fittingSize.width }

    @Test func theButtonsStayOnOneLineWhereTheyCan() throws {
        let narrowest = NotesPaneLayout.minimumWidth(.explorer, textScale: TextSize.extraLarge.scale)
        let room = narrowest - 2 * LintelSpacing.xxs
        for key in ["Clear", "Record Meeting"] {
            let title = try Self.polish(key)
            let button = Button(action: {}, label: { Text(verbatim: title) })
                .buttonStyle(LintelSecondaryButtonStyle()).lintelTextSize(.extraLarge)
            #expect(width(button) <= room, "\(title): \(width(button)) of \(room)")
        }
        // The long quiet one wraps at XL (design, 2026-12-28) and is on one line at Medium in the list as it opens.
        let title = try Self.polish("Search All Notes")
        let button = Button(action: {}, label: { Text(verbatim: title) })
            .buttonStyle(LintelPlainButtonStyle()).lintelCompactButtons().lintelTextSize(.medium)
        let list = NotesPaneLayout.defaultWidth(.explorer, textScale: 1) - 2 * LintelSpacing.xxs
        #expect(width(button) <= list, "\(title): \(width(button)) of \(list)")
    }
}
