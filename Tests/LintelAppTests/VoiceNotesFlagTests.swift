import Foundation
import LintelKit
import Testing

@testable import LintelApp

/// The release flag of voice notes (spec `2026-12-23-voice-notes`, "Phasing"): off until its phase 12.
@Suite struct VoiceNotesFlagTests {
    private func ids(_ plugins: [any LintelPlugin.Type]) -> [String] {
        plugins.map { $0.manifest.id.rawValue }
    }

    @Test func voiceNotesAreNotReleased() {
        #expect(VoiceNotesFlag.isReleased == false)
        #expect(VoiceNotesFlag.isOn(arguments: ["Lintel"]) == false)
        #expect(VoiceNotesFlag.isOn(arguments: ["Lintel", "--qa", "--qa-notes"]) == false)
        #expect(VoiceNotesFlag.releasedFeatures(isOn: false).isEmpty)
        #expect(!ids(PluginRegistry.all).contains("voicenotes"))
    }

    @Test func theQAArgumentTurnsItOnAndQAModeWithIt() throws {
        #expect(VoiceNotesFlag.isOn(arguments: ["Lintel", "--qa-voice-notes"]))
        #expect(VoiceNotesFlag.releasedFeatures(isOn: true) == ["voicenotes"])
        #expect(try QAOptions.parse(["Lintel", "--qa-voice-notes"]) != nil)
    }

    @Test func onlyTheFlagDecidesTheRegistration() {
        let off = ids(PluginRegistry.plugins(voiceNotes: false))
        let on = ids(PluginRegistry.plugins(voiceNotes: true))
        #expect(on == off + ["voicenotes"])
        #expect(Set(on).count == on.count)
    }
}
