import Foundation
import Synchronization

/// Who is recording, one answer for the whole app (spec `2026-12-23-voice-notes`, Recording: "Meeting or
/// dictation running"). Dictation, meetings and voice notes live in plugins that never import each other, so they
/// ask here.
///
/// The rule: a voice note records alone. It is refused while anyone holds the claim, and everyone is refused
/// while it does. A meeting and a dictation do not exclude each other (dictating during a meeting is normal use),
/// so each holder gets its own `Token` and the claim is free only when every token was given back. A token gives
/// back its own place only, once; releasing it again, or after the same holder took a new one, changes nothing.
public final class RecordingClaim: Sendable {
    /// The app's one claim. Tests make their own.
    public static let shared = RecordingClaim()

    /// Who can record. A closed list, in the order `holder` answers when two hold at once.
    public enum Holder: String, Sendable, Equatable, CaseIterable {
        case voiceNote, meeting, dictation

        /// Whether the two may record at the same time.
        func admits(_ other: Holder) -> Bool {
            self != .voiceNote && other != .voiceNote
        }
    }

    /// The claim was not given: `holder` is recording. No text; the caller words it.
    public struct Refusal: Error, Sendable, Equatable {
        public let holder: Holder

        public init(holder: Holder) { self.holder = holder }
    }

    /// One place in the claim. Held for as long as the recording runs; given back by `release()`, or when the
    /// last reference goes, so a forgotten token cannot keep the app from recording.
    public final class Token: Sendable {
        private let claim: RecordingClaim
        private let id: UInt64

        fileprivate init(claim: RecordingClaim, id: UInt64) {
            self.claim = claim
            self.id = id
        }

        deinit { claim.release(id) }

        public func release() { claim.release(id) }
    }

    private struct State {
        var nextID: UInt64 = 0
        var held: [UInt64: Holder] = [:]
        var watchers: [UUID: AsyncStream<Holder?>.Continuation] = [:]

        var holder: Holder? {
            let present = Set(held.values)
            return Holder.allCases.first { present.contains($0) }
        }
    }

    private let state = Mutex(State())

    public init() {}

    /// Who is recording now; `nil` when nobody is.
    public var holder: Holder? { state.withLock { $0.holder } }

    /// Whether `holder` has a place now, also when the property `holder` answers with another one: a dictation
    /// during a meeting.
    public func isHeld(by holder: Holder) -> Bool { state.withLock { $0.held.values.contains(holder) } }

    /// Takes the claim for `holder`, or throws saying who is in the way.
    public func take(_ holder: Holder) throws(Refusal) -> Token {
        let id: UInt64 = try state.withLock { state throws(Refusal) in
            if let other = Holder.allCases.first(where: { other in
                state.held.values.contains(other) && !holder.admits(other)
            }) {
                throw Refusal(holder: other)
            }
            let before = state.holder
            state.nextID += 1
            state.held[state.nextID] = holder
            Self.tell(&state, ifChangedFrom: before)
            return state.nextID
        }
        return Token(claim: self, id: id)
    }

    /// `holder` now, then every change of it, in order; no change is skipped (a player must hear that a recording
    /// started, however short it was). Each call is its own stream; it ends when its reader stops.
    public func changes() -> AsyncStream<Holder?> {
        let (stream, continuation) = AsyncStream<Holder?>.makeStream(bufferingPolicy: .unbounded)
        let key = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.watchers[key] = nil }
        }
        state.withLock { state in
            state.watchers[key] = continuation
            continuation.yield(state.holder)
        }
        return stream
    }

    private func release(_ id: UInt64) {
        state.withLock { state in
            let before = state.holder
            guard state.held.removeValue(forKey: id) != nil else { return }
            Self.tell(&state, ifChangedFrom: before)
        }
    }

    /// Yields under the lock, so every reader sees the changes in the order they happened.
    private static func tell(_ state: inout State, ifChangedFrom before: Holder?) {
        let now = state.holder
        guard now != before else { return }
        for watcher in state.watchers.values { watcher.yield(now) }
    }
}
