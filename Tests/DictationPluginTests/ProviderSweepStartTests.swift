import Foundation
import LintelTestSupport
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelProviders

@Suite struct ProviderSweepStartTests {
    /// The first use of the runner neither waits for the sweep of its folder nor reads the temporary directory.
    @Test func makingTheRunnerReadsOnlyItsOwnFolders() async throws {
        let base = FileManager.default.temporaryDirectory.appending(
            path: "provider-start-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let caches = base.appending(path: "caches", directoryHint: .isDirectory)
        let folder = base.appending(path: ProviderWorkspace.folderName(for: caches))
        for directory in [caches, folder] {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let read = Mutex<[String]>([])
        let held = Latch()
        let runner = ProviderRunner(
            system: .quiet, descriptors: [.claudeCode], cachesDirectory: caches, temporaryDirectory: base,
            directoryNames: { directory in
                read.withLock { $0.append(directory.path) }
                await held.wait()
                return []
            })
        let holder = ProviderRunnerHolder(providers: DictationProviders { _ in runner }, cachesDirectory: caches)

        _ = holder.runner
        held.open()
        try await runner.sweepEnded()

        #expect(read.withLock { $0 } == [folder.path, caches.path])
    }
}
