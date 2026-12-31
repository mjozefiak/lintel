import Foundation
import LintelKit

/// Speakers in the transcript: the answers to name suggestions (speaker names, step 1.6b), renaming and "This is
/// me" (LIN-144). They belong to the note's owner: all go through `NoteSourceEditing` (wired like the title's
/// rename), never into `notes.sqlite`. Names are never logged.
/// One change of a speaker that ⌘Z takes back and ⇧⌘Z does again.
private struct SpeakerStep {
    let undo: @MainActor () async throws -> Void
    let redo: @MainActor () async throws -> Void
}

extension NotesWorkspaceModel {
    /// Called with every read of a live note's content: a source that can answer gets the handler, one that cannot
    /// (or a source that stopped supporting it) gets none, so the transcript shows no suggestion.
    func wireSpeakerSuggestions(_ document: NoteDocumentModel, editable: Bool) {
        if editable {
            let id = document.id
            document.speakerNaming.perform = { [weak self, weak document] change in
                guard let self, let document else { return }
                self.changeSpeaker(change, of: document)
            }
            document.answerSpeakerSuggestion = { [weak self, weak document] speakerID, name, confirm in
                // The flag is set before the task starts, so a second click in the same moment sends nothing.
                guard let self, let document, Self.beginAnswer(document, speakerID: speakerID) else { return }
                document.speakerNaming.offer = nil
                Task {
                    await self.sendAnswer(id, document: document, speakerID: speakerID, name: name, confirm: confirm)
                }
            }
        } else {
            document.answerSpeakerSuggestion = nil
            document.speakerNaming.perform = nil
        }
        document.canEditSpeakers = editable
    }

    // MARK: Renaming and "This is me" (LIN-144)

    /// Sends the change after the ones before it. A failure says so in the strip and the old names stay; a success
    /// reads the note again and can be undone.
    func changeSpeaker(_ change: SpeakerChange, of document: NoteDocumentModel) {
        guard case .live(let key) = document.id else { return }
        enqueue(on: document) { [weak self, weak document] in
            guard let self, let document else { return }
            switch change {
            case .rename(let place, let name):
                guard let old = document.speakers.first(where: { $0.id == place.speakerID })?.name, old != name
                else { return }
                if try await asksToMerge(document, key: key, place: place, name: name) { return }
                try await rename(document, key: key, speakerID: place.speakerID, to: name)
            case .keepSeparate(let speakerID, let name):
                try await rename(document, key: key, speakerID: speakerID, to: name)
            case .confirmSeparate(let speakerID, let name):
                try await environment.confirmSpeakerName(key, speakerID, name)
                await reread(document)
            case .merge(let speakerID, let targetID):
                try await environment.mergeSpeakers(key, speakerID, targetID)
                // A merge cannot be taken back, and ⌘Z must not take back an earlier change in its place.
                document.speakerNaming.undoManager.removeAllActions()
                document.speakerNaming.showsNotice = true
                await reread(document)
            case .markSelf(let speakerID):
                try await markSelf(document, key: key, speakerID: speakerID)
            }
        }
    }

    private func rename(
        _ document: NoteDocumentModel, key: NoteKey, speakerID: String, to name: String
    ) async throws {
        guard let old = document.speakers.first(where: { $0.id == speakerID })?.name, old != name else { return }
        var mark = try await environment.renameSpeaker(key, speakerID, name)
        document.speakerNaming.showsNotice = true
        await reread(document)
        guard mark != nil else { return }
        register(
            SpeakerStep(
                undo: { [weak self, weak document] in
                    // Renamed again somewhere else since: that name stays.
                    guard let self, let taken = mark,
                        document?.speakers.first(where: { $0.id == speakerID })?.name == name
                    else { return }
                    mark = nil
                    try await self.environment.undoRenameSpeaker(key, taken)
                },
                redo: { [weak self, weak document] in
                    guard let self, document?.speakers.first(where: { $0.id == speakerID })?.name == old else {
                        return
                    }
                    mark = try await self.environment.renameSpeaker(key, speakerID, name)
                }), on: document)
    }

    private func markSelf(_ document: NoteDocumentModel, key: NoteKey, speakerID: String) async throws {
        let selfBefore = document.speakers.filter(\.isSelf).map(\.id)
        var mark = try await environment.markSelf(key, speakerID)
        document.speakerNaming.showsNotice = true
        await reread(document)
        guard mark != nil else { return }
        register(
            SpeakerStep(
                undo: { [weak self] in
                    guard let self, let taken = mark else { return }
                    mark = nil
                    try await self.environment.undoMarkSelf(key, taken)
                },
                redo: { [weak self, weak document] in
                    // Only onto the state the undo left.
                    guard let self, let document,
                        document.speakers.filter(\.isSelf).map(\.id) == selfBefore,
                        document.speakers.first(where: { $0.id == speakerID })?.canMarkSelf == true
                    else { return }
                    mark = try await self.environment.markSelf(key, speakerID)
                }), on: document)
    }

    /// Puts the merge question up when the owner says another speaker has the name; `false` when the name is free.
    private func asksToMerge(
        _ document: NoteDocumentModel, key: NoteKey, place: SpeakerPlace, name: String,
        confirmsSuggestion: Bool = false
    ) async throws -> Bool {
        guard let targetID = try await environment.speakerHolding(key, name, place.speakerID),
            let target = document.speakers.first(where: { $0.id == targetID })
        else { return false }
        document.speakerNaming.offer = SpeakerMergeOffer(
            place: place, targetID: targetID, targetName: target.name, name: name,
            confirmsSuggestion: confirmsSuggestion)
        return true
    }

    /// ⌘Z outside text: takes back the last change of a speaker in the transcript on screen. `false` leaves the key
    /// to whoever else wants it.
    @discardableResult
    func undoSpeakerChange() -> Bool {
        guard !hidesContent, palette == nil, let document = shownTranscript,
            document.speakerNaming.undoManager.canUndo
        else { return false }
        document.speakerNaming.undoManager.undo()
        return true
    }

    /// ⇧⌘Z outside text: does the change ⌘Z took back again.
    @discardableResult
    func redoSpeakerChange() -> Bool {
        guard !hidesContent, palette == nil, let document = shownTranscript,
            document.speakerNaming.undoManager.canRedo
        else { return false }
        document.speakerNaming.undoManager.redo()
        return true
    }

    /// The document whose transcript is on screen: in the full window, else in the list's preview.
    var shownTranscript: NoteDocumentModel? {
        if let document = currentDocument {
            let isShown =
                document.layerID == NoteDocumentModel.transcriptLayerID && !document.showsMine
                && !document.isEditing && document.compare == nil && !showsFullWindowActions
            return isShown ? document : nil
        }
        guard !explorer.showsInbox, previewTab == .transcript else { return nil }
        return previewDocument
    }

    /// Puts a change that just happened on the undo stack; run from the stack, it files itself on the other one at
    /// once (the manager wants it in the same turn) and then does the work in line.
    private func register(_ step: SpeakerStep, on document: NoteDocumentModel, undoes: Bool = true) {
        let manager = document.speakerNaming.undoManager
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: document.speakerNaming) { [weak self, weak document] _ in
            MainActor.assumeIsolated {
                guard let self, let document else { return }
                self.register(step, on: document, undoes: !undoes)
                self.enqueue(on: document) { [weak self, weak document] in
                    do {
                        if undoes { try await step.undo() } else { try await step.redo() }
                    } catch {
                        // A refused step changed nothing, but what refused it may not be on screen yet.
                        if let document { await self?.reread(document) }
                        throw error
                    }
                    if let document { await self?.reread(document) }
                }
            }
        }
        manager.endUndoGrouping()
    }

    private func enqueue(on document: NoteDocumentModel, _ step: @escaping @MainActor () async throws -> Void) {
        let previous = document.speakerNaming.work
        document.speakerNaming.work = Task { [weak document] in
            await previous?.value
            document?.actionFailed = false
            do {
                try await step()
            } catch {
                document?.actionFailed = true
            }
        }
    }

    /// Reads the note of a document that is still the one on screen.
    private func reread(_ document: NoteDocumentModel) async {
        guard documents[document.id] === document else { return }
        await loadContent(document.id)
    }

    /// Sends Yes or No to the owner. On success the note is read again (the speaker's name, or its plain label after
    /// No); on any error nothing changes and the strip "That didn’t finish. Nothing was changed." says so. The name
    /// is never logged.
    func answerSpeakerSuggestion(
        _ id: NoteItemID, document: NoteDocumentModel, speakerID: String, name: String, confirm: Bool
    ) async {
        guard Self.beginAnswer(document, speakerID: speakerID) else { return }
        await sendAnswer(id, document: document, speakerID: speakerID, name: name, confirm: confirm)
    }

    /// Marks the answer as on its way; `false` while another one for this note still is.
    private static func beginAnswer(_ document: NoteDocumentModel, speakerID: String) -> Bool {
        guard document.answeringSpeaker == nil else { return false }
        document.answeringSpeaker = speakerID
        return true
    }

    private func sendAnswer(
        _ id: NoteItemID, document: NoteDocumentModel, speakerID: String, name: String, confirm: Bool
    ) async {
        defer { document.answeringSpeaker = nil }
        guard case .live(let key) = id else { return }
        document.actionFailed = false
        do {
            if confirm {
                let place = SpeakerPlace(speakerID: speakerID, block: document.firstBlockOfSpeaker[speakerID] ?? 0)
                if try await asksToMerge(
                    document, key: key, place: place, name: name, confirmsSuggestion: true)
                {
                    return
                }
                try await environment.confirmSpeakerName(key, speakerID, name)
            } else {
                try await environment.rejectSpeakerName(key, speakerID, name)
            }
        } catch {
            document.actionFailed = true
            return
        }
        guard documents[id] === document else { return }
        await loadContent(id)
    }
}

extension NotesWorkspaceModel.Environment {
    /// Renaming and "This is me" go to the note's owner, as the source of the note is now.
    mutating func installSpeakerEditing() {
        let library = library
        renameSpeaker = { key, speakerID, name in
            try await library.speakerEditing(of: key).renameSpeakerUndoably(key, speakerID: speakerID, to: name)
        }
        undoRenameSpeaker = { key, mark in
            try await library.speakerEditing(of: key).undoRenameSpeaker(key, mark)
        }
        markSelf = { key, speakerID in
            try await library.speakerEditing(of: key).markSelfUndoably(key, speakerID: speakerID)
        }
        undoMarkSelf = { key, mark in
            try await library.speakerEditing(of: key).undoMarkSelf(key, mark)
        }
        speakerHolding = { key, name, speakerID in
            try await library.speakerEditing(of: key).speakerHolding(key, name: name, besides: speakerID)
        }
        mergeSpeakers = { key, speakerID, targetID in
            try await library.speakerEditing(of: key).mergeSpeakers(key, speakerID: speakerID, into: targetID)
        }
    }
}

extension NoteLibrary {
    /// The note's owner as the one who takes edits; `NoteEditingError.unsupported` for a source that is off or
    /// cannot.
    func speakerEditing(of key: NoteKey) async throws -> any NoteSourceEditing {
        guard let editing = await source(for: key) as? any NoteSourceEditing else {
            throw NoteEditingError.unsupported
        }
        return editing
    }

    /// Yes (`confirm`) or No on a speaker name suggestion, sent to the note's owner. A source that is off or cannot
    /// answer throws `NoteEditingError.unsupported`; the owner's own errors pass through.
    func answerSpeakerName(_ key: NoteKey, speakerID: String, name: String, confirm: Bool) async throws {
        guard let editing = await source(for: key) as? any NoteSourceEditing else {
            throw NoteEditingError.unsupported
        }
        if confirm {
            try await editing.confirmSpeakerName(key, speakerID: speakerID, name: name)
        } else {
            try await editing.rejectSpeakerName(key, speakerID: speakerID, name: name)
        }
    }
}
