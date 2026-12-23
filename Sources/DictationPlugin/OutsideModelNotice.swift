import Foundation
import LintelSpeech
import Observation
import Synchronization

/// The servers one dictation's text may have reached; the formatter notes them from whatever thread it runs on.
final class SentToServer: Sendable {
    private let counts = Mutex<[LocalLLMFormatter.Target: Int]>([:])

    func began(_ target: LocalLLMFormatter.Target) { counts.withLock { $0[target, default: 0] += 1 } }
    func didNotArrive(_ target: LocalLLMFormatter.Target) { counts.withLock { $0[target, default: 0] -= 1 } }

    var targets: [LocalLLMFormatter.Target] { counts.withLock { $0.filter { $0.value > 0 }.map(\.key) } }
}

/// A model that was chosen before Lintel could tell that it runs outside this Mac: the choice stays and is said, once
/// per launch, after a dictation whose text went to it. The server's list is read beside the dictation and never holds
/// up the paste.
@MainActor @Observable
final class OutsideModelNotice {
    private var answers: [LocalLLMFormatter.Target: ModelLocality] = [:]
    @ObservationIgnored private var asked: Set<LocalLLMFormatter.Target> = []
    @ObservationIgnored private var sent = SentToServer()
    @ObservationIgnored private var told = false
    /// The list being read, so a test can wait for it.
    @ObservationIgnored private(set) var checking: Task<Void, Never>?
    @ObservationIgnored private let locality: @Sendable (LocalLLMFormatter.Target) async -> ModelLocality?

    /// `locality` answers `nil` when the server was not reached.
    init(locality: @escaping @Sendable (LocalLLMFormatter.Target) async -> ModelLocality?) {
        self.locality = locality
    }

    /// A dictation begins; `server` is the server model that tidies it, `nil` when none does. The answer is where the
    /// formatter notes what it sends.
    func dictationBegins(server: LocalLLMFormatter.Target?) -> SentToServer {
        sent = SentToServer()
        // What a server answered holds until Lintel quits, also "cannot say"; only one not reached is asked again.
        if let server, answers[server] == nil, asked.insert(server).inserted {
            checking = Task { [locality] in
                let answer = await locality(server)
                self.asked.remove(server)
                if let answer { self.answers[server] = answer }
            }
        }
        return sent
    }

    /// `true` once: this dictation's text went to a model that the list says runs outside this Mac. The caller shows
    /// the line now.
    func take() -> Bool {
        guard !told, sent.targets.contains(where: isOutside) else { return false }
        told = true
        return true
    }

    func isOutside(_ target: LocalLLMFormatter.Target) -> Bool { answers[target] == .elsewhere }
}
