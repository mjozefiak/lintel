import Foundation

/// Audio folders whose recording nothing knows, kept aside for at least thirty days before they are deleted (owner
/// decision 2026-12-23), longer when the app is rarely open. One rule for meetings and voice notes. The folders stay encrypted, as they were written.
///
/// A folder is moved from `Spool/<uuid>` to `SetAside/<uuid>~<set aside>~<last look>~<kept>` (seconds): the record
/// is part of the name, so every change of it is one atomic rename, and file dates are never read here.
///
/// One reading of the clock never decides the deadline: `kept` grows only when a pass looks at the folder, by the
/// time since the last look and by `step` at most, and the folder goes when both `kept` and the time since it was
/// set aside have reached `retention`. A look that finds the clock more than `slip` before the last look, or before
/// the day the folder was set aside, starts the thirty days again. A move of the clock forwards that no look can
/// tell from a long break (it was behind when the folder was set aside, and is right again) can still cost up to a
/// week (`step`); jumps back of more than `slip` cost nothing on top of that.
public struct SetAsideAudio: Sendable {
    public static let folderName = "SetAside"
    public static let retention: TimeInterval = 30 * 24 * 60 * 60
    /// The most one look adds.
    public static let step: TimeInterval = 7 * 24 * 60 * 60
    /// How far back a clock may be corrected without starting the thirty days again.
    public static let slip: TimeInterval = 24 * 60 * 60
    private static let separator: Character = "~"

    public struct Entry: Equatable, Sendable {
        /// The folder's name in `SetAside`.
        public let folder: String
        /// The recording, lower-case.
        public let uuid: String
        /// `nil` when the name cannot be read: such a folder is never deleted for its age.
        fileprivate let record: Record?
        /// Tells apart two folders of one recording.
        fileprivate let tie: String?

        public var setAsideAt: Date? { record.map { Date(timeIntervalSince1970: TimeInterval($0.setAside)) } }

        public func isExpired(at now: Date) -> Bool {
            guard let record, let setAsideAt else { return false }
            return TimeInterval(record.kept) >= SetAsideAudio.retention
                && now.timeIntervalSince(setAsideAt) >= SetAsideAudio.retention
        }
    }

    /// Seconds since 1970, except `kept`, which is a duration.
    fileprivate struct Record: Equatable, Sendable {
        var setAside: Int64
        var seen: Int64
        var kept: Int64
    }

    public let root: URL
    private let spool: SpoolStorage
    /// Writes the date a folder that comes back counts as last written. Replaced in a test.
    package var stamp: @Sendable (URL, Date) throws -> Void = { folder, date in
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: folder.path)
    }

    public init(pluginDirectory: URL, spool: SpoolStorage) {
        root = pluginDirectory.appending(path: Self.folderName, directoryHint: .isDirectory)
        self.spool = spool
    }

    /// Moves `Spool/<uuid>` aside. It stays where it is when this throws.
    public func take(_ uuid: String, at now: Date) throws {
        guard let parsed = UUID(uuidString: uuid) else { return }
        let fileManager = FileManager.default
        guard !isLink(root) else { throw SpoolError.ioFailure(errno: ELOOP) }
        try fileManager.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let seconds = Int64(now.timeIntervalSince1970)
        let record = Record(setAside: seconds, seen: seconds, kept: 0)
        var name = Self.name(SpoolStorage.name(of: parsed), record, tie: nil)
        if fileManager.fileExists(atPath: url(name).path) {
            name = Self.name(SpoolStorage.name(of: parsed), record, tie: UUID().uuidString)
        }
        try fileManager.moveItem(at: spool.directory(for: parsed), to: url(name))
    }

    /// The folders set aside: real folders whose name starts with a recording's uuid. None through a link in place
    /// of `SetAside`.
    public func entries() -> [Entry] {
        guard !isLink(root) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            let parts = name.split(separator: Self.separator, omittingEmptySubsequences: false).map(String.init)
            guard let first = parts.first, let uuid = UUID(uuidString: first), isRealDirectory(name) else {
                return nil
            }
            var record: Record?
            if parts.count >= 4, let setAside = Int64(parts[1]), let seen = Int64(parts[2]), let kept = Int64(parts[3])
            {
                record = Record(setAside: setAside, seen: seen, kept: kept)
            }
            return Entry(
                folder: name, uuid: SpoolStorage.name(of: uuid), record: record,
                tie: parts.count > 4 ? parts[4] : nil)
        }
    }

    /// Counts the time since the last look and writes it into the folder's name. Returns the folder as it is on the
    /// disk afterwards.
    public func looked(at entry: Entry, now: Date) -> Entry {
        guard var record = entry.record else { return entry }
        let seconds = Int64(now.timeIntervalSince1970)
        // In `Double`, so a number read from a damaged name cannot overflow.
        if Double(seconds) < Double(max(record.seen, record.setAside)) - Self.slip {
            record = Record(setAside: seconds, seen: seconds, kept: 0)
        } else {
            let passed = min(max(0, Double(seconds) - Double(record.seen)), Self.step)
            let limit = Int64(Self.retention)
            record.kept = min(min(max(0, record.kept), limit) + Int64(passed), limit)
            record.seen = seconds
        }
        let name = Self.name(entry.uuid, record, tie: entry.tie)
        guard name != entry.folder,
            (try? FileManager.default.moveItem(at: url(entry.folder), to: url(name))) != nil
        else { return entry }
        return Entry(folder: name, uuid: entry.uuid, record: record, tie: entry.tie)
    }

    public func remove(_ entry: Entry) -> Bool {
        (try? FileManager.default.removeItem(at: url(entry.folder))) != nil
    }

    /// Back to `Spool/<uuid>`, for a recording the database knows again. It counts as written `now`, so a rule that
    /// goes by that date (an interrupted meeting's `orphanAudioDays`) starts again. It stays aside when the date
    /// cannot be written or the folder in `Spool` exists.
    public func putBack(_ entry: Entry, now: Date) -> Bool {
        guard let parsed = UUID(uuidString: entry.uuid), (try? stamp(url(entry.folder), now)) != nil else {
            return false
        }
        return (try? FileManager.default.moveItem(at: url(entry.folder), to: spool.directory(for: parsed))) != nil
    }

    private static func name(_ uuid: String, _ record: Record, tie: String?) -> String {
        let parts = [uuid, "\(record.setAside)", "\(record.seen)", "\(record.kept)"] + (tie.map { [$0] } ?? [])
        return parts.joined(separator: String(separator))
    }

    private func url(_ folder: String) -> URL {
        root.appending(path: folder, directoryHint: .isDirectory)
    }

    private func isLink(_ url: URL) -> Bool {
        // `path` without the trailing slash, which would follow the link.
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeSymbolicLink
    }

    private func isRealDirectory(_ folder: String) -> Bool {
        guard let values = try? url(folder).resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}
