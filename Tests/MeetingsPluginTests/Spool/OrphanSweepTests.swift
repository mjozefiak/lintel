import Foundation
import Synchronization
import Testing

@testable import MeetingsPlugin

/// A spool that cannot remove anything: the folders stay on "disk".
final class FailingSpool: SpoolMaintenance {
    let existing: Mutex<Set<String>>
    init(existing: Set<String>) { self.existing = Mutex(existing) }
    func removeSpools(forMeetings uuids: [String]) -> [String] { [] }
    func removeSpools(olderThan cutoff: Date, among candidates: Set<String>) -> [String] { [] }
    func hasSpool(forMeeting uuid: String) -> Bool { existing.withLock { $0.contains(uuid) } }
}

/// Deleting a meeting whose audio stays or is in use. Folders no meeting owns: `UnknownSpoolTests`.
@Suite struct SpoolDeletionTests {
    @Test func aFailedSpoolRemovalKeepsTheMeetingAndTheAudio() async throws {
        let rig = try await WindowRig.make(status: .incomplete)
        let spool = FailingSpool(existing: ["meeting-uuid"])
        #expect(throws: MeetingActionError.spoolNotRemoved) { try rig.store.deleteMeeting(rig.meetingID, spool: spool) }
        #expect(try rig.store.loadDocument(id: rig.meetingID) != nil, "rolled back")
        #expect(try rig.store.segmentCount(meetingID: rig.meetingID) == 2)
    }

    @Test func deletingRacesFinishAndTheClaimWins() async throws {
        let rig = try await WindowRig.make(status: .incomplete)
        #expect(try rig.store.claimForFinishing(rig.meetingID))
        #expect(throws: MeetingActionError.active) { try rig.store.deleteMeeting(rig.meetingID, spool: rig.spool) }
        #expect(try rig.store.loadDocument(id: rig.meetingID)?.status == .processing)
        #expect(rig.spool.state.withLock { $0.removedForMeetings }.isEmpty, "the audio is untouched")
    }
}
