import Foundation

/// The `.ics` files handed to the mail app: each in its own `0700` folder under the temporary directory. A file is
/// deleted after an hour, when the mail app has long read it: while Lintel runs, otherwise at the next launch.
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
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    /// Takes over the files of an earlier run: Lintel may have quit before their hour was over.
    public func resumeDeletions() {
        let folders =
            (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]))
            ?? []
        for folder in folders {
            let created = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate
            let age = created.map { Duration.seconds(now().timeIntervalSince($0)) } ?? Self.lifetime
            delete(folder, after: Self.lifetime - age)
        }
    }

    /// Keeps the folder object alive until the files are gone. A cancelled wait deletes at once.
    private func delete(_ folder: URL, after wait: Duration) {
        Task { [clock] in
            if wait > .zero { try? await clock.sleep(for: wait) }
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
