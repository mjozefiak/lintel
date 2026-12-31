import AppKit
import LintelKit
import LintelUI
import Observation
import SwiftUI

/// The recording as the Notes section follows it (LIN-145). It reads the meetings recorder through `LiveRecorder`
/// and is the only part of Notes' panel that asks it for anything: an end, a microphone, the call audio setting, a
/// start again. Following and not following change nothing of a recording. Nothing here logs.
@MainActor @Observable
final class RecordingPanelModel {
    private(set) var status: LiveRecordingStatus = .idle
    private(set) var details: LiveRecordingDetails?
    /// Why the last start with no note was refused, kept after the pill that said it has gone.
    private(set) var failure: LiveRecordingFailure?
    /// Of a `discarded` failure: the recorder confirmed that the recording is removed.
    private var isRemovalConfirmed = false
    /// When the start now running was first seen.
    private(set) var startingSince: Date?
    /// The end button was pressed; the recorder has not said yet that the recording is over.
    private(set) var isEnding = false
    /// The user chose a note while the panel had none of its own ("New meeting"): it stays away until the next start
    /// or refusal.
    private(set) var isDismissed = false

    /// The recorder says a meeting records; the flag says whether this model had not seen it before.
    @ObservationIgnored var onRecording: (@MainActor (NoteKey, _ isNew: Bool) -> Void)?
    /// A recording this model saw running runs no more.
    @ObservationIgnored var onEnded: (@MainActor (NoteKey) -> Void)?
    /// A meeting that recorded or was processed is neither any more: today's preview takes over.
    @ObservationIgnored var onSettled: (@MainActor (NoteKey) -> Void)?
    /// The recorder threw the recording away, and whether it confirmed the removal; `discardSettled()` says when
    /// its text is taken care of.
    @ObservationIgnored var onDiscarded: (@MainActor (NoteKey, _ recordingRemoved: Bool) -> Void)?
    /// Whether text is being typed somewhere in the window: the panel then does not take the place of what is there.
    @ObservationIgnored var isTyping: @MainActor () -> Bool = { NSApp?.keyWindow?.firstResponder is NSText }
    @ObservationIgnored var announce: @MainActor (String) -> Void = {
        AccessibilityNotification.Announcement($0).post()
    }
    /// Where the section is drawn; a refusal is said here only while it can be seen.
    @ObservationIgnored let place = OnScreenPlace()
    @ObservationIgnored var isOnScreen: (@MainActor () -> Bool)?
    /// The section shows something that leaves no room for the panel: a note across the window, or the inbox.
    @ObservationIgnored var isElsewhere: @MainActor () -> Bool = { false }
    /// Whether Lintel is the active app. A test answers itself.
    @ObservationIgnored var isAppActive: @MainActor () -> Bool = { NSApplication.shared.isActive }
    /// Whether the main window has the keyboard; `nil` asks the panel's own place. A test answers itself.
    @ObservationIgnored var isWindowKey: (@MainActor () -> Bool)?
    /// The panel beside the list is about the recording, or a start with no note yet: no other note keeps its place.
    @ObservationIgnored var keepsRecordingPanel: @MainActor () -> Bool = { true }

    @ObservationIgnored private let provider: @MainActor () -> (any LiveRecorder)?
    @ObservationIgnored private let sourceSetChanges: @Sendable () -> AsyncStream<Void>
    @ObservationIgnored private let openModels: @MainActor () -> Void
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The last recording seen running; kept while the window is away, so a note the user chose meanwhile stays.
    @ObservationIgnored private var seen: NoteKey?
    @ObservationIgnored private var running: NoteKey?
    /// When the last recording seen running started.
    @ObservationIgnored private var started: (key: NoteKey, since: Date)?
    @ObservationIgnored private var discarded: NoteKey?
    /// The last meeting whose recording ended with note writing off.
    private(set) var withoutNotes: NoteKey?
    /// The panel as it was when its recording was thrown away, so the field typed in stays until its text is kept.
    private var held: RecordingPanelContent?
    @ObservationIgnored private var spoken: String?
    /// The press that runs (tests wait on it).
    @ObservationIgnored private(set) var attempt: Task<Void, Never>?
    @ObservationIgnored private var isStarting = false
    /// Try Again's start asked the panel to say its refusal, and it could.
    @ObservationIgnored private var isAskedToSay = false
    /// A refusal was just taken: the recorder can ask before the start's own `.starting` is read.
    @ObservationIgnored private var isJustRefused = false

    init(
        recorder: @escaping @MainActor () -> (any LiveRecorder)?,
        changes: @escaping @Sendable () -> AsyncStream<Void>,
        openModels: @escaping @MainActor () -> Void,
        openURL: @escaping @MainActor (URL) -> Void,
        now: @escaping @Sendable () -> Date
    ) {
        provider = recorder
        sourceSetChanges = changes
        self.openModels = openModels
        self.openURL = openURL
        self.now = now
    }

    var content: RecordingPanelContent? {
        if let held { return held }
        let since: Date? = if case .processing(let key, _) = status, started?.key == key { started?.since } else { nil }
        return .make(
            status: status, details: details, failure: failure, since: since, recordingRemoved: isRemovalConfirmed)
    }

    /// The meeting being recorded.
    var key: NoteKey? {
        if case .recording(let key, _, _, _) = status { key } else { nil }
    }

    /// The meeting the panel is about: being recorded, or recorded and being processed.
    var panelKey: NoteKey? {
        if case .processing(let key, _) = status { key } else { key }
    }

    /// A meeting is starting or recording, as the recorder last said.
    var isRecording: Bool {
        switch status {
        case .starting, .recording: true
        // A meeting being written, or one that failed: the recorder says on the press whether it can start.
        case .idle, .processing, .failed: false
        }
    }

    // MARK: Following

    /// Follows the recorder while the section is alive. Each change of the plugins takes the recorder of then:
    /// Meetings may come up after the window. Returns when cancelled, or when there is nothing left to follow.
    func follow() async {
        // Subscribed before the recorder is asked for, so a change made in between is not lost.
        let changes = sourceSetChanges()
        var following = followRecorder()
        for await _ in changes {
            if Task.isCancelled { break }
            following.cancel()
            following = followRecorder()
        }
        let last = following
        if Task.isCancelled { last.cancel() }
        await withTaskCancellationHandler {
            await last.value
        } onCancel: {
            last.cancel()
        }
        // Nobody follows any more, so nothing says that a meeting still records.
        if Task.isCancelled {
            status = .idle
            details = nil
        }
    }

    private func followRecorder() -> Task<Void, Never> {
        guard let recorder = provider() else {
            // Nothing of a recorder that went away stands.
            failure = nil
            details = nil
            take(.idle)
            return Task {}
        }
        recorder.setRefusalDisplay { [weak self] reason, fromWindow in
            self?.takesRefusal(reason, fromWindow: fromWindow) ?? false
        }
        recorder.setReminderDisplay { [weak self] fromWindow in
            self?.showsReminder(fromWindow: fromWindow) ?? false
        }
        let statuses = recorder.status()
        let details = recorder.details()
        return Task { [weak self] in
            guard let self else { return }
            async let states: Void = follow(statuses)
            async let facts: Void = follow(details)
            _ = await (states, facts)
        }
    }

    private func follow(_ statuses: AsyncStream<LiveRecordingStatus>) async {
        for await status in statuses {
            if Task.isCancelled { return }
            take(status)
        }
    }

    private func follow(_ stream: AsyncStream<LiveRecordingDetails>) async {
        for await details in stream {
            if Task.isCancelled { return }
            take(details)
        }
    }

    func take(_ new: LiveRecordingDetails) {
        details = new
        noteWhetherNotesFollow()
        say()
    }

    /// The details say it only while the meeting is processed, in either order with the status.
    private func noteWhetherNotesFollow() {
        guard let details, details.stage != nil, running == nil, let key = panelKey ?? started?.key else { return }
        withoutNotes = details.writesNotes ? nil : key
    }

    func take(_ new: LiveRecordingStatus) {
        let previous = running
        let previousPanel = panelKey
        var thrownAway: NoteKey?
        if case .failed(let key?, .discarded) = new, key != discarded {
            thrownAway = key
            discarded = key
            held = content?.recording?.key == key ? content : nil
        }
        status = new
        running = key
        if case .recording(let key, let since, _, _) = new { started = (key, since) }
        noteWhetherNotesFollow()
        switch new {
        case .starting:
            if !isJustRefused { failure = nil }
            if startingSince == nil {
                startingSince = now()
                isDismissed = isTyping()
            }
        case .recording:
            failure = nil
            isDismissed = false
        // A refused start comes through `takesRefusal`, never from here: the pill may have said this one.
        case .idle, .processing, .failed:
            break
        }
        if case .starting = new {} else { (startingSince, isJustRefused) = (nil, false) }
        if previous != running {
            isEnding = false
            if let previous { onEnded?(previous) }
        }
        if let running {
            let isNew = running != seen
            seen = running
            onRecording?(running, isNew)
        }
        if let previousPanel, previousPanel != panelKey, previousPanel != discarded { onSettled?(previousPanel) }
        if let thrownAway { onDiscarded?(thrownAway, provider()?.confirmsRemoval(of: thrownAway) == true) }
        say()
    }

    /// The thrown-away recording's text is taken care of: the panel may go.
    func discardSettled() {
        held = nil
        say()
    }

    /// Nothing was typed in the thrown-away recording: the panel says why there is no meeting.
    func showDiscarded(recordingRemoved: Bool = false) {
        held = nil
        isRemovalConfirmed = recordingRemoved
        failure = .discarded
        isDismissed = false
        say()
    }

    /// The user went to another note: a panel with no note of its own goes away.
    func dismissStandalone() {
        guard content?.recording == nil else { return }
        isDismissed = true
        failure = nil
    }

    /// The state is read once by VoiceOver, when it changes.
    private func say() {
        let state = content?.spoken
        guard state != spoken else { return }
        spoken = state
        if let content, onScreen, !isDismissed {
            announce([content.title, content.detail, content.diskLine].compactMap { $0 }.joined(separator: " "))
        }
    }

    private var onScreen: Bool { isOnScreen?() ?? place.isOnScreen }

    /// Whether what is put into the panel now is read there, so the recorder's own notice may leave it unsaid: the
    /// start was made in the window or the user is in it at this moment, and the panel's place is on screen and takes
    /// nobody's field. A window that is only visible may show a strip of itself behind a call.
    private func isRead(fromWindow: Bool) -> Bool {
        (fromWindow || isAppActive() && (isWindowKey?() ?? place.isInKeyWindow)) && onScreen && !isElsewhere()
            && !isTyping()
    }

    /// The recorder's question: whether the panel reminds of the running recording, so the pill does not. Only what
    /// is drawn: with nothing to show yet, the pill reminds.
    func showsReminder(fromWindow: Bool) -> Bool {
        isRead(fromWindow: fromWindow) && content != nil && keepsRecordingPanel()
    }

    /// The recorder's question about any refused start: `true` when the panel says it, and nobody else then does.
    /// `nil`: the pill asks something, and the panel only drops what it said.
    func takesRefusal(_ reason: LiveRecordingFailure?, fromWindow: Bool) -> Bool {
        // What it kept of an earlier attempt is old news, whoever says this one.
        failure = nil
        isJustRefused = false
        // A recording that runs or is being written has the panel.
        let isTaken: Bool =
            switch status {
            case .recording, .processing: true
            case .idle, .starting, .failed: false
            }
        guard let reason, isRead(fromWindow: fromWindow), !isTaken else {
            say()
            return false
        }
        failure = reason
        isRemovalConfirmed = false
        isJustRefused = true
        isDismissed = false
        // The same words as last time are still a new refusal.
        spoken = nil
        say()
        return true
    }

    // MARK: Buttons

    /// Ends the recording; notes follow if they are on. A second press does nothing.
    func end() {
        guard !isEnding, key != nil, let recorder = provider() else { return }
        isEnding = true
        attempt = Task { await recorder.stop(writeNotes: true) }
    }

    func perform(_ action: RecordingPanelContent.Action) {
        guard let recorder = provider() else { return }
        switch action {
        case .fixCallAudio:
            attempt = Task { await recorder.openCallAudioSettings() }
        case .retryMicrophone:
            attempt = Task { await recorder.retryMicrophone() }
        case .microphoneSettings:
            if let url = StartRecording.microphoneSettings { openURL(url) }
            // What was refused may be allowed there; the panel does not keep claiming the refusal.
            failure = nil
        case .models:
            openModels()
            failure = nil
        case .tryAgain:
            start(recorder)
        }
    }

    /// "Record Meeting" of the empty Meetings list: what the sidebar's Record does, one `start`, never the command
    /// that also stops. A refusal is said here or by the pill, as for Try Again.
    func startMeeting() {
        guard !isRecording, let recorder = provider() else { return }
        start(recorder)
    }

    private func start(_ recorder: any LiveRecorder) {
        guard !isStarting else { return }
        isStarting = true
        isAskedToSay = false
        failure = nil
        attempt = Task { [weak self] in
            var refusal: LiveRecordingFailure?
            do {
                try await recorder.start(saysRefusal: { [weak self] in
                    guard let self else { return false }
                    isAskedToSay = isRead(fromWindow: true)
                    return isAskedToSay
                })
            } catch let reason as LiveRecordingFailure {
                refusal = reason
            } catch is CancellationError {
                // The user ended it: nothing to say.
            } catch {
                refusal = .other
            }
            self?.finishedStarting(refusal)
        }
    }

    private func finishedStarting(_ refusal: LiveRecordingFailure?) {
        isStarting = false
        // A recorder that went away meanwhile (its plugin was switched off) has nothing to say.
        // Only what it was asked to say: else the pill has said it, or `takesRefusal` put it here already.
        guard isAskedToSay, let refusal, provider() != nil, key == nil else { return }
        failure = refusal
        isRemovalConfirmed = false
        isDismissed = false
        say()
    }
}
