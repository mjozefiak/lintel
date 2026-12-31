import Foundation
import Testing

@testable import LintelApp

/// The release flag of the Start screen (spec `2026-12-23-start-screen`): on by the owner's decision of 2026-12-28.
@Suite struct StartScreenFlagTests {
    @Test func theStartScreenIsReleased() {
        #expect(StartScreenFlag.isReleased)
        #expect(StartScreenFlag.isOn(arguments: ["Lintel"]))
        #expect(StartScreenFlag.isOn(arguments: ["Lintel", "--qa", "--qa-notes", "--qa-voice-notes"]))
        #expect(StartScreenFlag.releasedFeatures(isOn: false).isEmpty)
    }

    @Test func theQAArgumentTurnsItOnAndQAModeWithIt() throws {
        #expect(StartScreenFlag.isOn(arguments: ["Lintel", "--qa-start"]))
        #expect(StartScreenFlag.releasedFeatures(isOn: true) == ["start"])
        #expect(try QAOptions.parse(["Lintel", "--qa-start"]) != nil)
    }
}
