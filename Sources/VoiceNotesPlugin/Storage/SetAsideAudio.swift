import Foundation
import LintelAudio

/// Audio folders with neither a row nor a tombstone, kept aside for thirty days before they are deleted (spec
/// "Audio without a row", owner decision 2026-12-23). They stay encrypted, as they were written.
///
/// A folder is moved from `Spool/<uuid>` to `SetAside/<uuid>~<seconds since 1970>`: the date it was set aside is
/// part of the name, so the move and the record of it are one atomic rename. File dates are never read here. Not the
/// `Spool.orphaned-<date>` folders, which hold the audio of a lost database and are never deleted.
struct SetAsideAudio {
    static let folderName = "SetAside"
    static let retention: TimeInterval = 30 * 24 * 60 * 60
    private static let separator: Character = "~"

    struct Entry: Equatable {
        /// The folder's name in `SetAside`.
        let folder: String
        /// The recording, lower-case.
        let uuid: String
        /// `nil` when it cannot be read from the name: such a folder is never deleted for its age.
        let setAsideAt: Date?

        /// `false` also for a date in the future, which a clock that went back gives.
        func isExpired(at now: Date) -> Bool {
            guard let setAsideAt else { return false }
            return now.timeIntervalSince(setAsideAt) >= SetAsideAudio.retention
        }
    }

    let root: URL
    private let spool: SpoolStorage

    init(pluginDirectory: URL, spool: SpoolStorage) {
        root = pluginDirectory.appending(path: Self.folderName, directoryHint: .isDirectory)
        self.spool = spool
    }

    /// Moves `Spool/<uuid>` aside. It stays where it is when this throws.
    func take(_ uuid: String, at now: Date) throws {
        guard let parsed = UUID(uuidString: uuid) else { return }
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = "\(SpoolStorage.name(of: parsed))\(Self.separator)\(Int64(now.timeIntervalSince1970))"
        var target = root.appending(path: name, directoryHint: .isDirectory)
        if fileManager.fileExists(atPath: target.path) {
            target = root.appending(path: "\(name)\(Self.separator)\(UUID().uuidString)", directoryHint: .isDirectory)
        }
        try fileManager.moveItem(at: spool.directory(for: parsed), to: target)
    }

    /// The folders set aside: real folders whose name starts with a recording's uuid.
    func entries() -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            let parts = name.split(separator: Self.separator, omittingEmptySubsequences: false)
            guard let first = parts.first, let uuid = UUID(uuidString: String(first)), isRealDirectory(name) else {
                return nil
            }
            let seconds = parts.count > 1 ? Int64(parts[1]) : nil
            return Entry(
                folder: name, uuid: SpoolStorage.name(of: uuid),
                setAsideAt: seconds.map { Date(timeIntervalSince1970: TimeInterval($0)) })
        }
    }

    func remove(_ entry: Entry) -> Bool {
        (try? FileManager.default.removeItem(at: url(entry.folder))) != nil
    }

    /// Back to `Spool/<uuid>`, for a recording the database knows again. It stays aside when that folder exists.
    func putBack(_ entry: Entry) -> Bool {
        guard let parsed = UUID(uuidString: entry.uuid) else { return false }
        return (try? FileManager.default.moveItem(at: url(entry.folder), to: spool.directory(for: parsed))) != nil
    }

    private func url(_ folder: String) -> URL {
        root.appending(path: folder, directoryHint: .isDirectory)
    }

    private func isRealDirectory(_ folder: String) -> Bool {
        guard let values = try? url(folder).resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}
