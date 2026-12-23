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

/// A new, empty working directory (mode 0700) for one process, in the system's temporary directory: no folder above
/// it holds the account name, as the home folder's path does, or a project's `.claude/`, `.mcp.json` or `CLAUDE.md`.
struct ProviderWorkspace {
    static let prefix = "provider-"
    let url: URL

    /// The folder of one consumer's working directories. It is named by a hash of the consumer's caches directory
    /// (FNV-1a), so the sweep of one consumer, or of a QA build, never removes another's running one.
    static func root(for cachesDirectory: URL) -> URL {
        let hash = cachesDirectory.path.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
            ($0 ^ UInt64($1)) &* 0x100_0000_01b3
        }
        return FileManager.default.temporaryDirectory.appending(
            path: "lintel-provider-" + String(hash, radix: 16), directoryHint: .isDirectory)
    }

    static func make(in base: URL) throws -> ProviderWorkspace {
        let manager = FileManager.default
        do {
            try manager.createDirectory(
                at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let url = base.appending(path: prefix + UUID().uuidString, directoryHint: .isDirectory)
            try manager.createDirectory(
                at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            return ProviderWorkspace(url: url)
        } catch {
            throw ProviderError.launchFailed
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Removes directories a crash left behind. Call once at start, before any run.
    static func sweep(in base: URL) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: base.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            try? manager.removeItem(at: base.appending(path: name))
        }
    }
}
