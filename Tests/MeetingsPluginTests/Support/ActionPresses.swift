import Foundation
import LintelKit

@testable import MeetingsPlugin

/// The writes of a decision ask for the press of the library's gate (`ActionGate`). A test of the store alone has no
/// click to void: these press a gate of their own, so its calls stay short. A test where a click waits on the decision
/// goes through the app's own entry, or presses `library.actionGate`.
extension MeetingsStore {
    private var press: ActionPress { ActionGate().press(.everyMeeting) }

    func editActionField(_ uuid: String, field: ActionFieldID, value: ActionValue) throws -> Bool {
        try editActionField(uuid, field: field, value: value, press: press)
    }

    func chooseActionAccount(_ uuid: String, accountID: String) throws -> Bool {
        try chooseActionAccount(uuid, accountID: accountID, press: press)
    }

    func chooseActionOwner(_ uuid: String, owner: String) throws -> Bool {
        try chooseActionOwner(uuid, owner: owner, press: press)
    }

    @discardableResult
    func setActionReadiness(_ uuid: String, _ readiness: ActionReadiness) throws -> Bool {
        try setActionReadiness(uuid, readiness, press: press)
    }

    @discardableResult
    func answerReportedWithdrawal(_ uuid: String) throws -> Bool {
        try answerReportedWithdrawal(uuid, press: press)
    }

    func reopenRevertedAction(_ uuid: String) throws -> Bool { try reopenRevertedAction(uuid, press: press) }

    @discardableResult
    func dismissAction(_ uuid: String, at date: Date) throws -> Bool {
        try dismissAction(uuid, at: date, press: press)
    }

    @discardableResult
    func restoreAction(_ uuid: String, as readiness: ActionReadiness) throws -> Bool {
        try restoreAction(uuid, as: readiness, press: press)
    }

    @discardableResult
    func trash(uuid: String, at now: Date, protected: Set<Int64> = []) throws -> TrashOutcome {
        try trash(uuid: uuid, at: now, protected: protected, press: press)
    }

    @discardableResult
    func trashAll(at: Date, protected: Set<Int64> = []) throws -> TrashAllResult {
        try trashAll(at: at, protected: protected, press: press)
    }

    @discardableResult
    func restore(uuids: [String]) throws -> Set<String> { try restore(uuids: uuids, press: press) }

    func restoreReporting(uuids: [String]) throws -> RestoreResult {
        try restoreReporting(uuids: uuids, press: press)
    }

    func restoreBatch(deletedAt: Date) throws -> Int { try restoreBatch(deletedAt: deletedAt, press: press) }

    @discardableResult
    func deleteMeeting(_ id: Int64, spool: any SpoolMaintenance) throws -> Bool {
        try deleteMeeting(id, spool: spool, press: press)
    }

    func deleteFinishedMeetings(excluding protected: Set<Int64> = []) throws -> [String] {
        try deleteFinishedMeetings(excluding: protected, press: press)
    }

    func deleteAll() throws { try deleteAll(press: press) }
}
