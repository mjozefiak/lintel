import CryptoKit
import Foundation
import LintelAudio

extension SpoolStorage: SpoolMaintenance {}

extension MeetingKeys {
    /// The key of one spool file, derived from `master` with `info = "spool/<uuid>/<track>/<salt hex>"`.
    func spoolKey(meeting: UUID, track: SpoolTrack, salt: Data) -> SymmetricKey {
        master.spoolKey(meeting: meeting, track: track, salt: salt)
    }
}

extension SpoolWriter {
    static func create(
        in storage: SpoolStorage, meeting: UUID, track: SpoolTrack, keys: MeetingKeys,
        minimumFreeBytes: Int64 = SpoolFormat.minimumFreeBytes,
        freeSpace: FreeSpaceProvider = { try SpoolStorage.systemFreeSpace(at: $0) },
        write: @escaping WriteFunction = SpoolWriter.systemWrite
    ) throws -> SpoolWriter {
        try create(
            in: storage, meeting: meeting, track: track, keys: keys.master, minimumFreeBytes: minimumFreeBytes,
            freeSpace: freeSpace, write: write)
    }

    static func createPair(
        in storage: SpoolStorage, meeting: UUID, keys: MeetingKeys,
        minimumFreeBytes: Int64 = SpoolFormat.minimumFreeBytes,
        freeSpace: FreeSpaceProvider = { try SpoolStorage.systemFreeSpace(at: $0) },
        write: @escaping WriteFunction = SpoolWriter.systemWrite
    ) throws -> (mic: SpoolWriter, system: SpoolWriter) {
        try createPair(
            in: storage, meeting: meeting, keys: keys.master, minimumFreeBytes: minimumFreeBytes,
            freeSpace: freeSpace, write: write)
    }
}

extension SpoolReader {
    convenience init(
        file url: URL, meeting: UUID, track: SpoolTrack, keys: MeetingKeys, requireCleanEnd: Bool = false
    ) throws {
        try self.init(file: url, meeting: meeting, track: track, keys: keys.master, requireCleanEnd: requireCleanEnd)
    }
}
