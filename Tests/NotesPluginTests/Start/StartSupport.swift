import Foundation
import LintelKit

@testable import NotesPlugin

/// What the Start tests share: a fixed day, scripted sources and the model over them.
enum StartFixtures {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Friday, 15 January 2027, 08:00 UTC.
    static let now = Fixtures.epoch

    static func meeting(_ id: String, secondsAgo: Double, minutes: Int = 30, title: String? = nil) -> NoteSummary {
        NoteSummary(
            id: Fixtures.key("meetings", id), kind: .meeting, title: title ?? id,
            startedAt: now.addingTimeInterval(-secondsAgo), durationMs: minutes * 60_000, state: .ready)
    }

    static func dictation(_ id: String, secondsAgo: Double) -> NoteSummary {
        Fixtures.summary("dictation", id, secondsAgo: secondsAgo, kind: .dictation)
    }

    @MainActor
    static func model(
        _ sources: [any NoteSource], pageSize: Int = 100,
        state: @escaping @MainActor @Sendable () -> NoteSourcesState = { .complete },
        activity: (any ActivitySource)? = nil, actions: [any ActionSource] = [], changes: ChangeCounter? = nil
    ) -> StartModel {
        model(
            SourceBox(sources), pageSize: pageSize, state: state, activity: activity, actions: actions,
            changes: changes)
    }

    @MainActor
    static func model(
        _ box: SourceBox, pageSize: Int = 100,
        state: @escaping @MainActor @Sendable () -> NoteSourcesState = { .complete },
        activity: (any ActivitySource)? = nil, actions: [any ActionSource] = [], changes: ChangeCounter? = nil
    ) -> StartModel {
        var environment = StartModel.Environment(
            library: NoteLibrary(box: box), sourcesState: state,
            activitySources: { activity.map { [$0] } ?? [] }, actionSources: { actions }, appName: { _ in "Gmail" },
            now: { now }, calendar: calendar, locale: Locale(identifier: "en_US"), clock: ManualClock(),
            pageSize: pageSize)
        if let changes { environment.changeNumbers = { changes.numbers } }
        return StartModel(environment: environment)
    }
}

extension StartFixtures {
    /// Start over numbers whose plugin comes and goes: the closure is asked at every read, as the context's is.
    @MainActor
    static func model(activitySources: @escaping @MainActor @Sendable () -> [any ActivitySource]) -> StartModel {
        StartModel(
            environment: StartModel.Environment(
                library: NoteLibrary(box: SourceBox([ScriptedNoteSource("meetings")])),
                sourcesState: { .complete }, activitySources: activitySources, actionSources: { [] },
                appName: { _ in "Gmail" }, now: { now }, calendar: calendar, locale: Locale(identifier: "en_US"),
                clock: ManualClock(), pageSize: 100))
    }
}

extension StartModel.Block where Value == [NoteRow] {
    var ids: [String]? { value?.map(\.id.key.id) }
}

extension StartModel.Block where Value == [StartDayItem] {
    var titles: [String]? { value?.map(\.title) }
}
