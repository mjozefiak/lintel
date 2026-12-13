import Foundation
import LintelKit

/// Merges the actions one meeting promised into one action per task (spec `.ai/specs/2026-12-09-post-meeting-actions.md`,
/// "Detection guard" rule 7, and the spike's §4.4–4.5, the local model's main weakness).
///
/// The key is `(kind, the line's speaker, folded title)`: the same promise restated keeps one card, whatever the model
/// proposed. The latest phrase wins, and the latest non-empty deadline, assignee, time, condition and text fill the
/// fields a later mention left out. A withdrawal ("…jednak wyśle dział obsługi, nie ja") removes the action when its
/// quote comes after the latest promise of that key.
///
/// Pure: it works on guarded proposals and explicit withdrawals, and calls no store or clock. A withdrawal is
/// represented explicitly rather than guessed from wording; the detection parser (step 1.4) builds it from the
/// model's answer.
struct ActionMerger: Sendable {
    /// A promise taken back: the same key as the action, and the line where it was said.
    struct Withdrawal: Sendable, Equatable {
        var kind: ActionKind
        var owner: String
        var title: String
        var sourceIndex: Int
    }

    /// One action per key, in the order of each group's latest line.
    static func merge(
        _ actions: [ActionGuard.Guarded], withdrawing withdrawals: [Withdrawal] = []
    ) -> [ActionGuard.Guarded] {
        var groups: [Key: [(offset: Int, action: ActionGuard.Guarded)]] = [:]
        for (offset, action) in actions.enumerated() {
            groups[key(of: action), default: []].append((offset, action))
        }
        var merged: [(offset: Int, action: ActionGuard.Guarded)] = []
        for (groupKey, group) in groups {
            let ordered = group.sorted { lhs, rhs in
                let left = lhs.action.proposal.sourceIndex ?? 0
                let right = rhs.action.proposal.sourceIndex ?? 0
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            guard let latest = ordered.last else { continue }
            let latestLine = latest.action.proposal.sourceIndex ?? 0
            let isWithdrawn = withdrawals.contains { withdrawal in
                key(of: withdrawal) == groupKey && withdrawal.sourceIndex > latestLine
            }
            if isWithdrawn { continue }
            var result = latest.action
            for entry in ordered {
                let proposal = entry.action.proposal
                if let date = proposal.date { result.proposal.date = date }
                if let assignee = proposal.assignee { result.proposal.assignee = assignee }
                if let time = proposal.time, !time.isEmpty { result.proposal.time = time }
                if let condition = proposal.condition, !condition.isEmpty { result.proposal.condition = condition }
                if let phrase = proposal.datePhrase, !phrase.isEmpty { result.proposal.datePhrase = phrase }
                if !proposal.description.isEmpty { result.proposal.description = proposal.description }
                if !proposal.to.isEmpty { result.proposal.to = proposal.to }
                if !proposal.participants.isEmpty { result.proposal.participants = proposal.participants }
                if !proposal.toEmails.isEmpty { result.proposal.toEmails = proposal.toEmails }
                if !proposal.links.isEmpty { result.proposal.links = proposal.links }
                if let task = proposal.task { result.proposal.task = task }
            }
            merged.append((latest.offset, result))
        }
        return merged.sorted { $0.offset < $1.offset }.map(\.action)
    }

    private struct Key: Hashable {
        var kind: String
        var owner: String
        var title: String
    }

    private static func key(of action: ActionGuard.Guarded) -> Key {
        Key(
            kind: action.proposal.kind.rawValue, owner: ActionText.fold(action.speaker.name),
            title: ActionText.fold(action.proposal.title))
    }

    private static func key(of withdrawal: Withdrawal) -> Key {
        Key(
            kind: withdrawal.kind.rawValue, owner: ActionText.fold(withdrawal.owner),
            title: ActionText.fold(withdrawal.title))
    }
}
