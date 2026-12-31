#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the recording panel (LIN-145) in the design gallery. Every state draws the REAL Notes section (list and
/// panel) over invented meetings and a recorder that only says what the state is. Nothing records, opens a store, the
/// Keychain, the microphone, the network or a file.
@MainActor enum RecordingPanelGallery {
    /// 3 Nov 2024, noon UTC, and a fixed calendar, so no picture carries the date of the day it was made.
    nonisolated private static let now = Date(timeIntervalSince1970: 1_730_635_200)
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }
    nonisolated static let key = NoteKey(pluginID: "meetings", id: "gallery-recording")
    nonisolated private static let since = now.addingTimeInterval(-12 * 60)

    /// What the recorder says in one state.
    struct Picture {
        var id: String
        var summary: String
        var status: LiveRecordingStatus
        var details = LiveRecordingDetails()
        /// What the user has typed into My notes.
        var typed = "Fjord wants the contract in Norwegian and in English\nAsk Ola about the date"
        var end = End.none
    }

    /// What is left of a recording that was thrown away.
    enum End {
        case none, ready, nothingHeard, keptNote, removed, removedKeptNote
    }

    private static func recording(
        _ hearing: LiveRecordingStatus.Hearing = .everyone, _ warning: LiveRecordingStatus.Warning? = nil
    ) -> LiveRecordingStatus {
        .recording(key: key, since: since, hearing: hearing, warning: warning)
    }

    private static func details(
        reminds: Bool = true, writesNotes: Bool = true, fallback: String? = nil
    ) -> LiveRecordingDetails {
        var details = LiveRecordingDetails()
        details.remindsToTellOthers = reminds
        details.writesNotes = writesNotes
        details.microphoneFallback = fallback.map { .init(chosen: nil, used: $0) }
        return details
    }

    private static func othersOnly() -> LiveRecordingDetails {
        var said = details()
        said.microphoneLeftOut = true
        return said
    }

    private static func refused(_ id: String, _ reason: LiveRecordingFailure, _ summary: String) -> Picture {
        Picture(id: id, summary: summary, status: .failed(key: nil, reason: reason))
    }

    static var pictures: [Picture] {
        [
            Picture(id: "starting", summary: "The recording is starting: no row yet.", status: .starting),
            Picture(
                id: "recording", summary: "Recording, everyone is heard, the reminder, My notes, notes follow.",
                status: recording(), details: details()),
            Picture(
                id: "recording-plain", summary: "The reminder and notes are off: the button only stops.",
                status: recording(), details: details(reminds: false, writesNotes: false), typed: ""),
            Picture(
                id: "cannot-hear", summary: "The other people are not heard: an amber dot and Fix Call Audio.",
                status: recording(.everyone, .silence), details: details()),
            Picture(
                id: "other-microphone", summary: "The chosen microphone is missing, another one records.",
                status: recording(), details: details(fallback: "MacBook Pro")),
            Picture(
                id: "microphone-lost", summary: "The microphone was disconnected; the others are still recorded.",
                status: recording(.everyone, .microphoneLost), details: details()),
            Picture(
                id: "microphone-not-recorded", summary: "The microphone never started: only the call is recorded.",
                status: recording(.callOnly), details: details()),
            Picture(
                id: "others-only", summary: "The user chose to record only the others: calm, nothing to try again.",
                status: recording(.callOnly), details: othersOnly()),
            Picture(
                id: "microphone-silent", summary: "The microphone delivers only silence.",
                status: recording(.everyone, .microphoneSilent), details: details()),
            refused("no-permission", .microphoneDenied, "Nothing records: the microphone is not allowed."),
            refused("no-library", .libraryUnavailable, "Nothing records: the meetings cannot be opened."),
            refused("no-model", .modelMissing, "Nothing records: speech recognition is not downloaded."),
            refused("no-space", .lowDisk, "Nothing records: not enough free disk space."),
            refused("previous", .stillProcessing, "Nothing records: the previous meeting is still processed."),
            refused("no-source", .noAudioInput, "Nothing records: no audio source started."),
            refused("model-busy", .modelBusy, "Nothing records: a speech model is being removed."),
            refused("failed", .other, "Nothing records: any other failure."),
        ]
    }

    /// The scenes without a `light-xl-pl` golden (the owner's consent, LIN-145), a closed list: at XL the search field
    /// sometimes takes the height of another text size drawn earlier in the same process, so that picture is not
    /// stable. A new scene does not go here.
    static let scenesWithoutLargeGolden = ["notes.recording"]

    private static func goldenVariants(of scene: String) -> [GalleryVariant] {
        GalleryVariant.ciSubset.filter { !scenesWithoutLargeGolden.contains(scene) || $0.name != "light-xl-pl" }
    }

    /// The section as the default window (1180 × 720) and an 880 × 560 one leave it beside the sidebar.
    static var states: [GalleryState] {
        (pictures + endPictures).flatMap { picture in
            [("", 960.0, 690.0), ("-880", 660.0, 530.0)].map { suffix, width, height in
                GalleryState(
                    id: picture.id + suffix, summary: picture.summary,
                    presentation: .window(width: width, height: height),
                    variants: goldenVariants(of: "notes.recording")
                ) {
                    AnyView(Host(model: model(picture), picture: picture))
                }
            }
        }
    }

    static var scene: GalleryScene {
        GalleryScene(id: "notes.recording", title: "Notes → the recording panel", states: states)
    }

    private static func model(_ picture: Picture) -> NotesWorkspaceModel {
        let state: NoteState? =
            switch picture.status {
            case .recording: .recording
            case .processing: .processing
            default: picture.end == .ready ? .writing(done: 0, of: 0) : nil
            }
        var sources = NotesQAFixtureSource.all(now: now)
        if let state {
            sources = sources.map { $0.pluginID == key.pluginID ? Meetings(base: $0, state: state) : $0 }
        }
        var overlays: any OverlayIndex = NoOverlays()
        let keptNote = picture.end == .keptNote || picture.end == .removedKeptNote
        if keptNote {
            let presentation = NoteRowPresentation(calendar: calendar, locale: .current)
            overlays = KeptNote(title: NotesWorkspaceModel.typedNoteTitle(since, presentation), started: since)
        }
        var environment = NotesWorkspaceModel.Environment(
            library: .gallery(sources: { sources }, overlays: overlays, detacher: NoOverlays()),
            pasteboard: GalleryPasteboard(), now: { now }, calendar: calendar, locale: .current)
        if keptNote {
            let head = OverlayLayerHead(
                layerID: "body", markdown: picture.typed, provenance: [], seedSpeakers: [], attribution: nil)
            environment.overlayHeads = { $0.key == KeptNote.key ? [head] : [] }
        }
        let recorder = Recorder(picture: picture)
        environment.liveRecorder = { recorder }
        environment.canCreateNotes = true
        // As in `galleryModel`: a late read is waited for, not given up on.
        environment.contentBudget = .seconds(3600)
        let model = NotesWorkspaceModel(environment: environment)
        model.animationsDisabled = true
        model.recording.isOnScreen = { true }
        model.recording.isTyping = { false }
        model.recording.announce = { _ in }
        return model
    }

    private struct Host: View {
        let model: NotesWorkspaceModel
        let picture: Picture
        @State private var isDone = false

        var body: some View {
            NotesSectionView(model: model)
                .environment(\.lintelRingMotion, .frozen)
                .galleryWaits(for: model, done: isDone)
                .task {
                    defer { isDone = true }
                    await model.galleryList()
                    switch picture.end {
                    case .ready:
                        // The panel gave way: today's preview of the meeting, on its Notes.
                        let id = NoteItemID.live(key)
                        model.select(row: id)
                        await model.galleryPreview(id)
                    case .nothingHeard: model.recording.showDiscarded()
                    case .removed: model.recording.showDiscarded(recordingRemoved: true)
                    case .keptNote, .removedKeptNote:
                        let id = NoteItemID.live(KeptNote.key)
                        model.select(row: id)
                        await model.galleryPreview(id)
                        model.show(picture.end == .keptNote ? .nothingHeard : .recordingRemovedNotesStay)
                    case .none:
                        // A processed meeting was chosen while it recorded.
                        if case .processing = picture.status {
                            model.recording.take(
                                .recording(key: key, since: since, hearing: .everyone, warning: nil))
                        }
                        model.recording.take(picture.status)
                        // As the recorder does it: the panel is asked to say a refusal, no status brings it.
                        if case .failed(nil, let reason) = picture.status {
                            _ = model.recording.takesRefusal(reason, fromWindow: true)
                        }
                        model.recording.take(picture.details)
                    }
                    guard let running = model.recording.panelKey else { return }
                    let id = NoteItemID.live(running)
                    await model.loadRecordingNotes(id)
                    // The pad of a user who is typing; the gallery has no store behind it.
                    let pad = MyNotesPad(text: picture.typed, session: nil)
                    pad.showForGallery(saving: false, failed: false)
                    model.previewDocument?.myNotes = pad
                }
        }
    }

    /// Says the state of the picture and does nothing else.
    private final class Recorder: LiveRecorder, @unchecked Sendable {
        let picture: Picture
        init(picture: Picture) { self.picture = picture }
        var pluginID: PluginID { "meetings" }
        func status() -> AsyncStream<LiveRecordingStatus> {
            AsyncStream { continuation in
                continuation.yield(picture.status)
                continuation.finish()
            }
        }
        func details() -> AsyncStream<LiveRecordingDetails> {
            AsyncStream { continuation in
                continuation.yield(picture.details)
                continuation.finish()
            }
        }
        func start() async throws {}
        func stop(writeNotes: Bool) async {}
        func retryNotes(_ key: NoteKey) async throws {}
    }

    /// The fixture meetings plus the one being recorded, which has no transcript and no notes yet.
    private struct Meetings: NoteSource {
        let base: any NoteSource
        let state: NoteState
        var pluginID: PluginID { base.pluginID }

        private var live: NoteSummary {
            NoteSummary(id: key, kind: .meeting, title: nil, startedAt: since, state: state)
        }

        func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
            let page = try await base.list(matching: matching, after: after, limit: limit)
            guard matching == nil, after == nil else { return page }
            return NotePage(items: [live] + page.items, total: page.total + 1)
        }
        func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> {
            try await base.exists(keys).union(keys.filter { $0 == key })
        }
        func content(for asked: NoteKey) async throws -> NoteContent? {
            guard asked == key else { return try await base.content(for: asked) }
            return NoteContent(summary: live, layers: [], speakers: [])
        }
        func delete(_ key: NoteKey) async throws {}
        func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
        func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    }
}
#endif
