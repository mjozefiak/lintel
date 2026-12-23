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
    /// The name the caches directory's workspaces of earlier versions have.
    static let cachesPrefix = "provider-"
    let url: URL

    /// The names of one consumer's working directories. A hash of the consumer's caches directory (FNV-1a) keeps the
    /// sweep of one consumer, or of a QA build, away from another's running one.
    static func prefix(for cachesDirectory: URL) -> String {
        let hash = cachesDirectory.path.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) {
            ($0 ^ UInt64($1)) &* 0x100_0000_01b3
        }
        return "lintel-provider-" + String(hash, radix: 16) + "-"
    }

    static func make(prefix: String) throws -> ProviderWorkspace {
        let url = FileManager.default.temporaryDirectory.appending(
            path: prefix + UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(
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
    static func sweep(in base: URL, prefix: String) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: base.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            try? manager.removeItem(at: base.appending(path: name))
        }
    }
}
