import Foundation

/// The environment of a provider child: only the descriptor's allowlist, its fixed variables and a fixed `PATH`.
/// Everything else the app has, including any other `CLAUDE_*` or `ANTHROPIC_*`, stays behind.
enum ProviderEnvironment {
    static let fixedPath = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

    static func make(from source: [String: String], allowlist: [String], fixed: [String: String]) -> [String: String] {
        var environment: [String: String] = ["PATH": fixedPath]
        for name in allowlist {
            if let value = source[name], !value.isEmpty, !value.contains("\0") { environment[name] = value }
        }
        return environment.merging(fixed) { _, fixedValue in fixedValue }
    }
}

/// A new, empty working directory (mode 0700) for one process, in one folder per consumer in the system's temporary
/// directory: no folder above it holds the account name, as the home folder's path does, or a project's `.claude/`,
/// `.mcp.json` or `CLAUDE.md`.
struct ProviderWorkspace {
    /// The name the caches directory's workspaces of earlier versions have.
    static let cachesPrefix = "provider-"
    let url: URL

    /// The folder of one consumer's working directories. A hash of the consumer's caches directory (FNV-1a) keeps the
    /// sweep of one consumer, or of a QA build, away from another's running one.
    static func folderName(for cachesDirectory: URL) -> String {
        let hash = cachesDirectory.path.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
            ($0 ^ UInt64($1)) &* 0x100_0000_01b3
        }
        return "lintel-provider-" + String(hash, radix: 16)
    }

    /// Makes `folder` when it is not there (the system may remove it while the app runs), and the run's directory in
    /// it. Anything else in the folder's place ends the run: a link, a file, another user's or a wider mode.
    static func make(in folder: URL) throws -> ProviderWorkspace {
        if mkdir(folder.path, 0o700) == 0 {
            chmod(folder.path, 0o700)  // Whatever the umask took away.
        } else if errno != EEXIST {
            throw ProviderError.launchFailed
        }
        guard isOwnFolder(folder) else { throw ProviderError.launchFailed }
        let url = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            return ProviderWorkspace(url: url)
        } catch {
            throw ProviderError.launchFailed
        }
    }

    /// Whether `folder` itself, not what a link points to, is a directory of this user with mode 0700.
    static func isOwnFolder(_ folder: URL) -> Bool {
        var info = stat()
        // Without a trailing slash, which would follow a link.
        guard lstat(folder.path, &info) == 0 else { return false }
        return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid() && info.st_mode & 0o777 == 0o700
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    /// The names in one directory; none when it cannot be read.
    static func names(in directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    /// Removes the directories a crash left behind: all of `folder`, and in the caches directory those of earlier
    /// versions. Only these two directories are read, never the temporary directory itself.
    static func sweep(
        folder: URL, caches: URL, names: @Sendable (URL) async -> [String]
    ) async {
        if isOwnFolder(folder) {
            for name in await names(folder) {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
        for name in await names(caches) where name.hasPrefix(cachesPrefix) {
            try? FileManager.default.removeItem(at: caches.appending(path: name))
        }
    }
}
