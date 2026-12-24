import Foundation
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders

/// The folder of a consumer's working directories, and the sweep of what a crash left in it.
@Suite struct ProviderWorkspaceTests {
    /// The directories a sweep read, held until `open` when the test wants to look before it ends.
    final class Reads: Sendable {
        private let paths = Mutex<[String]>([])
        let gate = Latch()

        init(open: Bool = true) {
            if open { gate.open() }
        }

        var read: [String] { paths.withLock { $0 } }

        func names(_ directory: URL) async -> [String] {
            paths.withLock { $0.append(directory.path) }
            await gate.wait()
            return ProviderWorkspace.names(in: directory)
        }
    }

    private struct Rig {
        let temp: TempDir
        let cli: FakeCLI
        var base: URL { temp.url.appending(path: "tmp", directoryHint: .isDirectory) }
        var caches: URL { temp.url.appending(path: "caches", directoryHint: .isDirectory) }
        var folder: URL { base.appending(path: ProviderWorkspace.folderName(for: caches)) }

        init() throws {
            temp = try TempDir()
            cli = try FakeCLI(in: temp.url.appending(path: "cli"))
            for directory in [base, caches] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
        }

        func make(_ path: String, in directory: URL, mode: Int = 0o700) throws -> URL {
            let url = directory.appending(path: path)
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: mode])
            return url
        }

        func runner(_ reads: Reads = Reads()) -> ProviderRunner {
            ProviderRunner(
                system: ProviderSystem(locator: FixedLocator(url: cli.script), process: LiveProviderProcess()),
                descriptors: [ProviderDescriptor.claudeCode.with(isolationVerified: true)],
                cachesDirectory: caches, gate: ProviderGate(), environment: { [cli] in cli.sourceEnvironment() },
                temporaryDirectory: base, directoryNames: { await reads.names($0) })
        }

        var started: Bool { !cli.read("cwd").isEmpty }
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func staleWorkspacesAreSwept() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let other = rig.temp.url.appending(path: "other", directoryHint: .isDirectory)
        let mine = try rig.make("old", in: rig.folder)
        // Where another consumer's running one is.
        let theirs = try rig.make(ProviderWorkspace.folderName(for: other) + "/running", in: rig.base)
        let earlier = try rig.make("provider-old", in: rig.caches)
        let kept = try rig.make("keep", in: rig.caches)
        let runner = rig.runner()
        runner.sweepStaleWorkspaces()
        try await runner.sweepEnded()
        #expect(!exists(mine))
        #expect(!exists(earlier))
        #expect(exists(theirs))
        #expect(exists(kept))
    }

    /// The temporary directory can hold hundreds of thousands of entries of others.
    @Test func theSweepDoesNotReadTheTemporaryDirectory() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let foreign = try rig.make("someone-else", in: rig.base)
        _ = try rig.make("old", in: rig.folder)
        let reads = Reads()
        let runner = rig.runner(reads)
        runner.sweepStaleWorkspaces()
        try await runner.sweepEnded()
        #expect(reads.read == [rig.folder.path, rig.caches.path])
        #expect(exists(foreign))
    }

    @Test func aRunWaitsForTheSweep() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = try rig.make("old", in: rig.folder)
        let reads = Reads(open: false)
        let runner = rig.runner(reads)
        runner.sweepStaleWorkspaces()  // Returns although the sweep is held.
        let ran = DoneFlag()
        let run = Task {
            defer { ran.set() }
            return try await runner.run(makeRequest(), authorization: allowed)
        }
        // Long enough for a run that does not wait to have started its process.
        try await Task.sleep(for: .milliseconds(300))
        #expect(!rig.started)
        #expect(!ran.value)
        reads.gate.open()
        _ = try await run.value
        #expect(rig.started)
        #expect(ProviderWorkspace.names(in: rig.folder) == [])
    }

    @Test func aCancelledRunDoesNotWaitForTheSweep() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let reads = Reads(open: false)
        let runner = rig.runner(reads)
        runner.sweepStaleWorkspaces()
        let run = Task { try await runner.run(makeRequest(), authorization: allowed) }
        try await Task.sleep(for: .milliseconds(100))
        run.cancel()
        // The gate stays closed: only the cancellation can end the wait.
        await #expect(throws: (any Error).self) { try await run.value }
        #expect(!reads.gate.isOpen)
        #expect(!rig.started)
        reads.gate.open()
        try await runner.sweepEnded()
    }

    @Test func aFolderTheSystemRemovedIsMadeAgain() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let runner = rig.runner()
        _ = try await runner.run(makeRequest(), authorization: allowed)
        #expect(ProviderWorkspace.isOwnFolder(rig.folder))
        try FileManager.default.removeItem(at: rig.folder)
        _ = try await runner.run(makeRequest(), authorization: allowed)
        #expect(ProviderWorkspace.isOwnFolder(rig.folder))
    }

    enum Impostor: CaseIterable { case link, file, wideFolder }

    @Test(arguments: Impostor.allCases)
    func anythingElseInTheFoldersPlaceIsRefused(_ impostor: Impostor) async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let elsewhere = try rig.make("elsewhere", in: rig.temp.url)
        let theirs = try rig.make("theirs", in: elsewhere)
        switch impostor {
        case .link: try FileManager.default.createSymbolicLink(at: rig.folder, withDestinationURL: elsewhere)
        case .file: try Data().write(to: rig.folder)
        case .wideFolder:
            try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rig.folder.path)
        }
        let runner = rig.runner()
        runner.sweepStaleWorkspaces()
        await #expect(throws: ProviderError.launchFailed) {
            try await runner.run(makeRequest(), authorization: allowed)
        }
        #expect(!rig.started)
        #expect(exists(theirs))
    }
}
