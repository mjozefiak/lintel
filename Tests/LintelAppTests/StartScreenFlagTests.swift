import Foundation
import Testing

@testable import LintelApp

/// The release flag of the Start screen (spec `2026-12-23-start-screen`): off until the owner turns it on.
@Suite struct StartScreenFlagTests {
    @Test func theStartScreenIsNotReleased() {
        #expect(StartScreenFlag.isReleased == false)
        #expect(StartScreenFlag.isOn(arguments: ["Lintel"]) == false)
        #expect(StartScreenFlag.isOn(arguments: ["Lintel", "--qa", "--qa-notes", "--qa-voice-notes"]) == false)
        #expect(StartScreenFlag.releasedFeatures(isOn: false).isEmpty)
    }

    @Test func theQAArgumentTurnsItOnAndQAModeWithIt() throws {
        #expect(StartScreenFlag.isOn(arguments: ["Lintel", "--qa-start"]))
        #expect(StartScreenFlag.releasedFeatures(isOn: true) == ["start"])
        #expect(try QAOptions.parse(["Lintel", "--qa-start"]) != nil)
    }
}
