#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the design gallery scenes of the Start screen (spec `2026-12-23-start-screen`). Every state draws the REAL `StartView` over fictional sources and a fixed "now". Nothing opens a store, the Keychain, a model,
/// the network or a file, and every state gets a fresh model.
@MainActor enum StartGallery {
    private static let wide = GalleryPresentation.window(width: 720, height: 560)
    /// A window tiled to about 310 pt, beside the 56 pt rail.
    private static let narrow = GalleryPresentation.window(width: 254, height: 640)
    private static let narrowVariants = [
        GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl"),
    ]

    private static func state(
        _ id: String, _ summary: String, _ scenario: StartGalleryCase,
        presentation: GalleryPresentation = wide, variants: [GalleryVariant] = GalleryVariant.ciSubset
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: presentation, variants: variants) {
            AnyView(scenario.view())
        }
    }

    static var day: GalleryScene {
        GalleryScene(
            id: "start.day", title: "Start: today and the last notes",
            states: [
                state(
                    "meetings", "Three meetings on the line of the day, the mark for now and the three newest notes.",
                    StartGalleryCase()),
                state(
                    "no-meetings", "Nothing was recorded today: the line has only its hours and the mark for now.",
                    StartGalleryCase(meetings: StartGalleryData.earlier)),
                state(
                    "overlap", "Four meetings at once: two lanes and “+2”, which opens the list of the other two.",
                    StartGalleryCase(meetings: StartGalleryData.overlapping)),
                state(
                    "long-titles", "Long Polish titles are cut to one line in a block and wrap in the last notes.",
                    StartGalleryCase(meetings: StartGalleryData.longTitles)),
            ])
    }

    static var firstDay: GalleryScene {
        GalleryScene(
            id: "start.first-day", title: "Start: the first day",
            states: [
                state(
                    "all-features", "Nothing recorded or written yet: one row per feature, with the user’s shortcuts.",
                    StartGalleryCase(
                        meetings: [], manualNotes: false, voiceNotes: true, voiceNotesReleased: true, words: [])),
                state(
                    "record-refused", "A press that could not start a recording says why under the row.",
                    StartGalleryCase(meetings: [], manualNotes: false, refusal: .microphoneDenied, words: [])),
                state(
                    "record-refused-model", "Without a speech model the sentence comes with the way to Models.",
                    StartGalleryCase(meetings: [], manualNotes: false, refusal: .modelMissing, words: [])),
                state(
                    "dictation-only", "Only Dictation is on: one row.",
                    StartGalleryCase(meetingsOn: false, meetings: [], manualNotes: false, words: [])),
            ])
    }

    static var states: GalleryScene {
        GalleryScene(
            id: "start.states", title: "Start: Meetings off, a failed source, loading, hidden content",
            states: [
                state(
                    "meetings-off", "Meetings is off: no line of the day, only the last notes.",
                    StartGalleryCase(meetingsOn: false)),
                state(
                    "source-error", "The meetings did not answer: each block says so and offers to try again.",
                    StartGalleryCase(meetingsBehavior: .fails, voiceNotes: true)),
                state(
                    "loading", "Nothing has answered yet: skeletons, never a zero.",
                    StartGalleryCase(meetingsBehavior: .waits)),
                state(
                    "hidden", "Hide content is on: every title is masked and the strip has the way back.",
                    StartGalleryCase(hidesContent: true)),
            ])
    }

    static var narrowScene: GalleryScene {
        GalleryScene(
            id: "start.narrow", title: "Start: a narrow window",
            states: [
                state(
                    "narrow-day", "One column, the meetings of today as a list.", StartGalleryCase(),
                    presentation: narrow, variants: narrowVariants),
                state(
                    "narrow-first-day", "The first day in one column, the shortcuts under the words.",
                    StartGalleryCase(meetings: [], manualNotes: false, words: []), presentation: narrow,
                    variants: narrowVariants),
            ])
    }

    /// Every state at the size of the approved mockup, so the row is in the picture at every text size.
    static var numbers: GalleryScene {
        func row(_ id: String, _ summary: String, _ scenario: StartGalleryCase) -> GalleryState {
            state(id, summary, scenario, presentation: .window(width: 986, height: 744))
        }
        return GalleryScene(
            id: "start.numbers", title: "Start: the dictation numbers",
            states: [
                row(
                    "week",
                    "The whole screen at the mockup’s size: the week’s words, the pace, the days in a row and the wave.",
                    StartGalleryCase()),
                row(
                    "one-day", "Only today has words: one bar among dots, and no days in a row.",
                    StartGalleryCase(words: [420])),
                row(
                    "many-words", "Large numbers stay on one line each beside the wave.",
                    StartGalleryCase(words: Array(repeating: 18_400, count: 30))),
                row(
                    "pointed", "The pointer on a bar: that day’s words and date instead of the week’s.",
                    StartGalleryCase(pointedDay: 22)),
                row(
                    "error", "The numbers did not answer: the row says so and offers to try again.",
                    StartGalleryCase(numbersFail: true)),
            ])
    }
}

/// What one state needs.
@MainActor struct StartGalleryCase {
    var meetingsOn = true
    var meetings = StartGalleryData.today
    var meetingsBehavior = StartGallerySource.Behavior.answers
    var manualNotes = true
    var voiceNotes = false
    var voiceNotesReleased = false
    var hidesContent = false
    var refusal: LiveRecordingFailure?
    /// Dictated words per day, today last; none means no numbers.
    var words = NotesQAStartNumbers.mockup
    var numbersFail = false
    var pointedDay: Int?
    /// The invented actions, of the call and the design review; none means no source of actions.
    var actions: NotesQAStartActions.Mode?
    /// The id of the meeting the column of actions is filtered to.
    var filtersMeeting: String?
    /// Cards of its own for "Open as Draft", in place of `actions`.
    var draft: StartGalleryDraft?
    /// The first day's voice note row as a button, the recorder in this state; none leaves the row text.
    var voiceState: VoiceRecordingState?

    func view() -> some View {
        var sources: [any NoteSource] = [StartGallerySource(pluginID: NoteCollection.dictationPlugin, items: [])]
        if meetingsOn {
            sources.append(
                StartGallerySource(
                    pluginID: NoteCollection.meetingPlugin, items: meetings, behavior: meetingsBehavior))
        }
        if voiceNotes {
            sources.append(
                StartGallerySource(
                    pluginID: NoteCollection.voicePlugin,
                    items: manualNotes ? StartGalleryData.voiceNotes : []))
        }
        let overlays = StartGalleryOverlays(withNotes: manualNotes)
        let all = sources
        var environment = NotesWorkspaceModel.Environment(
            // A budget that never ends while the picture is taken: a source that waits stays "loading".
            library: NoteLibrary(
                sources: { all }, overlays: overlays, detacher: overlays, budget: .seconds(3600)),
            pasteboard: StartGalleryPasteboard(), now: { StartGalleryData.now }, calendar: StartGalleryData.calendar,
            locale: .current)
        environment.canCreateNotes = true
        let workspace = NotesWorkspaceModel(environment: environment)
        workspace.animationsDisabled = true
        if hidesContent { workspace.toggleHideContent() }
        let activity: any ActivitySource =
            numbersFail
            ? StartGalleryFailingActivity()
            : NotesQAStartNumbers(
                now: StartGalleryData.now, timeZone: StartGalleryData.calendar.timeZone, words: words)
        let meetingKey = { NoteKey(pluginID: NoteCollection.meetingPlugin, id: $0) }
        let sample =
            draft.map { NotesQAStartActions(items: $0.items) }
            ?? actions.map {
                NotesQAStartActions(
                    mode: $0, now: StartGalleryData.now, meetings: (meetingKey("call"), meetingKey("design")))
            }
        let model = StartModel(
            environment: StartModel.Environment(
                library: environment.library, activitySources: { [activity] },
                actionSources: { sample.map { [$0] } ?? [] }, appName: { NotesQAStartActions.appName($0) },
                now: { StartGalleryData.now }, calendar: StartGalleryData.calendar, locale: .current))
        if let filtersMeeting { model.previewFilter(meetingKey(filtersMeeting)) }
        draft?.prepare(model)
        var host = StartHost(
            meetingCommand: {
                CommandInfo(
                    title: LocalizedStringResource(
                        "Record Meeting / Stop Recording",
                        comment: "Menu item and command that starts or ends a meeting recording"),
                    shortcut: KeyShortcut(key: "m", modifiers: [.control, .option]), run: {})
            },
            dictationShortcut: { KeyShortcut(key: " ", modifiers: [.option]) },
            voiceNotesReleased: voiceNotesReleased)
        host.waitsForWindow = false  // the renderer's window is never shown
        host.pointedDay = pointedDay
        host.showsSampleData = (!words.isEmpty && !numbersFail) || sample != nil
        let recorder = StartGalleryRecorder()
        let recording = StartRecording(recorder: { recorder }, announce: { _ in })
        if let refusal { recording.preview(failure: refusal) }
        let voice = StartVoiceRecording()
        if let voiceState {
            let voiceRecorder = StartGalleryVoice(voiceState)
            host.voiceRecorder = { voiceRecorder }
            host.voiceShortcut = { KeyShortcut(key: "v", modifiers: [.control, .option]) }
            voice.preview(voiceState)
        }
        return StartView(model: model, workspace: workspace, recording: recording, host: host, voice: voice)
            // A state whose sources never answer is about the waiting: it says so by its behaviour.
            .modifier(StartGalleryWaits(model: model, showsLoading: meetingsBehavior == .waits))
    }
}

/// No picture while a block of Start is still being read (`galleryPending`).
private struct StartGalleryWaits: ViewModifier {
    let model: StartModel
    let showsLoading: Bool

    func body(content: Content) -> some View {
        let notes = model.meetings == .loading || model.recent == .loading
        let others = model.numbers == .loading || model.actions == .loading
        return content.galleryPending(others || (notes && !showsLoading))
    }
}

/// Invented meetings and notes around one fixed moment.
enum StartGalleryData {
    /// Wednesday, 23 December 2026, 14:00 UTC.
    static let now = Date(timeIntervalSince1970: 1_798_034_400)
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        calendar.firstWeekday = 2  // Monday, as in the approved mockup
        return calendar
    }()

    private static func meeting(_ id: String, _ title: String, hoursAgo: Double, minutes: Int) -> NoteSummary {
        NoteSummary(
            id: NoteKey(pluginID: NoteCollection.meetingPlugin, id: id), kind: .meeting, title: title,
            startedAt: now.addingTimeInterval(-hoursAgo * 3600), durationMs: minutes * 60_000, state: .ready)
    }

    static let earlier = [
        meeting("sync-before", "Weekly product sync", hoursAgo: 20.6, minutes: 28),
        meeting("pricing", "Pricing page review", hoursAgo: 46, minutes: 40),
    ]

    static let today =
        [
            meeting("sync", "Weekly product sync", hoursAgo: 5, minutes: 45),
            meeting("design", "Design review", hoursAgo: 3, minutes: 40),
            meeting("call", "Call with Northwind", hoursAgo: 0.9, minutes: 25),
        ] + earlier

    static let overlapping =
        [
            meeting("a", "Planning", hoursAgo: 4, minutes: 90),
            meeting("b", "Support rota", hoursAgo: 3.8, minutes: 60),
            meeting("c", "Hiring", hoursAgo: 3.6, minutes: 45),
            meeting("d", "Vendor call", hoursAgo: 3.4, minutes: 30),
        ] + earlier

    static let longTitles =
        [
            meeting(
                "plan", "Przegląd kwartalny planu sprzedaży i budżetu marketingowego na przyszły rok", hoursAgo: 4,
                minutes: 60),
            meeting(
                "release", "Ustalenia przed wydaniem: kto pisze informacje o zmianach i kiedy je sprawdzamy",
                hoursAgo: 2, minutes: 30),
        ] + earlier

    static let voiceNotes = [
        NoteSummary(
            id: NoteKey(pluginID: NoteCollection.voicePlugin, id: "idea"), kind: .voice,
            title: "Ideas for the export", startedAt: now.addingTimeInterval(-26 * 3600), durationMs: 95_000,
            state: .ready)
    ]
}

private struct StartGalleryFailingActivity: ActivitySource {
    struct Failure: Error {}

    let pluginID = NoteCollection.dictationPlugin
    func days(from first: CalendarDay, to last: CalendarDay) async throws -> [ActivityDay] { throw Failure() }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

/// A source that answers, fails or never answers.
struct StartGallerySource: NoteSource {
    enum Behavior: Sendable {
        case answers
        case fails
        case waits
    }

    struct Failure: Error {}

    var pluginID: PluginID
    var items: [NoteSummary]
    var behavior = Behavior.answers

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        switch behavior {
        case .answers: break
        case .fails: throw Failure()
        case .waits:
            // Cancelled with the view.
            try await Task.sleep(for: .seconds(3600))
            throw Failure()
        }
        let sorted = items.sorted { $0.startedAt > $1.startedAt }
        return NotePage(items: sorted, total: sorted.count)
    }

    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { Set(keys) }
    func content(for key: NoteKey) async throws -> NoteContent? { nil }
    func delete(_ key: NoteKey) async throws {}
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

/// A note you wrote, or none.
private struct StartGalleryOverlays: OverlayIndex, OverlayDetacher {
    var withNotes: Bool

    func overlays(for keys: [NoteKey]) async throws -> [OverlayRecord] { [] }
    func manualNotes() async throws -> [OverlayRecord] {
        guard withNotes else { return [] }
        let written = StartGalleryData.now.addingTimeInterval(-22 * 3600)
        return [
            OverlayRecord(
                docID: 1, key: NoteKey(pluginID: NotesStore.manualPluginID, id: "start-gallery"), layer: "body",
                kind: .manual, sourcePluginID: NotesStore.manualPluginID, title: "Ideas for the Harbor launch",
                createdAt: written, updatedAt: written, isKept: true)
        ]
    }
    func detachedOverlays() async throws -> [OverlayRecord] { [] }
    func keptOverlays(excludingPlugins excluding: Set<PluginID>) async throws -> [OverlayRecord] { [] }
    func liveOverlayKeys() async throws -> [NoteKey] { [] }
    func search(_ query: String) async throws -> [NoteSearchHit] { [] }
    func detach(_ key: NoteKey, reason: OverlayDetachReason) async throws {}
}

/// A recorder that records nothing: the meeting row draws as a button.
private final class StartGalleryRecorder: LiveRecorder {
    let pluginID = NoteCollection.meetingPlugin
    func status() -> AsyncStream<LiveRecordingStatus> { AsyncStream { $0.finish() } }
    func start() async throws {}
    func stop(writeNotes: Bool) async {}
    func retryNotes(_ key: NoteKey) async throws {}
}

private struct StartGalleryPasteboard: PasteboardClient {
    @MainActor var changeCount: Int { 0 }
    @MainActor func string() -> String? { nil }
    @MainActor @discardableResult func setString(_ string: String) -> Int { 0 }
    @MainActor func types() -> [String] { [] }
}
#endif
