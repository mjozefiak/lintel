import Foundation
import LintelAudio
import LintelSpeech
import Synchronization

/// Where the audio of a voice note goes. The app's writer is `SpoolWriter`; tests wrap it to stall or fail.
protocol VoiceAudioWriter: Sendable {
    /// Every full 2 s frame is encrypted and written before this returns, and synced unless `deferSync()`.
    func append(_ samples: [Int16]) throws
    /// Writes the rest with the end mark.
    func close() throws
    /// From here to `syncDeferred()` frames are not synced one by one.
    func deferSync()
    /// Syncs what was held back; does nothing when nothing was.
    func syncDeferred() throws
}

extension SpoolWriter: VoiceAudioWriter {}

enum VoiceWriteFailure: Sendable, Equatable {
    case diskFull
    case failed

    init(_ error: any Error) {
        if case SpoolError.ioFailure(let code) = error, code == ENOSPC || code == EDQUOT {
            self = .diskFull
        } else {
            self = .failed
        }
    }
}

/// The writer on a queue of its own, so that a slow or hung disk never holds up the microphone, and the count of
/// what was captured and is not on disk yet (spec `2026-12-23-voice-notes`, "Writing to disk").
final class VoiceSpoolSink: Sendable {
    /// The writer's frame: 2 s of audio go to disk together (`SpoolFormat`).
    static let frame = 2 * AudioFormat.sampleRate
    /// This far behind, the frames that wait are not synced one by one: one sync covers them once the writer has
    /// caught up.
    static let behind = 2 * frame

    private struct State {
        var accepted = 0
        /// Samples of the `append` calls that returned.
        var written = 0
        var failure: VoiceWriteFailure?
        /// Set before the file is closed: nothing is taken after it.
        var isSealed = false
    }

    private let writer: any VoiceAudioWriter
    private let queue = DispatchQueue(label: "com.lintelapp.voicenotes.spool", qos: .userInitiated)
    private let state = Mutex(State())

    init(writer: any VoiceAudioWriter) {
        self.writer = writer
    }

    /// Captured samples that are not on disk: the open frame and everything behind a slow write.
    var unsavedSamples: Int {
        state.withLock { $0.accepted - $0.written / Self.frame * Self.frame }
    }

    var failure: VoiceWriteFailure? { state.withLock { $0.failure } }

    /// Nothing more is taken. Called where `append` is called, before the file is closed, so no audio is queued
    /// behind the close.
    func seal() {
        state.withLock { $0.isSealed = true }
    }

    /// Returns at once, `false` once the sink is sealed. After a failed write nothing more is written: the file takes
    /// no more audio.
    @discardableResult
    func append(_ samples: [Int16]) -> Bool {
        let taken = state.withLock { state in
            guard !state.isSealed else { return false }
            state.accepted += samples.count
            return true
        }
        guard taken else { return false }
        queue.async { [self] in
            guard failure == nil else { return }
            do {
                if state.withLock({ $0.accepted - $0.written }) > Self.behind {
                    writer.deferSync()
                } else {
                    try writer.syncDeferred()
                }
                try writer.append(samples)
                state.withLock { $0.written += samples.count }
            } catch {
                state.withLock { $0.failure = VoiceWriteFailure(error) }
            }
        }
        return true
    }

    /// Returns when everything queued is written and the file is closed, or could not be (`failure`).
    func close() async {
        seal()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if failure == nil {
                    do { try writer.close() } catch { state.withLock { $0.failure = VoiceWriteFailure(error) } }
                }
                continuation.resume()
            }
        }
    }
}
