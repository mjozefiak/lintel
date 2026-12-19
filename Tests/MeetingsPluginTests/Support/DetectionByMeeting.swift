import Foundation

@testable import MeetingsPlugin

/// The detection of one meeting for tests that are not about who holds it: they name the meeting, and the claim it has
/// in this store is used. Without one the claim is one nobody holds.
extension MeetingsStore {
    func beginDetection(_ meetingID: Int64) throws -> ActionsStatus? { try claimDetection(meetingID)?.previous }

    func finishDetection(
        _ meetingID: Int64, actions: [DetectedAction], writer: String, promptVersion: String, at date: Date
    ) throws -> [String]? {
        try finishDetection(
            heldClaim(meetingID), actions: actions, writer: writer, promptVersion: promptVersion, at: date)
    }

    @discardableResult
    func settleDetection(_ meetingID: Int64, as settlement: DetectionSettlement) throws -> Bool {
        try settleDetection(heldClaim(meetingID), as: settlement) != nil
    }

    private func heldClaim(_ meetingID: Int64) throws -> DetectionClaim {
        var id = UUID()
        if case .claimed(let held) = detectionHolds.withLock({ $0[meetingID] }) { id = held }
        let document = MeetingDocument(
            id: meetingID, uuid: "", startedAt: .now, durationMs: 0, title: nil, status: .ready, speakerMode: .none,
            audioState: .deleted, notesMarkdown: nil, notesStatus: .none, notesDroppedCount: 0, speakers: [],
            segments: [])
        return DetectionClaim(
            id: id, meetingID: meetingID, uuid: "", previous: .none, document: document,
            notes: try read { try Self.notesIdentity(meetingID, in: $0) }
                ?? NotesIdentity(status: NotesStatus.none.rawValue))
    }
}
