import Foundation

/// The `.ics` files handed to the mail app: each in its own `0700` folder under the temporary directory, deleted after
/// an hour, when the mail app has long read it.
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
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        for directory in [root, folder] {
            try files.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        delete(folder, after: Self.lifetime)
        let file = folder.appending(path: Self.fileName)
        try contents.write(to: file, options: .withoutOverwriting)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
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
