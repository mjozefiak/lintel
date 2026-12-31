import Foundation
import Testing

@testable import MeetingsPlugin

/// The gate's own rule, and what keeps a new decision from going around it (LIN-59).
@Suite struct ActionGateTests {
    private let meeting = ActionGate.Meeting(id: 7, uuid: "m")

    @Test(arguments: [
        ActionGate.Scope.card("a"), .meeting(uuid: "m"), .meeting(id: 7), .everyMeeting, .sleep, .off, .quit,
    ])
    func aPressVoidsTheClicksBeforeIt(_ scope: ActionGate.Scope) {
        let gate = ActionGate()
        let click = gate.click("a", revision: "r")
        #expect(gate.current.holds(click, in: meeting))
        gate.press(scope)
        #expect(!gate.current.holds(click, in: meeting))
    }

    @Test(arguments: [ActionGate.Scope.card("b"), .meeting(uuid: "other"), .meeting(id: 8)])
    func aPressAboutSomethingElseLeavesAClick(_ scope: ActionGate.Scope) {
        let gate = ActionGate()
        let click = gate.click("a", revision: "r")
        gate.press(scope)
        #expect(gate.current.holds(click, in: meeting))
    }

    @Test(arguments: [ActionGate.Scope.card("a"), .meeting(uuid: "m"), .meeting(id: 7), .everyMeeting, .sleep])
    func aPressTakesNothingFromALaterClick(_ scope: ActionGate.Scope) {
        let gate = ActionGate()
        gate.press(scope)
        #expect(gate.current.holds(gate.click("a", revision: "r"), in: meeting))
    }

    @Test func switchedOffVoidsUntilItIsOnAgainAndQuitForGood() {
        let gate = ActionGate()
        gate.press(.off)
        let whileOff = gate.click("a", revision: "r")
        #expect(!gate.current.holds(whileOff, in: meeting))
        gate.turnOn()
        #expect(!gate.current.holds(whileOff, in: meeting))
        #expect(gate.current.holds(gate.click("a", revision: "r"), in: meeting))
        gate.press(.quit)
        gate.turnOn()
        #expect(!gate.current.holds(gate.click("a", revision: "r"), in: meeting))
    }

    @Test func theLaterOfTwoClicksOnTheCardAsBothSawItCounts() {
        let gate = ActionGate()
        let first = gate.click("a", revision: "r")
        let other = gate.click("a", revision: "older")
        let second = gate.click("a", revision: "r")
        #expect(!gate.current.isNewest(first))
        #expect(gate.current.isNewest(second) && gate.current.isNewest(other))
    }

    @Test(arguments: [ActionGate.Scope.sleep, .off, .quit])
    func aRemovalIsStoppedByAStopOnly(_ stop: ActionGate.Scope) {
        let gate = ActionGate()
        let undo = gate.pressUndo("a")
        gate.press(.card("a"))
        gate.press(.meeting(uuid: "m"), .everyMeeting)
        #expect(gate.current.mayRemove(undo))
        gate.press(stop)
        gate.turnOn()
        #expect(!gate.current.mayRemove(undo))
    }

    // MARK: Nothing goes around it

    private func code(_ file: URL) throws -> String {
        try String(contentsOf: file, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    private func files(matching pattern: Regex<Substring>) throws -> [String] {
        try TestPaths.meetingsSourceFiles().filter { try code($0).firstMatch(of: pattern) != nil }
            .map(\.lastPathComponent)
    }

    /// One gate per library: a second one would not know the decisions of the first.
    @Test func theLibraryMakesTheOnlyGate() throws {
        #expect(try files(matching: /ActionGate\(\)/) == ["MeetingsLibrary.swift"])
    }

    /// Only these files write action rows or remove meetings. A new one belongs in `theWritesOfADecisionAskForAPress`.
    @Test func actionRowsAndMeetingsAreWrittenInKnownFilesOnly() throws {
        #expect(
            try files(matching: /(?:UPDATE|INSERT INTO|DELETE FROM) meeting_action/)
                == ["MeetingsStore+Actions.swift", "MeetingsStore+SpeakerNames.swift"])
        #expect(
            try files(matching: /DELETE FROM meeting[ "]|deleted_at = |deleteRows\(/)
                == [
                    "MeetingDocument.swift", "MeetingsPrivacy.swift", "MeetingsStore+Trash.swift",
                    "MeetingsStore.swift",
                ])
    }

    /// Every method that writes a card or removes a meeting takes the press of the gate, except these, which no user
    /// decides: detection, a manual card, a click and what a call or a hold ends with, what a launch finds, a
    /// recording that never became a meeting and retention.
    @Test func theWritesOfADecisionAskForAPress() throws {
        let noDecision: Set<String> = [
            "claimDetection", "finishDetection", "settleDetection", "recoverInterruptedDetection", "markActionsSeen",
            "insertManualAction", "clickAction", "holdAction", "cancelHeldAction", "startAction", "startHeldAction",
            "completeAction", "completeLateAction", "actionInvitationOpened", "recordActionCheckpoint", "failAction",
            "finishActionAsDraft", "recoverInterruptedActions", "writeActions", "transition", "purgeTrashed",
            "deleteRows", "deleteMeetings", "applyRetention",
        ]
        // Run inside a method that has a press, or inside a card change, which only `changeAction(press:)` hands out.
        let helpers: Set<String> = [
            "static.chooseActionOwner", "static.setActionReadiness", "static.answerReportedWithdrawal",
            "static.confirmNeededFile", "static.confirmText", "static.confirmChecked", "static.updateEdits",
            "static.confirmNotSent", "static.confirmMergedPeople", "static.answerNoGuests",
            "static.cancelHeldActions",
            // What a click does, and the write every change of a state goes through.
            "static.holdAction", "static.startAction", "static.transition",
        ]
        let writes =
            /writeActions|transition\(|deleteRows\(|Self\.cancelHeldActions\(|UPDATE meeting_action|DELETE FROM meeting[ "]|deleted_at = (?:\?|NULL)/
        var unguarded: [String] = []
        var guarded = 0
        for file in TestPaths.meetingsSourceFiles() {
            let name = file.lastPathComponent
            guard
                [
                    "MeetingDocument.swift", "MeetingsPrivacy.swift", "MeetingsStore+Actions.swift",
                    "MeetingsStore+Trash.swift", "MeetingsStore.swift",
                ].contains(name)
            else { continue }
            // Each method from its `func` to the next one; `static` helpers run inside one of these.
            let source = try code(file).replacing("static func ", with: "func static.")
            for part in source.split(separator: /\n {4}(?:[a-z]+ )*func\s/).dropFirst() {
                let method = String(part.prefix { $0 != "(" && $0 != "<" })
                let body = String(part).components(separatedBy: "\n    }\n")[0]
                guard body.firstMatch(of: writes) != nil else { continue }
                if body.components(separatedBy: "{").first?.contains("press: ActionPress") == true {
                    guarded += 1
                } else if !noDecision.contains(method), !helpers.contains(method) {
                    unguarded.append("\(name): \(method)")
                }
            }
        }
        #expect(unguarded == [])
        // Not vacuous.
        #expect(guarded >= 16, "\(guarded)")
    }
}
