import Foundation
import LintelAudio
import Testing
import os

@testable import MeetingsPlugin

/// A meeting's audio is recorded as deleted only when it is gone.
@Suite(.timeLimit(.minutes(10))) struct AudioRemovalTests {
    @MainActor @Test func audioThatCannotBeRemovedIsRemovedAtTheNextLaunch() async throws {
        let rig = try SessionRig(texts: [83: "Said once"])
        let uuid = UUID()
        var mic = TrackScript()
        mic.silence(1)
        mic.say(83, seconds: 3)
        mic.silence(2)
        let folder = rig.spool.directory(for: uuid)
        let session = rig.session(
            mic: mic, system: nil, uuid: uuid, withSystem: false,
            beforeReady: { _, _ in
                try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            })
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        let id = try await session.start()
        rig.mic.push(mic.samples)
        await session.stopCapture()
        #expect(await session.finish().result == .ready)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(try rig.store.audioState(of: id) == .spool)

        // The next launch tries again.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let job = RecoveryJob(
            spool: rig.spool, keys: rig.keys, logger: Logger(subsystem: "com.lintelapp.tests", category: "meetings"))
        _ = job.recover(store: rig.store, canResume: false)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try rig.store.audioState(of: id) == .deleted)
    }
}
