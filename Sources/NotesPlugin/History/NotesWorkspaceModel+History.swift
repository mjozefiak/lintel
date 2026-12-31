import Foundation
import LintelKit

/// History, Compare and Restore of the open note (step 4.5). History is read from `notes.sqlite` for the layer on
/// screen; Restore goes through the layer's one writer, so it flushes typed text first and moves the head with
/// compare-and-set like every other head-moving write.
extension NotesWorkspaceModel {
    /// The History tab is on screen, so writes elsewhere (a reload after editing) refresh it.
    var showsHistory: Bool { inspectorVisible && inspectorTab == .history }

    func refreshHistoryIfShown(_ id: NoteItemID) async {
        guard showsHistory else { return }
        await loadHistory(for: id)
    }

    /// Reads the history of the layer the document shows. A reload keeps the list on screen until the new one is in.
    func loadHistory(for id: NoteItemID) async {
        guard await readHistory(for: id) else { return }
        rereadPane(id, isHistory: true) { await self.readHistory(for: id) }
    }

    /// One read; `true` when something was deleted while the store was read, so its answer is not shown.
    private func readHistory(for id: NoteItemID) async -> Bool {
        guard let document = documents[id] else { return false }
        guard let layer = document.layerID else {
            // A loaded note without a layer has no history to show: an interrupted meeting has no transcript yet
            // (#383). The read waits while the note itself loads, and runs once the layer arrives.
            if document.phase == .loaded { document.setHistory(.none) }
            return false
        }
        if document.history == .idle { document.setHistory(.loading) }
        let began = changeNumber(of: id)
        let state = await environment.loadHistory(id, layer)
        guard began == changeNumber(of: id) else { return true }
        // The tab closed, or the document moved to another layer while the store was read.
        guard documents[id] === document, document.layerID == layer else { return false }
        document.setHistory(state)
        return false
    }

    func selectInspectorTab(_ tab: NoteInspectorTab) {
        inspectorTab = tab
        if tab == .history, let id = currentID { Task { await loadHistory(for: id) } }
    }

    /// Whether Restore is offered: the store can be written, the document is not a detached overlay and the layer
    /// on screen may be changed.
    func canRestore(_ document: NoteDocumentModel, _ snapshot: HistorySnapshot) -> Bool {
        environment.canEditNotes && !snapshot.isDetached && !document.lock.isActive
            && document.selectedLayer?.isEditable != false
    }

    // MARK: Compare

    /// Compare: the revision against the applied one before it (a proposal: against the revision it would replace).
    func showCompare(revisionID: Int64) async {
        guard let id = currentID, let document = documents[id], case .loaded(let snapshot) = document.history,
            let revision = snapshot.revisions.first(where: { $0.id == revisionID }),
            let base = baseRevision(of: revision, in: snapshot)
        else { return }
        let isProposal = revision.state == .proposed
        leaveFullWindowActions()
        // The editor holds typed text the history does not know yet: write it, then leave it.
        if let session = document.session {
            await session.flush(closingSession: true)
            document.leaveEditing()
        }
        document.setCompare(
            CompareState(
                layer: snapshot.layer, revisionID: revisionID, baseAuthor: NoteAuthor(rawValue: base.author),
                baseDate: base.createdAt, author: NoteAuthor(rawValue: revision.author), date: revision.createdAt,
                result: NoteHistory.compare(revision, against: base), proposalID: isProposal ? revision.id : nil,
                baseHeadID: isProposal ? base.id : nil))
    }

    func closeCompare() {
        currentDocument?.setCompare(nil)
    }

    private func baseRevision(of revision: RevisionRecord, in snapshot: HistorySnapshot) -> RevisionRecord? {
        // A proposal is compared with the head it would replace, whichever revisions came after it.
        if revision.state == .proposed { return snapshot.revisions.first { $0.id == snapshot.headID } }
        return snapshot.revisions.filter { $0.seq < revision.seq && $0.state == .applied }.max { $0.seq < $1.seq }
    }

    /// The newest revision kept aside after a compare-and-set loss ("Your edits were kept as a proposal").
    func showProposalCompare() async {
        guard let id = currentID else { return }
        await loadHistory(for: id)
        guard let document = documents[id], case .loaded(let snapshot) = document.history,
            let proposal = snapshot.revisions.filter({ $0.state == .proposed }).max(by: { $0.seq < $1.seq })
        else { return }
        await showCompare(revisionID: proposal.id)
    }

    // MARK: Apply and Discard (step 6.3)

    /// Apply and Discard are offered like Restore: the store can be written, the layer is not a detached overlay and
    /// no agent run holds the lock.
    func canResolveProposals(_ document: NoteDocumentModel, _ snapshot: HistorySnapshot) -> Bool {
        canRestore(document, snapshot)
    }

    /// Apply: the proposal becomes a new applied revision on top of the head it was compared with (compare-and-set:
    /// a moved head, or typed text, writes nothing). The earlier text stays in History.
    func applyProposal(revisionID: Int64) async {
        guard let id = currentID, let document = documents[id], let layer = document.layerID,
            case .loaded(let snapshot) = document.history, canResolveProposals(document, snapshot),
            let proposal = snapshot.revisions.first(where: { $0.id == revisionID && $0.state == .proposed })
        else { return }
        leaveFullWindowActions()
        // What the user compared is the head of the compare on screen, else the head the history shows.
        let head = document.compare?.proposalID == proposal.id ? document.compare?.baseHeadID : snapshot.headID
        if let session = document.session {
            await session.flush(closingSession: true)
            document.leaveEditing()
            // The note left the screen during the flush: a writer is taken only for a note that is shown, so the
            // registry never holds one that no leave will release.
            guard documents[id] === document else { return }
        }
        document.setCompare(nil)
        switch await environment.applyProposal(id, layer, revisionID, head ?? snapshot.headID) {
        case nil: show(.proposalApplied)
        case .changed?: show(.proposalChanged)
        default: show(.proposalFailed)
        }
        await loadContent(id)
        await loadHistory(for: id)
    }

    /// Discard: the proposal is set aside (the row stays in the store, hidden from History); the text is unchanged.
    /// A proposal that holds the user's own text (`human`) is not discarded at once: `pendingDiscard` asks first,
    /// and only `confirmDiscard` removes it (spec: never discard user text silently).
    func discardProposal(revisionID: Int64) async {
        guard let id = currentID, let document = documents[id],
            case .loaded(let snapshot) = document.history, canResolveProposals(document, snapshot),
            let entry = snapshot.revisions.first(where: { $0.id == revisionID && $0.state == .proposed })
        else { return }
        if entry.author == "human" {
            document.setPendingDiscard(revisionID)
            return
        }
        await performDiscard(revisionID: revisionID, confirmed: false)
    }

    /// The user confirmed that their own kept text goes.
    func confirmDiscard(revisionID: Int64) async {
        guard let id = currentID, documents[id]?.pendingDiscard == revisionID else { return }
        await performDiscard(revisionID: revisionID, confirmed: true)
    }

    func isDiscardPending(revisionID: Int64) -> Bool {
        currentID.flatMap { documents[$0]?.pendingDiscard } == revisionID
    }

    func cancelDiscard() {
        guard let id = currentID else { return }
        documents[id]?.setPendingDiscard(nil)
    }

    private func performDiscard(revisionID: Int64, confirmed: Bool) async {
        guard let id = currentID, let document = documents[id], let layer = document.layerID,
            case .loaded(let snapshot) = document.history, canResolveProposals(document, snapshot),
            snapshot.revisions.contains(where: { $0.id == revisionID && $0.state == .proposed })
        else { return }
        document.setPendingDiscard(nil)
        document.setCompare(nil)
        switch await environment.discardProposal(id, layer, revisionID, confirmed) {
        case nil: show(.proposalDiscarded)
        default: show(.proposalFailed)
        }
        await loadContent(id)
        await loadHistory(for: id)
    }

    // MARK: Restore

    /// Restore: a NEW `human` revision with the text and authors of an earlier one, so nothing in the chain is
    /// lost. Typed text is written first (the writer flushes before it moves the head).
    func restore(revisionID: Int64) async {
        guard let id = currentID, let document = documents[id], let layer = document.layerID,
            case .loaded(let snapshot) = document.history, canRestore(document, snapshot),
            snapshot.revisions.contains(where: { $0.id == revisionID && $0.state == .applied })
        else { return }
        leaveFullWindowActions()
        if let session = document.session {
            await session.flush(closingSession: true)
            document.leaveEditing()
            // The note left the screen during the flush: a writer is taken only for a note that is shown, so the
            // registry never holds one that no leave will release.
            guard documents[id] === document else { return }
        }
        document.setCompare(nil)
        switch await environment.restoreRevision(id, layer, revisionID) {
        case nil: show(.restored)
        case .changed?: show(.restoreChanged)
        case .readOnly?: show(.restoreReadOnly)
        case .badTarget?: show(.restoreTargetInvalid)
        case .other?, .needsConfirmation?: show(.restoreFailed)
        }
        await loadContent(id)
        await loadHistory(for: id)
    }
}
