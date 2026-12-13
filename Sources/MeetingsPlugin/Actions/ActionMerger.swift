import Foundation
import LintelKit

/// Merges the actions one meeting promised into one action per task (spec `.ai/specs/2026-12-09-post-meeting-actions.md`,
/// "Detection guard" rule 7, and the spike's §4.4–4.5, the local model's main weakness).
///
/// The key is `(kind, the speaker's stored id, folded title)`: the same promise restated keeps one card, whatever the
/// model proposed, and two speakers with the same label stay two people. A promise whose speaker is not certain, or
/// one without a title, is merged only with the same quote found twice (overlapping windows).
///
/// The latest mention wins. A field it does not speak about comes from the mention before it, together with its source
/// phrase; a field the guard refused there stays empty, because an older value is no longer what was said. A
/// withdrawal removes every mention before it, so a promise made again later starts from nothing.
///
/// Pure: it works on guarded proposals and withdrawals the guard found in the transcript
/// (`ActionGuard.withdrawal(kind:title:quote:)`), and calls no store or clock.
struct ActionMerger: Sendable {
    /// One action per key, in the order of each group's latest mention.
    static func merge(
        _ actions: [ActionGuard.Guarded], withdrawing withdrawals: [ActionGuard.Withdrawal] = []
    ) -> [ActionGuard.Guarded] {
        var withdrawn: [Key: Moment] = [:]
        for withdrawal in withdrawals {
            let key = Key(
                kind: withdrawal.kind.rawValue, owner: .speaker(withdrawal.ownerID),
                title: ActionText.fold(withdrawal.title))
            let moment = Moment(line: withdrawal.utterance, position: withdrawal.position)
            withdrawn[key] = max(withdrawn[key] ?? moment, moment)
        }
        var groups: [Key: [(offset: Int, action: ActionGuard.Guarded)]] = [:]
        for (offset, action) in actions.enumerated() {
            let key = key(of: action)
            if let end = withdrawn[key], Moment(of: action) <= end { continue }
            groups[key, default: []].append((offset, action))
        }
        let merged = groups.values.compactMap { group -> (offset: Int, action: ActionGuard.Guarded)? in
            // Latest first; of one quote proposed twice, the later proposal.
            let mentions = group.sorted {
                let (left, right) = (Moment(of: $0.action), Moment(of: $1.action))
                return left == right ? $0.offset > $1.offset : left > right
            }
            guard var result = mentions.first else { return nil }
            for mention in mentions.dropFirst() { fill(&result.action, from: mention.action) }
            return result
        }
        return merged.sorted { $0.offset < $1.offset }.map(\.action)
    }

    /// Takes what the later mention does not speak about from an earlier one.
    private static func fill(_ later: inout ActionGuard.Guarded, from earlier: ActionGuard.Guarded) {
        /// Copies a field with the fact that it was refused: that also stops the mentions before it.
        func take(_ field: ActionGuard.Field, ifMissing isMissing: Bool, _ copy: (inout ActionGuard.Proposal) -> Void) {
            guard isMissing, !later.refused.contains(field) else { return }
            copy(&later.proposal)
            if earlier.refused.contains(field) { later.refused.insert(field) }
        }
        let old = earlier.proposal
        take(.date, ifMissing: later.proposal.date == nil) {
            $0.date = old.date
            $0.datePhrase = old.datePhrase
        }
        take(.time, ifMissing: later.proposal.time == nil) {
            $0.time = old.time
            $0.timePhrase = old.timePhrase
        }
        take(.to, ifMissing: later.proposal.to.isEmpty) {
            $0.to = old.to
            $0.toEmails = old.toEmails
        }
        take(.participants, ifMissing: later.proposal.participants.isEmpty) { $0.participants = old.participants }
        take(.links, ifMissing: later.proposal.links.isEmpty) { $0.links = old.links }
        take(.condition, ifMissing: later.proposal.condition == nil) { $0.condition = old.condition }
        take(.description, ifMissing: later.proposal.description.isEmpty) { $0.description = old.description }
        // The speaker is only the default assignee: a person named earlier is still the one who does it.
        take(.assignee, ifMissing: !later.isAssigneeNamed) {
            if earlier.isAssigneeNamed { $0.assignee = old.assignee }
        }
        if !later.refused.contains(.assignee), earlier.isAssigneeNamed { later.isAssigneeNamed = true }
        if later.proposal.task == nil { later.proposal.task = old.task }
    }

    /// When something was said: the line, then the word in it.
    private struct Moment: Comparable {
        var line: Int
        var position: Int

        init(line: Int, position: Int) {
            self.line = line
            self.position = position
        }

        init(of action: ActionGuard.Guarded) {
            self.init(line: action.utterance, position: action.position)
        }

        static func < (lhs: Moment, rhs: Moment) -> Bool {
            (lhs.line, lhs.position) < (rhs.line, rhs.position)
        }
    }

    private struct Key: Hashable {
        enum Owner: Hashable {
            case speaker(String)
            /// The speaker is not certain: only the same place in the transcript is the same promise.
            case place(line: Int, position: Int)
        }

        var kind: String
        var owner: Owner
        var title: String
    }

    private static func key(of action: ActionGuard.Guarded) -> Key {
        let title = ActionText.fold(action.proposal.title)
        guard let owner = action.ownerID, !title.isEmpty else {
            return Key(
                kind: action.proposal.kind.rawValue, owner: .place(line: action.utterance, position: action.position),
                title: title)
        }
        return Key(kind: action.proposal.kind.rawValue, owner: .speaker(owner), title: title)
    }
}
