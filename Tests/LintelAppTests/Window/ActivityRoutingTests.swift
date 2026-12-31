import Foundation
import LintelKit
import Testing

@testable import DictationPlugin
@testable import LintelApp

private nonisolated struct IdleActivitySource: ActivitySource {
    let pluginID: PluginID

    func days(from first: CalendarDay, to last: CalendarDay) async throws -> [ActivityDay] { [] }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

/// Hands out a source with its own id.
private final class CountingPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "counting", displayName: "Counting", symbolName: "number", order: 1)
    init(context: PluginContext) {}
    var activitySource: (any ActivitySource)? { IdleActivitySource(pluginID: "counting") }
}

private final class PretendingPlugin: LintelPlugin {
    static let manifest = PluginManifest(
        id: "pretending", displayName: "Pretending", symbolName: "theatermasks", order: 2)
    init(context: PluginContext) {}
    var activitySource: (any ActivitySource)? { IdleActivitySource(pluginID: "stranger") }
}

/// Reads the sources of the others through its context, like the Start screen.
private final class StartingPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "starting", displayName: "Starting", symbolName: "house", order: 3)
    let context: PluginContext
    init(context: PluginContext) { self.context = context }
}

/// Spec `2026-12-23-start-screen`, "Numbers": what the shell hands Start through `PluginContext.activitySources`.
@MainActor @Suite struct ActivityRoutingTests {
    @Test func aSourceWithAForeignIdIsDropped() async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let host = rig.makeHost([CountingPlugin.self, PretendingPlugin.self])
        await host.start()
        var reports: [String] = []
        let sources = AppCoordinator.activeActivitySources(host) { reports.append($0) }
        #expect(sources.map(\.pluginID) == ["counting"])
        #expect(reports.count == 1)
        #expect(reports.contains { $0.contains("activity source") && $0.contains("does not match") })
        await host.stop()
    }

    @Test func onlyActivePluginsOfferActivity() async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let coordinator = AppCoordinator(
            environment: rig.environment, pluginTypes: [CountingPlugin.self, StartingPlugin.self],
            registrar: InMemoryHotkeyRegistrar(), occupiedShortcuts: { [] }, launchAtLogin: NoLaunchAtLogin())
        await coordinator.host.start()
        let entry = try #require(coordinator.host.entries.first { $0.manifest.id == "starting" })
        let reader = try #require(entry.plugin as? StartingPlugin)
        #expect(reader.context.activitySources().map(\.pluginID) == ["counting"])
        await coordinator.host.setEnabled(false, for: "counting")
        #expect(reader.context.activitySources().isEmpty)
        await coordinator.host.setEnabled(true, for: "counting")
        #expect(reader.context.activitySources().map(\.pluginID) == ["counting"])
        await coordinator.host.stop()
    }

    /// The plugin names Start by the word the release flag puts in `releasedFeatures`.
    @Test func dictationListensForTheNameOfStart() {
        #expect(DictationNumbers.releaseFeature == StartScreenFlag.feature)
    }
}
