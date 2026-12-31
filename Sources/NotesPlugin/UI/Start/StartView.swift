import LintelKit
import LintelUI
import SwiftUI

/// What Start asks of the host, so the views know no `PluginContext`.
struct StartHost {
    /// Shows a note in the Notes section; `false` leaves Start as it is.
    var openNote: @MainActor (NoteKey) -> Bool = { _ in false }
    /// Hands a route to the workspace sections; `false` when none took it.
    var openRoute: @MainActor (WorkspaceRoute) -> Bool = { _ in false }
    /// The meetings plugin's record command, while it is on: Start reads only its shortcut from it.
    var meetingCommand: @MainActor () -> CommandInfo? = { nil }
    var dictationShortcut: @MainActor () -> KeyShortcut? = { nil }
    var openSettings: @MainActor () -> Void = {}
    var voiceNotesReleased = false
    /// The voice notes plugin's recording, while it is on: the first day's row starts it.
    var voiceRecorder: @MainActor () -> (any VoiceRecording)? = { nil }
    var voiceShortcut: @MainActor () -> KeyShortcut? = { nil }
    /// The bar of the dictation numbers the pointer starts on: the design gallery draws a pointed one.
    var pointedDay: Int?
    #if DEBUG
    /// Something on the screen is invented (a QA or gallery source): Start says so (`StartSampleDataLabel`).
    var showsSampleData = false
    #endif
    /// Start reads only while its window is on screen. The design gallery and the pane tests, which draw in a
    /// window that is never shown, say no.
    var waitsForWindow = true
}

/// The Start section of the main window (spec `2026-12-23-start-screen`): how many actions wait or today's date, the
/// meetings recorded today, the waiting actions, the last notes and, at the bottom, the dictation numbers; on the
/// first day, where to begin. Hide
/// content, the command palette and the sidebar's numbers are the Notes section's own, so they work the same here.
struct StartView: View {
    let model: StartModel
    let workspace: NotesWorkspaceModel
    let recording: StartRecording
    let host: StartHost
    /// A test and the design gallery hand their own model of the voice note row.
    var voice: StartVoiceRecording?
    @State private var ownVoice = StartVoiceRecording()
    private var voiceModel: StartVoiceRecording { voice ?? ownVoice }

    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.lintelTitleBarOverlap) private var titleBarOverlap
    /// The section's measured width (unbounded until the first measure).
    @State private var sectionWidth: CGFloat = .infinity
    /// The height the page can fill, so the dictation numbers stand at the bottom of a short page.
    @State private var viewportHeight: CGFloat = 0
    /// Whether the window is on screen (`StartWindowReader`): while it is not, no clock runs and nothing is read.
    @State private var isOnScreen = false

    private var runs: Bool { isOnScreen || !host.waitsForWindow }

    private var isNarrow: Bool {
        StartContent.isNarrow(sectionWidth: sectionWidth, textScale: textSize.scale)
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(workspace.startStrips) { strip in
                NoteStripView(strip: strip, model: workspace).environment(\.notesCompact, isNarrow)
            }
            ScrollView {
                VStack(spacing: 0) {
                    page
                        .frame(maxWidth: 908, alignment: .leading)
                        .padding(.horizontal, isNarrow ? LintelSpacing.l : 36)
                        .padding(.top, model.isFirstDay ? 56 : 26)
                        .padding(.bottom, 20)
                        .frame(maxWidth: .infinity)
                    Spacer(minLength: 0)
                    numbersRow
                }
                .frame(minHeight: viewportHeight, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                viewportHeight = $0
            }
            #if DEBUG
            .overlay(alignment: .topTrailing) {
                if host.showsSampleData {
                    StartSampleDataLabel().padding(LintelSpacing.m)
                }
            }
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LintelBrand.windowBackground)
        // The page scrolls from its top and its rows have fills: all of it stays below the title bar.
        .padding(.top, titleBarOverlap)
        .overlay {
            if workspace.palette != nil { NoteCommandPalette(model: workspace) }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            sectionWidth = $0
        }
        .onAppear { workspace.onPaletteNote = { _ = host.openNote($0.key) } }
        // A window that is only ordered out calls no `onDisappear`, and Start is left all the same.
        .onChange(of: isOnScreen) { _, shows in
            if !shows { model.leave() }
        }
        .onDisappear {
            model.leave()
            workspace.onPaletteNote = nil
            workspace.hidePalette()
            recording.dismissFailure()
            if workspace.feedback == .createFailed { workspace.dismissFeedback() }
        }
        .background(StartWindowReader { isOnScreen = $0 })
        .task(id: workspace.feedbackSerial) {
            guard workspace.feedback == .createFailed else { return }
            AccessibilityNotification.Announcement(NoteFullWindowBar.text(.createFailed)).post()
        }
        .task(id: runs) { if runs { await model.run() } }
        .task(id: runs) { if runs { await workspace.runCounts() } }
        .task(id: runs) { if runs { await workspace.actions.followSearchNotice() } }
        .task(id: runs) { if runs { await recording.follow { await model.load() } } }
        .task(id: followsVoice) { if followsVoice { await voiceModel.follow(host.voiceRecorder()) } }
    }

    /// The voice recording is followed only while its row is there.
    private var followsVoice: Bool {
        runs && model.isFirstDay && model.voiceNotesOn && host.voiceNotesReleased
    }

    @ViewBuilder private var page: some View {
        if model.isFirstDay {
            StartFirstDay(
                features: StartContent.firstDayFeatures(
                    dictationOn: model.dictationOn, meetingsOn: model.meetingsOn, voiceNotesOn: model.voiceNotesOn,
                    voiceNotesReleased: host.voiceNotesReleased),
                isNarrow: isNarrow, dictationShortcut: host.dictationShortcut(),
                meetingCommand: host.meetingCommand(), recording: recording, openSettings: { host.openSettings() },
                voice: voiceModel, voiceRecorder: host.voiceRecorder(), voiceShortcut: host.voiceShortcut())
        } else {
            VStack(alignment: .leading, spacing: 20 * textSize.scale) {
                heading
                dayLine
                columns
            }
        }
    }

    /// The column of waiting actions is there with a source of actions. While none is looked for and none waits there
    /// is nothing to say in it.
    private var showsActions: Bool {
        switch model.actions {
        case .loading: model.hasActionSources
        case .failed: true
        case .ready(let waiting):
            waiting.map { $0.looks || $0.total > 0 || model.filtered != nil || !model.listedActions.isEmpty } ?? false
        }
    }

    /// The waiting actions on the left of the last notes, or over them where the two do not fit (mockup `.two`).
    @ViewBuilder private var columns: some View {
        if !showsActions {
            lastNotes
        } else if sectionWidth < 800 * textSize.scale {
            VStack(alignment: .leading, spacing: 20 * textSize.scale) {
                waitingActions
                lastNotes
            }
        } else {
            let width = min(908, sectionWidth - 72)
            HStack(alignment: .top, spacing: LintelSpacing.xxl) {
                waitingActions
                    .frame(width: (width - LintelSpacing.xxl) * 1.35 / 2.35, alignment: .leading)
                lastNotes
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var waitingActions: some View {
        StartActionsView(
            block: model.actions, items: model.listedActions, filtered: model.filtered,
            isNarrow: isNarrow, presentation: { model.presentation(of: $0) }, shown: { workspace.shown($0) },
            way: { model.way(of: $0, hidesContent: workspace.hidesContent) },
            addressNote: { model.addressNote(of: $0, hidesContent: workspace.hidesContent) },
            open: { StartActions.open($0, route: host.openRoute, note: host.openNote) },
            openDraft: { model.openDraft($0) },
            showAll: { model.showAllActions() },
            openInbox: model.offersInbox ? { _ = host.openRoute(.showActions(nil)) } : nil,
            retry: { Task { await model.retry(.actions) } })
    }

    /// Nothing is drawn when every note has a waiting action: they are not missing, they are beside.
    @ViewBuilder private var lastNotes: some View {
        if !(model.recentLeftOut && model.recent == .ready([])) {
            StartRecentNotes(
                block: model.recent, now: model.now, presentation: model.presentation,
                shown: { workspace.shown($0) }, open: { _ = host.openNote($0) },
                retry: { Task { await model.retry(.recent) } })
        }
    }

    /// Hum beside the heading (mockup `.hi`); in a narrow window over it, so the words keep the width. Hum says done
    /// only when the heading says that all is reviewed.
    private var heading: some View {
        let layout =
            isNarrow
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: LintelSpacing.s))
            : AnyLayout(HStackLayout(spacing: 18))
        return layout {
            HumView(model.isAllReviewed ? .done(showsCheck: true) : .idle, size: 84)
            VStack(alignment: .leading, spacing: LintelSpacing.xxs) {
                Text(verbatim: model.heading)
                    .font(textSize.lintelFont(.screenTitle))
                    .foregroundStyle(LintelBrand.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let date = model.subheading {
                    Text(verbatim: date)
                        .font(textSize.lintelFont(.noteBody))
                        .foregroundStyle(LintelBrand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The row across the bottom (mockup `.sea`). There is none without numbers: while they are read, with Dictation
    /// or counting off, with no day at all, and on the first day.
    @ViewBuilder private var numbersRow: some View {
        if model.numbers.isFailed || model.numbers.value.flatMap({ $0 }) != nil {
            VStack(spacing: 0) {
                // Edge to edge as in the mockup; a narrow window keeps its margins empty.
                LintelDivider().padding(.horizontal, isNarrow ? LintelSpacing.l : 0)
                Group {
                    if let numbers = model.numbers.value.flatMap({ $0 }) {
                        StartNumbersView(
                            numbers: numbers, isNarrow: isNarrow, isCompact: sectionWidth < 800 * textSize.scale,
                            pointed: host.pointedDay)
                    } else {
                        StartFailedBlock(
                            message: Text(
                                "Couldn’t read your dictation numbers.",
                                comment: "Start: the dictation numbers did not answer")
                        ) { Task { await model.retry(.numbers) } }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, isNarrow ? LintelSpacing.l : 36)
                .padding(.top, LintelSpacing.m)
                .padding(.bottom, 14)
            }
        }
    }

    /// With Meetings off there is no line: nothing could stand on it.
    @ViewBuilder private var dayLine: some View {
        switch model.meetings {
        case .loading:
            VStack(alignment: .leading, spacing: 0) {
                NoteSkeletonBar(width: 0.8)
                NoteSkeletonBar(width: 0.5)
            }
            .accessibilityElement(children: .ignore)  // static: nothing to press
            .accessibilityLabel(Text("Loading notes", comment: "Accessibility label while the notes are read"))
        case .ready(let items):
            if model.meetingsOn { line(items) }
        case .failed(let items):
            if !items.isEmpty { line(items) }
            StartFailedBlock(
                message: Text("Couldn’t read today’s meetings.", comment: "Start: the meetings did not answer")
            ) { Task { await model.retry(.meetings) } }
        }
    }

    private func line(_ items: [StartDayItem]) -> some View {
        StartDayLineView(
            items: items, now: model.now, presentation: model.presentation, isNarrow: isNarrow,
            selected: model.filter, shown: { workspace.shown($0) },
            open: { if !model.filterActions(to: $0) { _ = host.openNote($0) } })
    }
}

extension NotesWorkspaceModel {
    /// The strips Start draws: hidden content, a New Note that could not be written (in Notes the full window's bar
    /// says that, and Start has no bar) and the information about the actions.
    var startStrips: [Strip] {
        var result = strips.filter { $0.id == "hidden" }
        if feedback == .createFailed {
            result.append(
                Strip(
                    id: "feedback", tone: .error, text: NoteFullWindowBar.text(.createFailed), isDismissible: true))
        }
        return result + actionsNoticeStrips
    }
}
