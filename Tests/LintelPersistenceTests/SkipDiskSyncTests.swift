#if DEBUG
import Foundation
import GRDB
import Testing

@testable import LintelPersistence

/// `DatabaseFactory.skipDiskSyncForTests()`: what it changes, and that the app never calls it.
struct SkipDiskSyncTests {
    /// The switch is one way: the other suites of this process run with it on or off, depending on which test starts
    /// first, so none of them may depend on the `synchronous` value.
    @Test func aDatabaseOpenedAfterwardsDoesNotWaitForTheDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appending(
            path: "skip-sync-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        DatabaseFactory.skipDiskSyncForTests()
        let queue = try DatabaseFactory.openQueue(
            at: folder.appending(path: "a.sqlite"), key: nil, migrator: DatabaseMigrator())
        let synchronous = try queue.read { db in try Int.fetchOne(db, sql: "PRAGMA synchronous") }
        #expect(synchronous == 0)
    }

    @Test func noSourceFileCallsIt() throws {
        var root = URL(filePath: #filePath).deletingLastPathComponent()
        while root.path != "/", !FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path) {
            root = root.deletingLastPathComponent()
        }
        let walker = try #require(
            FileManager.default.enumerator(
                at: root.appending(path: "Sources", directoryHint: .isDirectory), includingPropertiesForKeys: nil))
        var mentions: [String: Int] = [:]
        var read = 0
        for case let url as URL in walker where url.pathExtension == "swift" {
            read += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            let count = text.components(separatedBy: "skipDiskSyncForTests").count - 1
            if count > 0 { mentions[url.lastPathComponent] = count }
        }
        #expect(read > 100, "the sources were not found under \(root.path)")
        // The declaration, and nothing else.
        #expect(mentions == ["DatabaseFactory.swift": 1])
    }
}
#endif
