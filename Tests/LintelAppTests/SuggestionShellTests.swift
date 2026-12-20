import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelApp

/// Suggests fixed items, in a fixed order, and records how often it was asked.
nonisolated struct FixedSuggestions: SuggestionSource {
    let id: SourceID
    let pluginID: PluginID
    let keys: [String]
    var badges: [String: String] = [:]

    func suggestions(limit: Int) async throws -> [Candidate] {
        keys.prefix(limit).map { key in
            Candidate(
                itemKey: ItemKey(pluginID: pluginID, key: key), title: key.capitalized, icon: .symbol("app"),
                match: MatchResult(tier: .exact, score: 0), badge: badges[key])
        }
    }

    func actions(for candidate: Candidate) -> [ResultAction] {
        [
            ResultAction(
                id: "open", title: "Open", symbolName: "arrow.up.forward.app", shortcut: KeyShortcut(key: "\r")
            ) {
                _ in
                SuggestionLog.shared.record("open \(candidate.itemKey.key)")
            }
        ]
    }
}

/// What suggestion actions ran.
nonisolated final class SuggestionLog: Sendable {
    static let shared = SuggestionLog()
    private let events = Mutex<[String]>([])

    var all: [String] { events.withLock { $0 } }
    func record(_ event: String) { events.withLock { $0.append(event) } }
    func reset() { events.withLock { $0 = [] } }
}

nonisolated struct FailingSuggestions: SuggestionSource {
    let id: SourceID = "failing.suggestions"

    func suggestions(limit: Int) async throws -> [Candidate] { throw TestError.searchFailed }
}

/// Suggests nothing of its own: the shell must behave exactly as before.
final class PlainPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "plain", displayName: "Plain", symbolName: "p.circle", order: 1)

    init(context: PluginContext) {}

    var searchSources: [any SearchSource] { [InstantSource(id: "plain.instant")] }
}

@MainActor
@Suite struct SuggestionContractShellTests {
    @Test func aPluginWithoutSuggestionsAddsNoSource() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        let host = test.makeHost([PlainPlugin.self])
        await host.start()
        #expect(host.activeSuggestionSources.isEmpty)
        #expect(await host.querySuggestions(limit: 5).isEmpty)
        let coordinator = SearchCoordinator(host: host, usage: SpyUsageRecorder())
        let empty = try #require(await coordinator.search(""))
        #expect(empty.sections.isEmpty)
        await host.stop()
    }

    @Test func theAdapterForwardsSuggestionsAndActions() async throws {
        let source = FixedSuggestions(id: "fixed", pluginID: "plain", keys: ["a", "b", "c"])
        let adapter = SuggestionSourceAdapter(source: source)
        #expect(adapter.id == "fixed")
        let found = try await adapter.search(NormalizedQuery(raw: "", normalized: ""), limit: 2)
        #expect(found.map(\.itemKey.key) == ["a", "b"])
        #expect(adapter.actions(for: found[0]).map(\.id) == ["open"])
    }
}

/// Answers the empty query with `k1`…`k12`, and suggests `k1`, `k2` and `s1`.
final class RecentAndSuggestingPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "lib", displayName: "Library", symbolName: "books.vertical", order: 1)

    init(context: PluginContext) {}

    var searchSources: [any SearchSource] { [NumberedSource()] }
    var suggestionSources: [any SuggestionSource] {
        [FixedSuggestions(id: "lib.suggestions", pluginID: "lib", keys: ["k1", "k2", "s1"], badges: ["k2": "Running"])]
    }
}

nonisolated struct NumberedSource: SearchSource {
    let id: SourceID = "lib.items"

    func search(_ query: NormalizedQuery, limit: Int) async throws -> [Candidate] {
        (1...12).map { number in
            Candidate(
                itemKey: ItemKey(pluginID: "lib", key: "k\(number)"), title: "Item \(number)",
                icon: .symbol("doc"), match: MatchResult(tier: .exact, score: 0))
        }
    }
}

/// Suggests `x` and a duplicate of `lib:k1`.
final class OtherSuggestingPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "other", displayName: "Other", symbolName: "o.circle", order: 5)

    init(context: PluginContext) {}

    var suggestionSources: [any SuggestionSource] {
        [
            FixedSuggestions(id: "other.x", pluginID: "other", keys: ["x", "y", "z"]),
            FixedSuggestions(id: "other.dup", pluginID: "lib", keys: ["k1"]),
        ]
    }
}

final class BrokenSuggestionsPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "broken", displayName: "Broken", symbolName: "b.circle", order: 0)

    private let gate: Gate
    private let probe: StuckSuggestionsProbe

    init(context: PluginContext) {
        gate = context.services.value(StuckGateKey.self, for: context)
        probe = context.services.value(StuckSuggestionsProbeKey.self, for: context)
    }

    var suggestionSources: [any SuggestionSource] {
        [FailingSuggestions(), StuckSuggestions(gate: gate, probe: probe)]
    }
}

/// Never answers and ignores cancellation until the test opens its gate, like a source stuck in blocking work.
/// It waits on a gate instead of blocking a thread: under `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1` a blocked
/// cooperative thread is not replaced and would stall every other task in the process.
nonisolated struct StuckSuggestions: SuggestionSource {
    let id: SourceID = "stuck.suggestions"
    let gate: Gate
    let probe: StuckSuggestionsProbe

    func suggestions(limit: Int) async throws -> [Candidate] {
        probe.asked.increment()
        await withTaskCancellationHandler {
            await Task.detached { await gate.wait() }.value
        } onCancel: {
            probe.cancelled.open()
        }
        return []
    }
}

/// What the stuck source saw: how often it was asked, and whether the search told it to stop.
nonisolated final class StuckSuggestionsProbe: Sendable {
    let asked = CountLatch()
    let cancelled = Latch()
}

nonisolated enum StuckSuggestionsProbeKey: PluginServiceKey {
    static func make(context: PluginContext) -> StuckSuggestionsProbe { StuckSuggestionsProbe() }
}

/// `lib:kN` has frecency 100 − N; records which keys were asked for.
actor NumberedUsage: UsageRecorder {
    private(set) var requested: [ItemKey] = []
    private(set) var recorded = 0

    func recordUse(of key: ItemKey, queryPrefix: String?, at date: Date) async throws { recorded += 1 }

    func stats(for keys: [ItemKey], queryPrefix: String?) async throws -> [ItemKey: UsageStats] {
        requested.append(contentsOf: keys)
        var result: [ItemKey: UsageStats] = [:]
        for key in keys where key.pluginID == "lib" {
            guard let number = Int(key.key.dropFirst()) else { continue }
            result[key] = UsageStats(
                frecency: Double(100 - number), lastUsedAt: Date(), useCount: 1, queryAssociationCount: 0)
        }
        return result
    }
}

@MainActor
@Suite struct SuggestedSectionTests {
    @Test func suggestionsComeFirstAndRecentlyUsedStaysFullWithoutDuplicates() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        let host = test.makeHost([RecentAndSuggestingPlugin.self])
        await host.start()
        let usage = NumberedUsage()
        let coordinator = SearchCoordinator(host: host, usage: usage)

        let empty = try #require(await coordinator.search(""))
        #expect(empty.sections.map(\.kind) == [.suggested, .recent])
        let suggested = empty.sections[0]
        #expect(suggested.items.map(\.candidate.itemKey.rawValue) == ["lib:k1", "lib:k2", "lib:s1"])
        #expect(suggested.items.map(\.id) == ["suggested|lib:k1", "suggested|lib:k2", "suggested|lib:s1"])
        #expect(suggested.items[1].candidate.badge == "Running")
        #expect(String(localized: suggested.title) == "Suggested")
        let recent = empty.sections[1].items.map(\.candidate.itemKey.key)
        #expect(recent == ["k3", "k4", "k5", "k6", "k7", "k8", "k9", "k10"])
        // Suggestions are never looked up in ranking.sqlite.
        #expect(!(await usage.requested).contains(ItemKey(pluginID: "lib", key: "s1")))
        #expect(await usage.recorded == 0)

        // A typed query has no suggestions.
        let typed = try #require(await coordinator.search("item"))
        #expect(!typed.sections.contains { $0.kind == .suggested })
        await host.stop()
    }

    @Test func pluginsFollowTheSectionOrderAndTheSectionHoldsFive() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        let host = test.makeHost([RecentAndSuggestingPlugin.self, OtherSuggestingPlugin.self])
        await host.start()
        var order: [String] = []
        let coordinator = SearchCoordinator(host: host, usage: NumberedUsage(), sectionOrder: { order })

        let first = try #require(await coordinator.search(""))
        #expect(
            first.sections[0].items.map(\.candidate.itemKey.rawValue) == [
                "lib:k1", "lib:k2", "lib:s1", "other:x", "other:y",
            ])

        order = ["other"]
        let second = try #require(await coordinator.search(""))
        #expect(
            second.sections[0].items.map(\.candidate.itemKey.rawValue) == [
                "other:x", "other:y", "other:z", "lib:k1", "lib:k2",
            ])
        await host.stop()
    }

    @Test func aFailingOrSlowSourceLosesOnlyTheSuggestions() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        // Time moves only when the test advances it: the budget is measured in events, not against the wall clock.
        let clock = TestClock()
        let host = test.makeHost(
            [BrokenSuggestionsPlugin.self, PlainPlugin.self], budget: .milliseconds(50), clock: clock)
        await host.start()
        // Off until the typed query: the deadline of its own source would move the clock too, and only the deadlines
        // of the suggestions are measured here.
        await host.setEnabled(false, for: "plain")
        let stuckGate = test.environment.services.value(
            StuckGateKey.self, for: test.environment.makeContext(for: BrokenSuggestionsPlugin.manifest))
        defer { stuckGate.open() }
        let probe = test.environment.services.value(
            StuckSuggestionsProbeKey.self, for: test.environment.makeContext(for: BrokenSuggestionsPlugin.manifest))
        let coordinator = SearchCoordinator(host: host, usage: SpyUsageRecorder())
        let search = Task { await coordinator.search("") }
        // Both sources are given a deadline; the failing one answers at once, so only the stuck one is still waiting
        // on its deadline. Move the clock until it fires.
        let advancer = Task {
            // Only deadlines within the budget count: a longer one would otherwise be reached by advancing again.
            while await clock.waitForSleepers(1, dueWithin: .milliseconds(50)) { clock.advance(by: .milliseconds(50)) }
            // The wait ended by its guard (an Issue is recorded) or by cancellation. When the guard expired no
            // deadline kept the budget: open the gate so the stuck source answers and the search below cannot hang.
            if !Task.isCancelled { stuckGate.open() }
        }
        let empty = try #require(await search.value)
        advancer.cancel()
        await advancer.value
        #expect(!empty.sections.contains { $0.kind == .suggested })
        // The source that overran was told to stop (the guard of the wait records an Issue if it never was).
        await probe.cancelled.wait("the stuck source to be told to stop")
        // A typed query has no suggestions. The gate is opened first: a regression that asked the stuck source again
        // must end in the count below, not in a search that waits for a deadline nobody advances.
        stuckGate.open()
        await host.setEnabled(true, for: "plain")
        let typed = try #require(await coordinator.search("res"))
        #expect(typed.sections.map(\.id) == ["plain:plain.instant"])
        #expect(probe.asked.count == 1)
        await host.stop()
    }

    /// One source only: with a second one, its deadline could move the clock before this one is asked for.
    @Test func aStuckSourceIsGivenUpAtItsBudgetOnTheInjectedClock() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        let clock = TestClock()
        let host = test.makeHost([BrokenSuggestionsPlugin.self], budget: .milliseconds(50), clock: clock)
        await host.start()
        let stuckGate = test.environment.services.value(
            StuckGateKey.self, for: test.environment.makeContext(for: BrokenSuggestionsPlugin.manifest))
        defer { stuckGate.open() }
        let stuck = host.activeSuggestionSources.filter { $0.source.id == "stuck.suggestions" }
        try #require(stuck.count == 1)
        let answered = Latch()
        let query = Task {
            let results = await host.querySuggestions(stuck, limit: 5)
            answered.open()
            return results
        }
        // A regression that waited for the source it gave up on would keep `query` on the closed gate: give it a
        // bounded time to answer, then end the clock and open the gate so the test fails instead of hanging (a
        // source that then sleeps on the injected clock is woken by the end).
        let unblock = Task {
            if await answered.wait() { return }
            if !Task.isCancelled {
                clock.finish()
                stuckGate.open()
            }
        }
        if await clock.waitForSleepers(1, dueWithin: .milliseconds(50)) {
            clock.advance(by: .milliseconds(50))
        } else {
            // No deadline keeps the budget (an Issue is recorded): end the clock and let the source answer, so the
            // query ends.
            clock.finish()
            stuckGate.open()
        }
        let results = await query.value
        unblock.cancel()
        await unblock.value
        #expect(results.map(\.sourceID) == ["stuck.suggestions"])
        #expect(results.map(\.pluginID) == ["broken"])
        let outcome = try #require(results.first?.outcome)
        switch outcome {
        case .timedOut:
            break
        case .results, .failed, .cancelled:
            Issue.record("the stuck source should be reported as timed out")
        }
        #expect(clock.wokenDeadlines.map(\.offset) == [.milliseconds(50)])
        await host.stop()
    }

    @Test func noSuggestionsMeansNoSection() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        let host = test.makeHost([OtherSuggestingPlugin.self])
        await host.start()
        await host.setEnabled(false, for: "other")
        let coordinator = SearchCoordinator(host: host, usage: SpyUsageRecorder())
        let empty = try #require(await coordinator.search(""))
        #expect(empty.sections.isEmpty)
        await host.stop()
    }
}

#if DEBUG
@Suite struct QAAppActivityTests {
    @Test func activityArgumentsBecomePluginSettingKeys() throws {
        let options = try #require(
            try QAOptions.parse([
                "Lintel", "--qa-activity", "com.example.notes=4", "--qa-activity", "com.example.mail",
            ]))
        #expect(options.appActivity == ["com.example.notes=4", "com.example.mail"])
        #expect(!options.liveAppActivity)
        let settings = AppEnvironment.qaAppActivitySettings(
            [:], activity: options.appActivity, live: options.liveAppActivity)
        #expect(settings["plugins.apps.qaActivity"] == .string("com.example.notes=4,com.example.mail"))
        #expect(settings["plugins.apps.qaLiveActivity"] == .bool(false))
    }

    @Test func hiddenSuggestionsSettingIsAList() throws {
        let options = try QAOptions.parse([
            "--qa-setting", "plugins.apps.suggestions.hidden=com.example.maps,com.example.mail",
        ])
        #expect(
            options?.settings["plugins.apps.suggestions.hidden"]
                == .stringArray(["com.example.maps", "com.example.mail"]))
    }

    @Test func liveActivityIsOffUnlessAsked() throws {
        #expect(
            AppEnvironment.qaAppActivitySettings([:], activity: [], live: false) == [
                "plugins.apps.qaLiveActivity": .bool(false)
            ])
        let live = try #require(try QAOptions.parse(["Lintel", "--qa-activity-live"]))
        #expect(live.liveAppActivity)
        #expect(
            AppEnvironment.qaAppActivitySettings([:], activity: [], live: true) == [
                "plugins.apps.qaLiveActivity": .bool(true)
            ])
    }

    @Test(arguments: ["", "=3", "com.example.a=0", "com.example.a=x", "a,b", "--qa"])
    func rejectsMalformedActivity(_ value: String) {
        #expect(throws: QAOptions.ParseError.invalidValue("--qa-activity", value)) {
            try QAOptions.parse(["Lintel", "--qa-activity", value])
        }
    }
}
#endif

@MainActor
@Suite struct SuggestionKeyboardTests {
    func makeModel(_ test: TestEnvironment) async -> (PanelModel, PluginHost, FakePresenter) {
        let host = test.makeHost([RecentAndSuggestingPlugin.self])
        await host.start()
        let coordinator = SearchCoordinator(host: host, usage: NumberedUsage())
        let model = PanelModel { await coordinator.search($0) }
        let presenter = FakePresenter()
        model.presenter = presenter
        model.panelPresenter = presenter
        model.announce = { _ in }
        return (model, host, presenter)
    }

    @Test func commandNumbersOpenTheNthSuggestion() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        let (model, host, presenter) = await makeModel(test)
        model.show()
        await model.waitForSearch()
        #expect(model.selectedItem?.id == "suggested|lib:k1")
        #expect(model.footerActionLimit == 3)

        #expect(model.performSuggestion(at: 1))
        await model.waitForAction()
        #expect(SuggestionLog.shared.all.contains("open k2"))
        #expect(!model.isVisible)
        #expect(presenter.dismissed == 1)

        // There is no fourth suggestion; Command-6 and later are never suggestions.
        model.show()
        await model.waitForSearch()
        #expect(!model.performSuggestion(at: 3))
        #expect(!model.performSuggestion(at: 5))
        model.moveSelection(by: 4)
        #expect(model.selectedSection?.kind == .recent)
        #expect(model.footerActionLimit == 2)

        // A blank query still shows the section, so Command-n still opens it; a typed one does not.
        model.updateQuery(" ")
        await model.waitForSearch()
        #expect(model.performSuggestion(at: 0))
        await model.waitForAction()
        #expect(SuggestionLog.shared.all.contains("open k1"))
        model.show()
        model.updateQuery("k")
        await model.waitForSearch()
        #expect(!model.performSuggestion(at: 0))
        await host.stop()
    }

    @Test func aTypedQueryLeavesCommandNumbersAlone() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        let (model, host, _) = await makeModel(test)
        model.show()
        await model.waitForSearch()
        model.updateQuery("item")
        await model.waitForSearch()
        #expect(!model.performSuggestion(at: 0))
        #expect(model.isVisible)
        await host.stop()
    }

    @Test func listModeFiltersKeepCommandNumbers() async throws {
        let test = try TestEnvironment()
        defer { test.tearDown() }
        let coordinator = SearchCoordinator(host: test.makeHost([]), usage: SpyUsageRecorder())
        let model = PanelModel { _ in .empty }
        let mode = notesMode(log: ActionLog(), opened: ActionLog())
        model.panelMode = { $0 == "notes" ? mode : nil }
        model.modeSearch = { mode, text, filter in await coordinator.search(mode: mode, raw: text, filter: filter) }
        model.announce = { _ in }
        model.show(mode: .plugin("notes"))
        await model.waitForSearch()
        #expect(!model.performSuggestion(at: 0))
        #expect(model.toggleFilter(at: 0))
    }

    @Test func rowsSpeakTheBadgeKindAndShortcut() {
        let candidate = Candidate(
            itemKey: ItemKey(pluginID: "apps", key: "com.example.chat"), title: "Chat", icon: .symbol("app"),
            match: MatchResult(tier: .exact, score: 0), badge: "Running")
        let item = ResultItem(
            id: "suggested|apps:com.example.chat", candidate: candidate,
            source: SuggestionSourceAdapter(source: FixedSuggestions(id: "x", pluginID: "apps", keys: [])),
            kind: "Suggested")
        #expect(ResultRow.accessibilityValue(item, shortcutNumber: 1) == "Running, Suggested, Command-1")
        #expect(ResultRow.accessibilityValue(item, shortcutNumber: nil) == "Running, Suggested")
    }
}
