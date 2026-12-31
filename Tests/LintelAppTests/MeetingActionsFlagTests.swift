import Foundation
import Testing

@testable import LintelApp
@testable import MeetingsPlugin

/// The try-out switch of post-meeting actions: off without its argument, and nothing for a release.
@Suite struct MeetingActionsFlagTests {
    @Test func onlyItsOwnArgumentTurnsItOn() throws {
        #expect(!MeetingActionsFlag.isOn(arguments: ["Lintel"]))
        #expect(!MeetingActionsFlag.isOn(arguments: ["Lintel", "--qa", "--qa-notes", "--qa-voice-notes"]))
        #expect(MeetingActionsFlag.releasedFeatures(isOn: false).isEmpty)
        #expect(MeetingActionsFlag.isOn(arguments: ["Lintel", "--qa-actions"]))
        #expect(MeetingActionsFlag.releasedFeatures(isOn: true) == ["meetingactions"])
        // The plugin asks for the same name.
        #expect(MeetingActionsFlag.feature == MeetingsPlugin.actionsFeature)
        #expect(try QAOptions.parse(["Lintel", "--qa-actions"]) != nil)
    }

    @Test func theRealAppsNeedASecondArgumentBesideTheFirst() throws {
        #expect(try #require(try QAOptions.parse(["Lintel", "--qa-actions"])).actionsLive == false)
        #expect(try #require(try QAOptions.parse(["Lintel", "--qa"])).actionsLive == false)
        #expect(QAOptions().actionsLive == false)
        let live = try QAOptions.parse(["Lintel", "--qa-actions-live", "--qa-actions"])
        #expect(try #require(live).actionsLive)
        #expect(throws: QAOptions.ParseError.self) { try QAOptions.parse(["Lintel", "--qa-actions-live"]) }
    }

    /// A release build takes neither argument: the flag reads them in DEBUG only, and only QA mode builds the hubs.
    @Test func aReleaseBuildHasNoWayIn() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/LintelApp")
        let flag = try String(contentsOf: sources.appending(path: "MeetingActionsFlag.swift"), encoding: .utf8)
        #expect(flag.contains("#if DEBUG\n        return arguments.contains(qaArgument)\n        #else\n"))
        #expect(flag.components(separatedBy: "arguments.contains").count == 2)
        #expect(!flag.contains("isReleased"))
        let environment = try String(contentsOf: sources.appending(path: "AppEnvironment.swift"), encoding: .utf8)
        let qa = try #require(environment.range(of: "#if DEBUG\n    static func qa("))
        let choice = try #require(environment.range(of: "options.actionsLive"))
        let end = try #require(environment.range(of: "#endif", range: qa.upperBound..<environment.endIndex))
        #expect(qa.upperBound < choice.lowerBound && choice.upperBound < end.lowerBound)
    }
}
