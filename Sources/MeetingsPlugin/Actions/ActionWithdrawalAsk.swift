import Foundation
import LintelProviders
import LintelSpeech
import LintelUI

/// Asks the second question about each taken back promise: at most `width` at once, all within `limit`, and what has
/// not answered by then is not waited for. Every request goes the way of the first one (`ActionsProviderCall`), with
/// the job's own authorization asked again directly before its process, so switching Claude off, another choice, a
/// deleted meeting and quitting send nothing more; cancelling the job ends the ones under way. Claude only: a writer
/// on this Mac or the user's server is not asked.
struct ActionWithdrawalAsk: Sendable {
    /// Off until its measurement has no miss (LIN-54). The one switch is in `LintelUI`, where the consent reads it.
    static let isEnabled = ActionsSecondQuestion.isEnabled
    static let width = ProviderLane.followUp.width
    static let limit: Duration = .seconds(20)

    let runner: ProviderRunner
    let authorization: ActionsAuthorization
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    private enum Event: Sendable {
        case answered(Int, ActionWithdrawalCheck.Answer?)
        case timeIsUp
    }

    /// By the place of the withdrawal, as `ActionWithdrawalCheck.cleared` takes them. One that failed, was refused or
    /// came too late has none.
    func answers(_ questions: [Int: [ChatMessage]]) async -> [Int: [ActionWithdrawalCheck.Answer]] {
        guard case .provider(let selection) = authorization.writer, selection.provider == .claudeCode,
            !questions.isEmpty
        else { return [:] }
        return await withTaskGroup(of: Event.self) { group in
            var waiting = questions.sorted { $0.key < $1.key }.makeIterator()
            var asked = 0
            func askNext() {
                guard let (place, messages) = waiting.next() else { return }
                asked += 1
                group.addTask { .answered(place, await answer(messages)) }
            }
            group.addTask {
                try? await sleep(Self.limit)
                return .timeIsUp
            }
            for _ in 0..<Self.width { askNext() }
            var answers: [Int: [ActionWithdrawalCheck.Answer]] = [:]
            while asked > 0, case .answered(let place, let answer)? = await group.next() {
                asked -= 1
                if let answer { answers[place] = [answer] }
                askNext()
            }
            group.cancelAll()
            return answers
        }
    }

    private func answer(_ messages: [ChatMessage]) async -> ActionWithdrawalCheck.Answer? {
        var call = ActionsProviderCall(runner: runner, authorization: authorization)
        call.lane = .followUp
        call.timeout = Self.limit
        guard !Task.isCancelled, let result = try? await call.run(messages) else { return nil }
        return ActionWithdrawalCheck.Answer(text: result.text, stoppedByTokenLimit: result.stoppedByTokenLimit)
    }
}
