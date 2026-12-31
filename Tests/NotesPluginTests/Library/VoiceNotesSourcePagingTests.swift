import Foundation
import LintelKit
import Testing

@testable import NotesPlugin
@testable import VoiceNotesPlugin

/// Start and the sidebar take the sources again at every read. The real voice notes plugin under the real Notes
/// library: that must not start a listing over.
@MainActor
@Suite("Voice notes: taking the sources again", .timeLimit(.minutes(1)))
struct VoiceNotesSourcePagingTests {
    @Test func aPageTakenAfterwardsGoesOnWhereTheLastOneEnded() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "lintel-voice-paging-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plugin = VoiceNotesPlugin(context: makeStartContext(keychain: MemoryKeychain(), storage: directory))
        for _ in 0..<2 {
            let (uuid, _) = try await plugin.library.beginRecording(autoArrange: false)
            try await plugin.library.endRecording(uuid, durationMs: 1_000, reason: .stopped)
        }
        let overlays = FakeOverlayStore()
        let library = NoteLibrary(
            sources: { plugin.noteSources }, overlays: overlays, detacher: overlays, clock: ManualClock())

        let first = await library.list(matching: nil, after: nil, limit: 1)
        await library.refreshSources()
        let second = await library.list(matching: nil, after: first.next, limit: 1)

        #expect(!second.restarted)
        #expect(first.rows.count == 1 && second.rows.count == 1)
        #expect(first.rows.first?.id != second.rows.first?.id)
        await plugin.deactivate()
    }
}
