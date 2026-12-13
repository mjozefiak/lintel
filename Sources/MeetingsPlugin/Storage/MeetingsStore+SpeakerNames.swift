import Foundation
import GRDB

/// The speakers' names and their evidence (migration `v5-speaker-names`, spec `2026-11-25-meeting-speaker-names`,
/// Data Model). A name the user gave (`user`), the user's own speaker (`self`) and a name the user confirmed are
/// never overwritten by a resolution; the guard is in the SQL `WHERE`, so no caller can skip it. Names, quotes and
/// transcript text never reach a log.
extension MeetingsStore {
    enum SpeakerNamesError: Error, Equatable {
        /// A resolution may only write automatic names: `user` and `self` are written by the user's own actions
        /// (`renameSpeaker`, `confirmSuggestedName`, `markSelf`), and `confirmed` only goes with `default` (a
        /// speaker reset to its default label).
        case notAnAutomaticName
    }

    /// One speaker's name as the store holds it.
    struct SpeakerNameState: Equatable, Sendable {
        let speakerID: Int64
        let label: String
        let isSelf: Bool
        /// `nil` for a value this build does not know (written by a newer one); such a row is never overwritten.
        let source: NameSource?
        let status: SpeakerNameStatus?
        let suggestedName: String?
        /// The names the user refused for this cluster ("To nie Marek"), oldest first.
        let rejectedNames: [String]
    }

    /// One row of `meeting_name_evidence`: ids instead of the pure layer's labels and indexes (`NameEvidence`). The
    /// quote is not stored; `segmentID` points at it.
    struct StoredNameEvidence: Equatable, Sendable {
        var speakerID: Int64?
        var source: NameSource
        var name: String
        var kind: NameEvidenceKind?
        var segmentID: Int64?
        var startMs: Int?
        var endMs: Int?
        var strength: Double
    }

    /// What a resolution writes for one speaker: the label shown (the name for `applied`, the default label for
    /// `suggested` and for a speaker left without a name), its source and status and the waiting suggestion.
    struct SpeakerNameUpdate: Equatable, Sendable {
        var speakerID: Int64
        var label: String
        var source: NameSource
        var status: SpeakerNameStatus
        var suggestedName: String?

        var isAutomatic: Bool {
            switch source {
            case .user, .me: false
            case .default: true
            case .platform, .calendar, .transcript: status != .confirmed
            }
        }
    }

    /// The SQL test of a speaker row a resolution may overwrite: not the user's own speaker, a known automatic
    /// source, and either no name yet (`default`) or an automatic result (`applied`, `suggested`). Everything else
    /// (`user`, `self`, a confirmed name, a value from a newer build) is left alone.
    static let overwritableSpeakerNameSQL = """
        is_self = 0
        AND name_source IN ('default', 'platform', 'calendar', 'transcript')
        AND (name_source = 'default' OR name_status IN ('applied', 'suggested'))
        """

    // MARK: Reading

    /// The name state of every speaker of the meeting, in id order.
    func speakerNameStates(meetingID: Int64) throws -> [SpeakerNameState] {
        try read { db in try Self.speakerNameStates(meetingID: meetingID, in: db) }
    }

    /// The same inside a caller's transaction (`resolveSpeakerNames`).
    static func speakerNameStates(meetingID: Int64, in db: Database) throws -> [SpeakerNameState] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT id, label, is_self, name_source, name_status, suggested_name, rejected_names
                FROM meeting_speaker WHERE meeting_id = ? ORDER BY id
                """,
            arguments: [meetingID]
        ).map { row in
            SpeakerNameState(
                speakerID: row["id"], label: row["label"], isSelf: row["is_self"],
                source: NameSource(rawValue: row["name_source"]),
                status: SpeakerNameStatus(rawValue: row["name_status"]),
                suggestedName: row["suggested_name"],
                rejectedNames: Self.decodeNames(row["rejected_names"]))
        }
    }

    /// The evidence stored for the meeting, in the order it was written. A row with a source this build does not
    /// know is left out.
    func nameEvidence(meetingID: Int64) throws -> [StoredNameEvidence] {
        try read { db in try Self.nameEvidence(meetingID: meetingID, in: db) }
    }

    /// The same inside a caller's transaction (`resolveSpeakerNames`).
    static func nameEvidence(meetingID: Int64, in db: Database) throws -> [StoredNameEvidence] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT speaker_id, source, name, kind, segment_id, start_ms, end_ms, strength
                FROM meeting_name_evidence WHERE meeting_id = ? ORDER BY id
                """,
            arguments: [meetingID]
        ).compactMap { row -> StoredNameEvidence? in
            guard let source = NameSource(rawValue: row["source"]) else { return nil }
            return StoredNameEvidence(
                speakerID: row["speaker_id"], source: source, name: row["name"],
                kind: (row["kind"] as String?).flatMap(NameEvidenceKind.init(rawValue:)),
                segmentID: row["segment_id"], startMs: row["start_ms"], endMs: row["end_ms"],
                strength: row["strength"])
        }
    }

    // MARK: Writing

    /// Writes a resolution in one transaction: each update goes to its speaker only when the row may be
    /// overwritten (`overwritableSpeakerNameSQL`), `rejected_names` is never touched, and the meeting's evidence
    /// is replaced by `evidence` (a speaker or segment id of another meeting is stored as NULL). When a label
    /// changed and the meeting has notes (or notes being written), they become `stale`, like after a rename.
    /// Returns the ids of the speakers that were written.
    @discardableResult
    func saveSpeakerNames(_ updates: [SpeakerNameUpdate], evidence: [StoredNameEvidence], meetingID: Int64) throws
        -> Set<Int64>
    {
        try write { db in
            try Self.applySpeakerNames(updates, evidence: evidence, meetingID: meetingID, in: db)
        }
    }

    /// The body of `saveSpeakerNames`, for a caller that is already in a transaction (`resolveSpeakerNames`).
    @discardableResult
    static func applySpeakerNames(
        _ updates: [SpeakerNameUpdate], evidence: [StoredNameEvidence], meetingID: Int64, in db: Database
    ) throws -> Set<Int64> {
        guard updates.allSatisfy(\.isAutomatic) else { throw SpeakerNamesError.notAnAutomaticName }
        var written: Set<Int64> = []
        var labelChanged = false
        for update in updates {
            let oldLabel = try String.fetchOne(
                db, sql: "SELECT label FROM meeting_speaker WHERE id = ? AND meeting_id = ?",
                arguments: [update.speakerID, meetingID])
            try db.execute(
                sql: """
                    UPDATE meeting_speaker
                    SET label = ?, name_source = ?, name_status = ?, suggested_name = ?
                    WHERE id = ? AND meeting_id = ? AND \(overwritableSpeakerNameSQL)
                    """,
                arguments: [
                    update.label, update.source.rawValue, update.status.rawValue, update.suggestedName,
                    update.speakerID, meetingID,
                ])
            guard db.changesCount > 0 else { continue }
            written.insert(update.speakerID)
            if oldLabel != update.label { labelChanged = true }
        }
        try db.execute(sql: "DELETE FROM meeting_name_evidence WHERE meeting_id = ?", arguments: [meetingID])
        for item in evidence {
            try db.execute(
                sql: """
                    INSERT INTO meeting_name_evidence
                        (meeting_id, speaker_id, source, name, kind, segment_id, start_ms, end_ms, strength)
                    VALUES (
                        ?, (SELECT id FROM meeting_speaker WHERE id = ? AND meeting_id = ?), ?, ?, ?,
                        (SELECT id FROM meeting_segment WHERE id = ? AND meeting_id = ?), ?, ?, ?)
                    """,
                arguments: [
                    meetingID, item.speakerID, meetingID, item.source.rawValue, item.name, item.kind?.rawValue,
                    item.segmentID, meetingID, item.startMs, item.endMs, item.strength,
                ])
        }
        if labelChanged { try markNotesStale(meetingID: meetingID, in: db) }
        return written
    }

    /// Why a resolution was not written.
    enum ResolveError: Error, Equatable {
        /// The stored evidence could not be read: the write would delete the evidence it could not see.
        case evidenceRead
    }

    /// Reads the meeting, its speakers and their evidence, resolves the names with `plan` and writes the result, all
    /// in one `write` transaction: no user write (a rename, "Tak", "Nie", a merge) can land between the state the
    /// resolution sees and the state it writes.
    ///
    /// `nil` when the meeting is gone (deleted or trashed), has no speakers or its rows cannot be read — nothing is
    /// written then. A plan that throws aborts the write; `ResolveError.evidenceRead` says the evidence could not be
    /// read. The plan gets the state as the transaction sees it, so everything it does must be synchronous.
    @discardableResult
    func resolveSpeakerNames(meetingID: Int64, _ plan: MeetingSpeakerNames.ResolvePlan) throws
        -> MeetingSpeakerNames.WriteResult?
    {
        try write { db in
            guard
                let document = try? Self.loadDocument(id: meetingID, includingTrashed: false, in: db),
                !document.speakers.isEmpty,
                let states = try? Self.speakerNameStates(meetingID: meetingID, in: db)
            else { return nil }
            let stored: [StoredNameEvidence]
            do {
                stored = try Self.nameEvidence(meetingID: meetingID, in: db)
            } catch {
                throw ResolveError.evidenceRead
            }
            let plan = try plan(document, states, stored)
            let written = try Self.applySpeakerNames(
                plan.updates, evidence: plan.evidence, meetingID: meetingID, in: db)
            return MeetingSpeakerNames.WriteResult(written: written, plan: plan)
        }
    }

    /// "Tak" on a suggestion: the suggested name becomes the label, the user's own (`user`, `confirmed`, so no
    /// resolution overwrites it; where it came from stays in the evidence), and the notes become `stale`, like
    /// after a rename. Only when the speaker still suggests `name` (the screen may be older than the row).
    /// Returns false when it does not.
    @discardableResult
    func confirmSuggestedName(speakerID: Int64, name: String) throws -> Bool {
        try write { db in
            try db.execute(
                sql: """
                    UPDATE meeting_speaker
                    SET label = suggested_name, name_source = 'user', name_status = 'confirmed', suggested_name = NULL
                    WHERE id = ? AND name_status = 'suggested' AND suggested_name IS NOT NULL AND suggested_name = ?
                    """,
                arguments: [speakerID, name])
            guard db.changesCount > 0 else { return false }
            guard
                let meetingID = try Int64.fetchOne(
                    db, sql: "SELECT meeting_id FROM meeting_speaker WHERE id = ?", arguments: [speakerID])
            else { return true }
            try Self.markNotesStale(meetingID: meetingID, in: db)
            return true
        }
    }

    /// "Nie" on a suggestion: the name joins the cluster's `rejected_names` (once, whatever its case) and the
    /// speaker is left without a name (`default`, the label unchanged). The notes stay current: they never used a
    /// suggestion. Only when the speaker still suggests `name`; returns false when it does not.
    @discardableResult
    func rejectSuggestedName(speakerID: Int64, name: String) throws -> Bool {
        try write { db in
            guard
                let row = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT rejected_names FROM meeting_speaker
                        WHERE id = ? AND name_status = 'suggested' AND suggested_name IS NOT NULL
                            AND suggested_name = ?
                        """,
                    arguments: [speakerID, name])
            else { return false }
            var rejected = Self.decodeNames(row["rejected_names"])
            if !rejected.contains(where: { $0.lowercased() == name.lowercased() }) { rejected.append(name) }
            try db.execute(
                sql: """
                    UPDATE meeting_speaker
                    SET name_source = 'default', name_status = 'confirmed', suggested_name = NULL, rejected_names = ?
                    WHERE id = ?
                    """,
                arguments: [Self.encodeNames(rejected), speakerID])
            return true
        }
    }

    // MARK: Merging

    /// Why two speakers were not merged.
    enum MergeRefusal: Error, Equatable {
        /// A speaker is missing, or the two are one speaker, or they belong to different meetings.
        case notFound
        /// The meeting is being recorded or processed (its speakers may be written again at any moment), or its
        /// speakers are the two tracks (`channels`), not people.
        case refused
    }

    /// "Połącz": the two speakers are one person. In one transaction, after checking inside it that the meeting
    /// is neither `recording` nor `processing` nor in `channels` mode: every segment and every piece of name
    /// evidence of `sourceID` moves to `targetID`, the refused names of both are kept on the target, `sourceID`
    /// is deleted and the notes become `stale`. The target keeps its name; when either speaker was the user's own
    /// (`is_self`), the target is the user's own afterwards (one self speaker per meeting), with the label it had.
    func mergeSpeaker(_ sourceID: Int64, into targetID: Int64, meetingID: Int64) throws {
        try write { db in
            guard sourceID != targetID else { throw MergeRefusal.notFound }
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, is_self, rejected_names FROM meeting_speaker
                    WHERE meeting_id = ? AND id IN (?, ?)
                    """,
                arguments: [meetingID, sourceID, targetID])
            guard let source = rows.first(where: { ($0["id"] as Int64) == sourceID }),
                let target = rows.first(where: { ($0["id"] as Int64) == targetID })
            else { throw MergeRefusal.notFound }
            guard
                let meeting = try Row.fetchOne(
                    db, sql: "SELECT status, speaker_mode FROM meeting WHERE id = ?", arguments: [meetingID])
            else { throw MergeRefusal.notFound }
            let status: String = meeting["status"]
            let mode: String? = meeting["speaker_mode"]
            guard status != MeetingStatus.recording.rawValue, status != MeetingStatus.processing.rawValue,
                mode != SpeakerMode.channels.rawValue
            else { throw MergeRefusal.refused }

            try db.execute(
                sql: "UPDATE meeting_segment SET speaker_id = ? WHERE meeting_id = ? AND speaker_id = ?",
                arguments: [targetID, meetingID, sourceID])
            try db.execute(
                sql: "UPDATE meeting_name_evidence SET speaker_id = ? WHERE meeting_id = ? AND speaker_id = ?",
                arguments: [targetID, meetingID, sourceID])
            let rejected = Self.addingNames(
                Self.decodeNames(source["rejected_names"]), to: Self.decodeNames(target["rejected_names"]))
            try db.execute(
                sql: "UPDATE meeting_speaker SET rejected_names = ? WHERE id = ?",
                arguments: [rejected.isEmpty ? nil : Self.encodeNames(rejected), targetID])
            // The source goes first, so the meeting never has two self speakers, not even inside the transaction.
            try db.execute(sql: "DELETE FROM meeting_speaker WHERE id = ?", arguments: [sourceID])
            let sourceIsSelf: Bool = source["is_self"]
            let targetIsSelf: Bool = target["is_self"]
            if sourceIsSelf && !targetIsSelf {
                try db.execute(
                    sql: """
                        UPDATE meeting_speaker
                        SET is_self = 1, name_source = 'self', name_status = 'confirmed', suggested_name = NULL
                        WHERE id = ?
                        """,
                    arguments: [targetID])
            } else if targetIsSelf {
                // A merge into the speaker that already is the user's own is the user's choice too. The plan's own
                // pick is stored as `applied`; left that way, a later plan would not keep "To ja" there. The label
                // and the source stay.
                try db.execute(
                    sql: "UPDATE meeting_speaker SET name_status = 'confirmed' WHERE id = ?",
                    arguments: [targetID])
            }
            try Self.markNotesStale(meetingID: meetingID, in: db)
        }
    }

    // MARK: A second finalization

    /// What a speaker of the meeting carries over a new speaker plan: the user's decisions only. Read inside the
    /// plan's transaction, before its speakers are deleted.
    struct CarriedName: Equatable, Sendable {
        let speakerID: Int64
        let label: String
        /// The raw stored values, written back as they are (a value of a newer build included).
        let source: String
        let status: String
        let rejectedNames: [String]
        /// The user named the speaker (`user`) or confirmed an automatic name, or said a speaker with a name is
        /// "me": the name moves.
        let keepsName: Bool
        /// The user's own choice of who is "me" (`is_self`, `confirmed`): the flag moves.
        let keepsSelf: Bool
        /// The meeting's segments this speaker had.
        let segments: Set<Int64>
    }

    /// The speakers whose name, rejected names or "To ja" must survive a new plan, with their segments. In
    /// `channels` mode, before or after, the speakers are tracks: no choice of "me" is read from them or given to
    /// them, but a name the user typed for their own speaker is still theirs.
    static func namesToCarry(meetingID: Int64, newMode: SpeakerMode, in db: Database) throws -> [CarriedName] {
        let oldMode = try String.fetchOne(
            db, sql: "SELECT speaker_mode FROM meeting WHERE id = ?", arguments: [meetingID])
        let people = newMode != .channels && oldMode != SpeakerMode.channels.rawValue
        var segments: [Int64: Set<Int64>] = [:]
        for row in try Row.fetchAll(
            db, sql: "SELECT id, speaker_id FROM meeting_segment WHERE meeting_id = ? AND speaker_id IS NOT NULL",
            arguments: [meetingID])
        {
            let speaker: Int64 = row["speaker_id"]
            segments[speaker, default: []].insert(row["id"])
        }
        return try Row.fetchAll(
            db,
            sql: """
                SELECT id, label, is_self, name_source, name_status, rejected_names FROM meeting_speaker
                WHERE meeting_id = ? ORDER BY id
                """,
            arguments: [meetingID]
        ).compactMap { row -> CarriedName? in
            let source: String = row["name_source"]
            let status: String = row["name_status"]
            let rejected: String? = row["rejected_names"]
            let automatic = [NameSource.platform, .calendar, .transcript].map(\.rawValue).contains(source)
            let label: String = row["label"]
            let isSelf: Bool = row["is_self"]
            // The plan writes its own pick as `applied`; "To ja", a rename and a merge that involves the owner
            // leave `confirmed` (`mergeSpeaker` confirms a target that already is the owner).
            let keepsSelf = people && isSelf && status == SpeakerNameStatus.confirmed.rawValue
            // "To ja" on a speaker the user had named stores the source `self`: the name is still theirs, whether
            // or not the choice of "me" can move.
            let isNamedSelf =
                isSelf && source == NameSource.me.rawValue && status == SpeakerNameStatus.confirmed.rawValue
                && label != SpeakerLabels.me && !isNumberedLabel(label)
            let keepsName =
                source == NameSource.user.rawValue
                || (automatic && status == SpeakerNameStatus.confirmed.rawValue)
                || isNamedSelf
            let rejectedNames = decodeNames(rejected)
            guard keepsName || keepsSelf || !rejectedNames.isEmpty else { return nil }
            let id: Int64 = row["id"]
            return CarriedName(
                speakerID: id, label: label, source: source, status: status, rejectedNames: rejectedNames,
                keepsName: keepsName, keepsSelf: keepsSelf, segments: segments[id] ?? [])
        }
    }

    /// Moves the carried decisions to the new speakers, matched by shared segments (the segments survive a new plan,
    /// the speaker rows do not). A carried speaker that shares no segment with any new one is dropped with its row.
    /// The plan decides who the microphone's owner is unless the user did: the speaker matched to the user's choice
    /// is made "me" like "To ja" does it (`makeSelf`). Restoring a name never turns the plan's own pick into that
    /// choice: it stays `applied`.
    static func carryNames(
        _ carried: [CarriedName], to newIDs: [Int64], assignments: [Int64: Int], meetingID: Int64, in db: Database
    ) throws {
        guard !carried.isEmpty else { return }
        let candidates = carried.map { old in
            var shared: [Int: Int] = [:]
            for segment in old.segments {
                guard let index = assignments[segment], newIDs.indices.contains(index) else { continue }
                shared[index, default: 0] += 1
            }
            return shared.map { (new: $0.key, count: $0.value) }.sorted { ($0.count, -$0.new) > ($1.count, -$1.new) }
        }
        let matched = matchCarried(carried, candidates: candidates, newSpeakerCount: newIDs.count)
        // "To ja" first: the names are written over the labels it gives.
        if let index = matched.owner {
            let id = newIDs[index]
            if let label = try String.fetchOne(
                db, sql: "SELECT label FROM meeting_speaker WHERE id = ?", arguments: [id])
            {
                try makeSelf(speakerID: id, label: label, meetingID: meetingID, in: db)
            }
        }
        for (index, carriedIndex) in matched.names where carried[carriedIndex].keepsName {
            let old = carried[carriedIndex]
            // Without the flag a name stored as `self` is the user's; a `user` name is never `applied` except on
            // the plan's own pick, which the statement below writes.
            let source =
                old.source == NameSource.me.rawValue && !old.keepsSelf ? NameSource.user.rawValue : old.source
            let status =
                source == NameSource.user.rawValue && old.status == SpeakerNameStatus.applied.rawValue
                ? SpeakerNameStatus.confirmed.rawValue : old.status
            try db.execute(
                sql: """
                    UPDATE meeting_speaker
                    SET label = ?,
                        name_source = CASE WHEN is_self = 1 AND name_status = 'applied' THEN 'user' ELSE ? END,
                        name_status = CASE WHEN is_self = 1 AND name_status = 'applied' THEN 'applied' ELSE ? END
                    WHERE id = ?
                    """,
                arguments: [old.label, source, status, newIDs[index]])
        }
        // A speaker left without a match still gives its refused names to the new one that took most of it.
        var rejected: [Int: [String]] = [:]
        for (old, speaker) in carried.enumerated() where !speaker.rejectedNames.isEmpty {
            guard let index = matched.names.first(where: { $0.value == old })?.key ?? candidates[old].first?.new
            else { continue }
            rejected[index] = addingNames(speaker.rejectedNames, to: rejected[index] ?? [])
        }
        for (index, names) in rejected {
            try db.execute(
                sql: "UPDATE meeting_speaker SET rejected_names = ? WHERE id = ?",
                arguments: [encodeNames(names), newIDs[index]])
        }
    }

    /// Which carried speaker each new one stands for (`names`: new index to carried index, one to one) and the new
    /// speaker that gets "To ja" (`owner`). The matching is joint: an edge exists only where the two share at least
    /// one segment, and at most one carried speaker takes a new one. It maximises, in this order, the number of
    /// user names kept, keeping "To ja", and the total shared segments, so a name wins over the flag when only one
    /// of them can stay. Equal results go to the lower carried index taking the lower new index, then the next
    /// carried, and so on (an unmatched one counts as after every index), which keeps the choice deterministic.
    /// Up to `exhaustiveLimit` new speakers are searched exhaustively with a bitmask DP; a meeting with that many
    /// speakers is not expected, and beyond it a greedy augmenting matching keeps the names and then the flag
    /// without the shared-segment optimum. A speaker with only refused names is not a decision: it needs no seat,
    /// and `carryNames` joins its names onto its best match after the seating.
    static func matchCarried(
        _ carried: [CarriedName], candidates: [[(new: Int, count: Int)]], newSpeakerCount: Int
    ) -> (names: [Int: Int], owner: Int?) {
        let exhaustiveLimit = 12
        let flag = carried.indices.first { carried[$0].keepsSelf }
        let decisions = carried.indices.filter { carried[$0].keepsName || $0 == flag }
        guard !decisions.isEmpty, newSpeakerCount > 0 else { return ([:], nil) }
        let edges = decisions.map { old in
            candidates[old].filter { $0.new >= 0 && $0.new < newSpeakerCount && $0.count > 0 }
        }
        let seats =
            newSpeakerCount <= exhaustiveLimit
            ? exhaustiveMatching(
                decisions: decisions, edges: edges, carried: carried, flag: flag,
                newSpeakerCount: newSpeakerCount)
            : greedyMatching(decisions: decisions, edges: edges, carried: carried, flag: flag)
        return (seats, flag.flatMap { old in seats.first { $0.value == old }?.key })
    }

    /// The three goals of the matching, compared in this order.
    private struct MatchGoal: Equatable {
        var names: Int
        var keepsSelf: Bool
        var shared: Int
    }

    private static func goalIsBetter(_ goal: MatchGoal, than other: MatchGoal) -> Bool {
        if goal.names != other.names { return goal.names > other.names }
        if goal.keepsSelf != other.keepsSelf { return goal.keepsSelf && !other.keepsSelf }
        return goal.shared > other.shared
    }

    /// The deterministic tie-break: the lower new index for the earlier carried speaker wins; `-1` (unmatched)
    /// counts as after every index.
    private static func pathIsBetter(_ path: [Int], than other: [Int]) -> Bool {
        for (left, right) in zip(path, other) where left != right {
            if left < 0 { return false }
            if right < 0 { return true }
            return left < right
        }
        return false
    }

    /// The bitmask DP over the new speakers: `goals[mask]` is the best result after the decisions so far that use
    /// exactly `mask`, and `paths[mask]` the assignment that reached it (`-1` for a decision left unmatched).
    private static func exhaustiveMatching(
        decisions: [Int], edges: [[(new: Int, count: Int)]], carried: [CarriedName], flag: Int?,
        newSpeakerCount: Int
    ) -> [Int: Int] {
        let stateCount = 1 << newSpeakerCount
        var goals = [MatchGoal?](repeating: nil, count: stateCount)
        var paths = [[Int]](repeating: [], count: stateCount)
        goals[0] = MatchGoal(names: 0, keepsSelf: false, shared: 0)
        for (position, old) in decisions.enumerated() {
            var nextGoals = [MatchGoal?](repeating: nil, count: stateCount)
            var nextPaths = [[Int]](repeating: [], count: stateCount)
            for mask in 0..<stateCount {
                guard let goal = goals[mask] else { continue }
                record(goal, path: paths[mask] + [-1], at: mask, goals: &nextGoals, paths: &nextPaths)
                for edge in edges[position] {
                    let bit = 1 << edge.new
                    guard mask & bit == 0 else { continue }
                    var next = goal
                    if carried[old].keepsName { next.names += 1 }
                    if old == flag { next.keepsSelf = true }
                    next.shared += edge.count
                    record(
                        next, path: paths[mask] + [edge.new], at: mask | bit,
                        goals: &nextGoals, paths: &nextPaths)
                }
            }
            goals = nextGoals
            paths = nextPaths
        }
        var bestMask: Int?
        var bestGoal: MatchGoal?
        for mask in 0..<stateCount {
            guard let goal = goals[mask] else { continue }
            if let currentGoal = bestGoal, let currentMask = bestMask,
                !goalIsBetter(goal, than: currentGoal),
                !(goal == currentGoal && pathIsBetter(paths[mask], than: paths[currentMask]))
            {
                continue
            }
            bestMask = mask
            bestGoal = goal
        }
        guard let bestMask else { return [:] }
        var seats: [Int: Int] = [:]
        for (position, old) in decisions.enumerated() {
            let new = paths[bestMask][position]
            if new >= 0 { seats[new] = old }
        }
        return seats
    }

    private static func record(
        _ goal: MatchGoal, path: [Int], at mask: Int, goals: inout [MatchGoal?], paths: inout [[Int]]
    ) {
        if let current = goals[mask],
            !goalIsBetter(goal, than: current), !(goal == current && pathIsBetter(path, than: paths[mask]))
        {
            return
        }
        goals[mask] = goal
        paths[mask] = path
    }

    /// The fallback for an unusually large plan: augmenting-path matching over the names, then "To ja", so neither
    /// is lost when a seat exists. It does not optimise the shared segments.
    private static func greedyMatching(
        decisions: [Int], edges: [[(new: Int, count: Int)]], carried: [CarriedName], flag: Int?
    ) -> [Int: Int] {
        var seatOfNew: [Int: Int] = [:]
        func augment(_ position: Int, _ visited: inout Set<Int>) -> Bool {
            guard visited.insert(position).inserted else { return false }
            for edge in edges[position] {
                if let holder = seatOfNew[edge.new], !augment(holder, &visited) { continue }
                seatOfNew[edge.new] = decisions[position]
                return true
            }
            return false
        }
        for (position, old) in decisions.enumerated() where carried[old].keepsName {
            var visited: Set<Int> = []
            _ = augment(position, &visited)
        }
        if let flag, let position = decisions.firstIndex(of: flag),
            !seatOfNew.values.contains(flag)
        {
            var visited: Set<Int> = []
            _ = augment(position, &visited)
        }
        return seatOfNew
    }

    // MARK: Helpers

    private static func markNotesStale(meetingID: Int64, in db: Database) throws {
        try db.execute(
            sql: """
                UPDATE meeting SET notes_status = 'stale'
                WHERE id = ? AND (notes_markdown IS NOT NULL OR notes_status = 'running')
                """,
            arguments: [meetingID])
    }

    /// `names` with those of `more` it does not have yet, whatever their case.
    private static func addingNames(_ more: [String], to names: [String]) -> [String] {
        more.reduce(into: names) { result, name in
            if !result.contains(where: { $0.lowercased() == name.lowercased() }) { result.append(name) }
        }
    }

    /// `rejected_names` is a JSON array of strings; NULL or anything else reads as no names.
    static func decodeNames(_ json: String?) -> [String] {
        guard let data = json?.data(using: .utf8),
            let names = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return names
    }

    static func encodeNames(_ names: [String]) -> String {
        guard let data = try? JSONEncoder().encode(names), let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }
}
