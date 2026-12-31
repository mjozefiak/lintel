import Foundation
import LintelKit
import Synchronization
import Testing

@testable import LintelApp

/// A source without actions; only its id matters here.
nonisolated private struct IdleActionSource: ActionSource {
    struct NoSuchAction: Error {}

    let pluginID: PluginID
    let detectorName = "This Mac"

    func actions(for note: NoteKey) async throws -> [ActionItem] { [] }
    func inbox(after: ActionKey?, limit: Int) async throws -> [ActionItem] { [] }
    func waitingCount() async -> Int { 0 }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem {
        throw NoSuchAction()
    }
    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws -> ActionItem { throw NoSuchAction() }
    func chooseAccount(_ key: ActionKey, _ accountID: String) async throws -> ActionItem { throw NoSuchAction() }
    func choices(_ key: ActionKey, field: ActionFieldID, query: String) async throws -> [ActionChoice] { [] }
    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        throw NoSuchAction()
    }
    func undo(_ key: ActionKey) async throws {}
    func dismiss(_ key: ActionKey) async throws {}
    func restore(_ key: ActionKey) async throws {}
    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        throw NoSuchAction()
    }
    func copyText(_ key: ActionKey) async throws {}
    func sendToAutomation(_ key: ActionKey, webhook: String, revision: String) async throws -> ActionState {
        throw NoSuchAction()
    }
    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem { throw NoSuchAction() }
    func markSeen(_ note: NoteKey) async {}
    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus { .none }
    func retryDetection(for note: NoteKey) async throws {}
}

/// Owns the id `acting` and hands out a source with its own id, a second one with the same id and one with a
/// stranger's.
private final class ActingPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "acting", displayName: "Acting", symbolName: "bolt", order: 1)
    init(context: PluginContext) {}
    var actionSources: [any ActionSource] {
        ["acting", "acting", "stranger"].map { IdleActionSource(pluginID: $0) }
    }
}

/// Reads the sources of the others through its context, like the Notes section.
private final class ReadingPlugin: LintelPlugin {
    static let manifest = PluginManifest(id: "reading", displayName: "Reading", symbolName: "book", order: 2)
    let context: PluginContext
    init(context: PluginContext) { self.context = context }
}

/// Spec `2026-12-09-post-meeting-actions`: what the shell hands the Notes section through
/// `PluginContext.actionSources`.
@MainActor @Suite struct ActionRoutingTests {
    @Test func theSourcesOfActivePluginsAreHandedOverAndMismatchedOnesDropped() async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let host = rig.makeHost([ActingPlugin.self])
        await host.start()
        var reports: [String] = []
        let sources = AppCoordinator.activeActionSources(host) { reports.append($0) }
        #expect(sources.map(\.pluginID) == ["acting"])
        #expect(reports.count == 2)
        #expect(reports.contains { $0.contains("action source") && $0.contains("does not match") })
        #expect(reports.contains { $0.contains("action source") && $0.contains("duplicate") })
        await host.stop()
    }

    @Test func aPluginReachesThemThroughItsContextOnlyWhileTheirOwnerIsActive() async throws {
        let rig = try TestEnvironment()
        defer { rig.tearDown() }
        let coordinator = AppCoordinator(
            environment: rig.environment, pluginTypes: [ActingPlugin.self, ReadingPlugin.self],
            registrar: InMemoryHotkeyRegistrar(), occupiedShortcuts: { [] }, launchAtLogin: NoLaunchAtLogin())
        await coordinator.host.start()
        let entry = try #require(coordinator.host.entries.first { $0.manifest.id == "reading" })
        let reader = try #require(entry.plugin as? ReadingPlugin)
        #expect(reader.context.actionSources().map(\.pluginID) == ["acting"])
        await coordinator.host.setEnabled(false, for: "acting")
        #expect(reader.context.actionSources().isEmpty)
        await coordinator.host.setEnabled(true, for: "acting")
        #expect(reader.context.actionSources().map(\.pluginID) == ["acting"])
        await coordinator.host.stop()
    }
}
