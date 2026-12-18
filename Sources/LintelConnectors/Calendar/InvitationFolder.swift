import Foundation

/// The `.ics` files handed to the mail app: each in its own `0700` folder under the temporary directory. A file is
/// deleted after an hour, when the mail app has long read it: while Lintel runs, otherwise at the next launch.
/// Deleting never takes anything but the file `write` names and its folder once that is empty.
public actor InvitationFolder {
    static let lifetime: Duration = .seconds(3600)
    static let fileName = "invite.ics"

    private let root: URL
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date

    public init(
        root: URL = FileManager.default.temporaryDirectory.appending(
            path: "lintel-invitations", directoryHint: .isDirectory),
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.root = root
        self.clock = clock
        self.now = now
    }

    func write(_ contents: Data) throws -> URL {
        let files = FileManager.default
        let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: owner)
        // `createDirectory` accepts what is already there: a link would take the files elsewhere, and a mode stays.
        guard try files.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileWriteUnknown)
        }
        try files.setAttributes(owner, ofItemAtPath: root.path)
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: owner)
        delete(folder, after: Self.lifetime)
        let file = folder.appending(path: Self.fileName)
        try contents.write(to: file, options: .withoutOverwriting)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    /// Deletes a file nobody will read, without waiting for its hour.
    func discard(_ file: URL) {
        Self.remove(file.deletingLastPathComponent())
    }

    /// Takes over the files of an earlier run: Lintel may have quit before their hour was over. Only the file `write`
    /// names, in a folder named as it names one, is taken. Whatever else is there, or cannot be read, stays.
    public func resumeDeletions() {
        // A link in the place of the root would lead into a folder that is not Lintel's.
        guard Self.type(of: root) == .typeDirectory,
            let names = try? FileManager.default.contentsOfDirectory(atPath: root.path)
        else { return }
        for name in names {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard Self.isInvitation(folder, named: name),
                let created = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate
            else { continue }
            delete(folder, after: Self.lifetime - .seconds(now().timeIntervalSince(created)))
        }
    }

    /// A real folder with a UUID as `write` spells it, holding a real file of the name `write` gives it. The name is
    /// looked for in the listing, because a lookup by path also finds another spelling on a case-insensitive disk.
    private static func isInvitation(_ folder: URL, named name: String) -> Bool {
        UUID(uuidString: name)?.uuidString == name && type(of: folder) == .typeDirectory
            && (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.contains(fileName) == true
            && type(of: folder.appending(path: fileName)) == .typeRegular
    }

    /// What is at the path itself: a link is not followed.
    private static func type(of url: URL) -> FileAttributeType? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
    }

    /// Not a recursive removal: `rmdir` keeps a folder that holds anything else.
    private static func remove(_ folder: URL) {
        guard type(of: folder) == .typeDirectory else { return }
        unlink(folder.appending(path: fileName).path)
        rmdir(folder.path)
    }

    /// An overdue file goes at once, and so does one whose wait is cancelled.
    private func delete(_ folder: URL, after wait: Duration) {
        guard wait > .zero else { return Self.remove(folder) }
        Task { [clock] in
            try? await clock.sleep(for: wait)
            Self.remove(folder)
        }
    }
}
