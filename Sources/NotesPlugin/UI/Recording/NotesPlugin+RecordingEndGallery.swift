#if DEBUG
import Foundation
import LintelKit
import LintelUI

/// DEBUG only: the end of a recording (LIN-145) in the scene `notes.recording`.
extension RecordingPanelGallery {
    private static func processed(
        _ id: String, _ summary: String, _ stage: LiveRecordingDetails.Stage, lowDisk: Bool = false
    ) -> Picture {
        var details = LiveRecordingDetails()
        details.stage = stage
        details.endedForLowDisk = lowDisk
        return Picture(id: id, summary: summary, status: .processing(key: key, progress: nil), details: details)
    }

    static var endPictures: [Picture] {
        [
            processed("saving", "The recording ended and is being saved: no reminder, no end button.", .saving),
            processed(
                "transcribing", "Being transcribed, the number of pieces left.", .transcribing(remaining: 3)),
            processed(
                "speakers", "The speakers are being recognised.", .recognisingSpeakers),
            processed(
                "low-disk", "The disk ran low, so the recording ended: one sentence says why.", .saving, lowDisk: true),
            Picture(
                id: "ready", summary: "The meeting is saved: the panel gave way to today's preview, on its Notes.",
                status: .idle, end: .ready),
            Picture(
                id: "nothing-heard", summary: "Nothing was heard and nothing typed; the removal is not confirmed.",
                status: .idle, end: .nothingHeard),
            Picture(
                id: "nothing-heard-note",
                summary: "Nothing was heard, the removal is not confirmed: what was typed is a new note.",
                status: .idle, end: .keptNote),
            Picture(
                id: "removed", summary: "Nothing was heard and nothing typed: the recording was removed.",
                status: .idle, end: .removed),
            Picture(
                id: "removed-note", summary: "The recording was removed: what was typed is a new note, and stays.",
                status: .idle, end: .removedKeptNote),
        ]
    }

    /// The new note made of what was typed, as the only note Notes holds.
    struct KeptNote: OverlayIndex {
        static let key = NoteKey(pluginID: "notes", id: "gallery-kept")
        let title: String
        let started: Date

        func overlays(for keys: [NoteKey]) async throws -> [OverlayRecord] { [] }
        func manualNotes() async throws -> [OverlayRecord] {
            [
                OverlayRecord(
                    docID: 1, key: Self.key, layer: "body", kind: .manual, sourcePluginID: "notes", title: title,
                    startedAtMs: nil, createdAt: started, updatedAt: started, isKept: true)
            ]
        }
        func detachedOverlays() async throws -> [OverlayRecord] { [] }
        func keptOverlays(excludingPlugins excluding: Set<PluginID>) async throws -> [OverlayRecord] { [] }
        func liveOverlayKeys() async throws -> [NoteKey] { [] }
        func search(_ query: String) async throws -> [NoteSearchHit] { [] }
    }
}
#endif
