import Foundation
import LintelAudio

extension SpoolStorage: SpoolMaintenance {}

extension SpoolWriter {
    static func create(
        in storage: SpoolStorage, meeting: UUID, track: SpoolTrack, keys: MeetingKeys,
        minimumFreeBytes: Int64 = SpoolFormat.minimumFreeBytes,
        freeSpace: FreeSpaceProvider = { try SpoolStorage.systemFreeSpace(at: $0) }
    ) throws -> SpoolWriter {
        try create(
            in: storage, meeting: meeting, track: track, keys: keys.master, minimumFreeBytes: minimumFreeBytes,
            freeSpace: freeSpace)
    }

    static func createPair(
        in storage: SpoolStorage, meeting: UUID, keys: MeetingKeys,
        minimumFreeBytes: Int64 = SpoolFormat.minimumFreeBytes,
        freeSpace: FreeSpaceProvider = { try SpoolStorage.systemFreeSpace(at: $0) }
    ) throws -> (mic: SpoolWriter, system: SpoolWriter) {
        try createPair(
            in: storage, meeting: meeting, keys: keys.master, minimumFreeBytes: minimumFreeBytes,
            freeSpace: freeSpace)
    }
}

extension SpoolReader {
    convenience init(
        file url: URL, meeting: UUID, track: SpoolTrack, keys: MeetingKeys, requireCleanEnd: Bool = false
    ) throws {
        try self.init(file: url, meeting: meeting, track: track, keys: keys.master, requireCleanEnd: requireCleanEnd)
    }
}
