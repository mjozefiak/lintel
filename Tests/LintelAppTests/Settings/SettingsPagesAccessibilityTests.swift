import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import LintelApp

/// LIN-147, step 1b: on every page in Lintel's own container each switch and button has a name and takes the press
/// on the same element, and each section title is a heading.
@MainActor
@Suite("Settings pages accessibility", .serialized)
struct SettingsPagesAccessibilityTests {
    @Test func general() async throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let controller = UpdateController(
            facts: UpdaterStartPolicyTests.facts(), settings: InMemorySettingsStore(),
            runningVersion: "0.1.0-beta.1", makeChecker: { UpdateControllerTests.FakeChecker() })
        controller.startIfAllowed()
        let updates = UpdatesSettingsModel(version: "0.1.0-beta.1", build: "7", controller: controller)
        let pane = GeneralPane(
            hotkeys: HotkeyService(
                registrar: InMemoryHotkeyRegistrar(), settings: env.settings, readOccupied: { [] }),
            settings: AppSettings(store: env.settings), launchAtLogin: InMemoryLaunchAtLogin(), updates: updates)
        let read = await PaneAccessibility.read(pane) { $0.pressable.contains("Check for updates now") }
        #expect(read.broken == [])
        for name in [
            "Open at login", "Show icon in the Dock", "Text size", "Check for updates automatically",
            "Include beta versions", "Download and install updates automatically", "Check for updates now",
        ] {
            #expect(read.pressable.contains(name), "\(name) in \(read.pressable)")
        }
        #expect(read.headings == ["Basics", "Updates"])
    }

    @Test func features() async throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let host = env.makeHost([PlainFeaturePlugin.self, OtherFeaturePlugin.self, ThirdFeaturePlugin.self])
        await host.start()
        let pane = FeaturesPane(host: host, settings: AppSettings(store: env.settings)) {}
        let read = await PaneAccessibility.read(pane) { $0.headings.contains("Result order") }
        #expect(read.broken == [])
        for name in ["Plain", "Other", "Third"] {
            #expect(read.pressable.contains { $0.contains(name) }, "\(name) in \(read.pressable)")
        }
        #expect(read.headings == ["Result order"])
    }

    @Test func permissions() async throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let host = env.makeHost([ListeningPlugin.self, PastingPlugin.self])
        await host.start()
        let reader = FakePermissionsReader()
        reader.answers = [.accessibility: .denied, .microphone: .notDetermined]
        let pane = PermissionsPane(model: PermissionsModel(host: host, reader: reader) { _ in })
        let read = await PaneAccessibility.read(pane) { $0.pressable.contains("Check Again") }
        #expect(read.broken == [])
        #expect(read.pressable.contains("Allow Microphone"))
        #expect(read.pressable.contains("Open System Settings"))
        // Each permission's name is a heading, as before the new container.
        #expect(read.headings.contains("Accessibility"))
        #expect(read.headings.contains("Microphone"))
    }

    @Test func advanced() async throws {
        let pane = AdvancedPane(controls: AdvancedControls(usage: InMemoryUsageRecorder(), version: "1.0") {})
        let read = await PaneAccessibility.read(pane) { $0.pressable.contains("About…") }
        #expect(read.broken == [])
        #expect(read.pressable == ["Reset Ranking…", "Show Again", "About…"])
    }
}
