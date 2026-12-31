import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The workspace over a meeting whose owner renames speakers and marks the user (LIN-144), answered in memory.
@MainActor
private final class NamingRig {
    static let key = Fixtures.key("meetings", "orchard")
    static let speakerOfBlock = ["1", "2", "2", "1"]

    let source = ScriptedNoteSource(
        "meetings", items: [Fixtures.summary("meetings", "orchard", secondsAgo: 60, title: "Orchard")])
    var model: NotesWorkspaceModel
    var speakers = [
        NoteSpeaker(id: "1", name: "Kasia"), NoteSpeaker(id: "2", name: "Speaker 2", canMarkSelf: true),
    ]
    var renames: [String] = []
    var marks: [String] = []
    var merges: [String] = []
    var confirmed: [String] = []
    var undone: [NoteSelfMark] = []
    var failure: (any Error)?
    var undoneRenames = 0
    /// The speaker each rename mark puts back.
    private var renamed: [NoteRenameMark: NoteSpeaker] = [:]
    /// What `markSelf` answers with; `nil` for an owner that cannot take it back.
    var mark: NoteSelfMark? = NoteSelfMark()

    init() {
        source.contents[Self.key] = Self.content(speakers, summary: source.items[0])
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([source])), pasteboard: RecordingPasteboard())
        model = NotesWorkspaceModel(environment: environment)
        environment.renameSpeaker = { [unowned self] _, speakerID, name in
            self.renames.append("\(speakerID)|\(name)")
            if let failure = self.failure { throw failure }
            let before = self.speakers.first { $0.id == speakerID }
            self.change { speakers in
                for index in speakers.indices where speakers[index].id == speakerID { speakers[index].name = name }
            }
            let mark = NoteRenameMark()
            self.renamed[mark] = before
            return mark
        }
        environment.undoRenameSpeaker = { [unowned self] _, mark in
            self.undoneRenames += 1
            if let failure = self.failure { throw failure }
            guard let before = self.renamed.removeValue(forKey: mark) else { throw NoteEditingError.unsupported }
            self.change { speakers in
                for index in speakers.indices where speakers[index].id == before.id { speakers[index] = before }
            }
        }
        environment.markSelf = { [unowned self] _, speakerID in
            self.marks.append(speakerID)
            if let failure = self.failure { throw failure }
            self.change { speakers in
                for index in speakers.indices where speakers[index].id == speakerID {
                    speakers[index].isSelf = true
                    speakers[index].canMarkSelf = false
                }
            }
            return self.mark
        }
        environment.speakerHolding = { [unowned self] _, name, speakerID in
            self.speakers.first { $0.id != speakerID && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }?
                .id
        }
        environment.mergeSpeakers = { [unowned self] _, speakerID, targetID in
            self.merges.append("\(speakerID)>\(targetID)")
            if let failure = self.failure { throw failure }
            self.change { speakers in speakers.removeAll { $0.id == speakerID } }
            let merged = Self.speakerOfBlock.map { $0 == speakerID ? targetID : $0 }
            self.source.contents[Self.key] = Self.content(self.speakers, summary: self.source.items[0], of: merged)
        }
        environment.confirmSpeakerName = { [unowned self] _, speakerID, name in
            self.confirmed.append("\(speakerID)|\(name)")
            self.change { speakers in
                for index in speakers.indices where speakers[index].id == speakerID {
                    speakers[index].name = name
                    speakers[index].nameStatus = .confirmed
                    speakers[index].suggestion = nil
                }
            }
        }
        environment.undoMarkSelf = { [unowned self] _, mark in
            self.undone.append(mark)
            if let failure = self.failure { throw failure }
            self.change { speakers in
                speakers[1].isSelf = false
                speakers[1].canMarkSelf = true
            }
        }
        model = NotesWorkspaceModel(environment: environment)
    }

    func change(_ edit: (inout [NoteSpeaker]) -> Void) {
        edit(&speakers)
        source.contents[Self.key] = Self.content(speakers, summary: source.items[0])
    }

    static func content(
        _ speakers: [NoteSpeaker], summary: NoteSummary, of speakerOfBlock: [String] = speakerOfBlock
    ) -> NoteContent {
        let texts = ["Let us start.", "I will send the build.", "Today.", "Thanks."]
        return NoteContent(
            summary: summary,
            layers: [
                NoteLayer(id: "notes", author: .agent, markdown: "Ship it.", version: "1"),
                NoteLayer(
                    id: "transcript", author: .stt, markdown: texts.joined(separator: "\n\n"),
                    provenance: speakerOfBlock.enumerated().map { index, speaker in
                        NoteBlockProvenance(
                            blockIndex: index, speakerID: speaker, startMs: index * 1000, segmentRef: "\(index)")
                    }, version: "1"),
            ], speakers: speakers)
    }

    /// Opens the meeting on its transcript.
    func open() async throws -> NoteDocumentModel {
        await model.refresh()
        let item = NoteItemID.live(Self.key)
        model.open(item)
        await model.loadContent(item)
        let document = try #require(model.documents[item])
        document.selectLayer("transcript")
        return document
    }

    static func names(_ document: NoteDocumentModel) -> [String?] {
        document.blocks.map { document.speakerName(of: $0) }
    }

    /// Types a name into the field of speaker 2's first row and leaves it, then waits for the owner.
    static func rename(_ document: NoteDocumentModel, to name: String) async {
        document.beginRenaming(SpeakerPlace(speakerID: "2", block: 1))
        document.speakerNaming.draft = name
        document.commitRenaming()
        await document.speakerNaming.work?.value
    }
}

@MainActor
@Suite("Notes: renaming a speaker and This is me in the transcript (LIN-144)")
struct NotesSpeakerNamingTests {
    /// The note is drawn outside any window: nothing shows and nothing takes the keyboard.
    @Test func aChangedNameNotSavedYetHoldsTheNote() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        let host = NSHostingView(
            rootView: NoteDocumentView(model: rig.model, document: document).environment(rig.model.preferences))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        func draw() async {
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await draw()
        document.beginRenaming(SpeakerPlace(speakerID: "2", block: 1))
        await draw()
        #expect(!document.holdsEditor, "the name as it is holds nothing")
        document.speakerNaming.draft = "Tomek"
        await draw()
        #expect(document.holdsEditor)
        document.speakerNaming.draft = "Speaker 2"
        await draw()
        #expect(!document.holdsEditor)
        document.speakerNaming.draft = "Tomek"
        await draw()
        document.cancelRenaming()
        await draw()
        #expect(!document.holdsEditor)
    }

    @Test func aNewNameIsOnEveryRowOfTheSpeakerAndOneUndoPutsTheOldOneBack() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        #expect(!document.speakerNaming.showsNotice)
        #expect(!rig.model.undoSpeakerChange(), "nothing to undo yet")
        await NamingRig.rename(document, to: "  Tomek \u{200B}")
        #expect(rig.renames == ["2|Tomek"])
        #expect(NamingRig.names(document) == ["Kasia", "Tomek", "Tomek", "Kasia"])
        #expect(document.speakerNaming.showsNotice)
        #expect(document.speakerNaming.editor == nil)
        #expect(!rig.model.redoSpeakerChange(), "nothing was taken back yet")
        #expect(rig.model.undoSpeakerChange())
        await document.speakerNaming.work?.value
        // Taken back through the owner's mark, not typed in again as a new name.
        #expect(rig.renames == ["2|Tomek"] && rig.undoneRenames == 1)
        #expect(NamingRig.names(document) == ["Kasia", "Speaker 2", "Speaker 2", "Kasia"])
        #expect(!rig.model.undoSpeakerChange(), "one change is one step")
        #expect(rig.model.redoSpeakerChange())
        await document.speakerNaming.work?.value
        #expect(rig.renames == ["2|Tomek", "2|Tomek"])
        #expect(NamingRig.names(document) == ["Kasia", "Tomek", "Tomek", "Kasia"])
        #expect(!rig.model.redoSpeakerChange())
        #expect(rig.model.undoSpeakerChange())
        await document.speakerNaming.work?.value
        #expect(rig.undoneRenames == 2)
        #expect(NamingRig.names(document) == ["Kasia", "Speaker 2", "Speaker 2", "Kasia"])
    }

    @Test func redoDoesNothingOnceTheNameChangedAndANewChangeEndsIt() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        await NamingRig.rename(document, to: "Tomek")
        rig.model.undoSpeakerChange()
        await document.speakerNaming.work?.value
        rig.change { $0[1].name = "Ola" }
        await rig.model.loadContent(document.id)
        #expect(rig.model.redoSpeakerChange())
        await document.speakerNaming.work?.value
        #expect(rig.renames == ["2|Tomek"])
        #expect(!document.actionFailed)
        await NamingRig.rename(document, to: "Ewa")
        #expect(!rig.model.redoSpeakerChange())
    }

    @Test(arguments: ["", "   ", "\u{3164}\u{200B}", "Speaker 2"])
    func anEmptyOrUnchangedNameChangesNothing(_ name: String) async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        await NamingRig.rename(document, to: name)
        #expect(rig.renames.isEmpty)
        #expect(document.speakerNaming.editor == nil)
        #expect(!document.speakerNaming.showsNotice)
    }

    /// "Speaker 2 · who is this?" of a card: the transcript with that speaker's name as a field, also when the note was
    /// not read yet, and what is typed renames them in the whole meeting.
    @Test(arguments: [false, true])
    func askingWhoASpeakerIsOpensTheNameFieldAndTheNameGoesTheUsualWay(isRead: Bool) async throws {
        let rig = NamingRig()
        if isRead { _ = try await rig.open() } else { await rig.model.refresh() }
        rig.model.showSpeaker("2", of: NamingRig.key)
        let item = NoteItemID.live(NamingRig.key)
        await rig.model.loadPreview(item)
        let document = try #require(rig.model.documents[item])
        #expect(document.layerID == NoteDocumentModel.transcriptLayerID)
        #expect(document.speakerNaming.editor == SpeakerPlace(speakerID: "2", block: 1))
        #expect(document.speakerNaming.draft == "Speaker 2" && document.highlightedBlock == 1)
        #expect(rig.renames.isEmpty, "asking changes nothing")
        document.speakerNaming.draft = "Tomek"
        document.commitRenaming()
        await document.speakerNaming.work?.value
        #expect(rig.renames == ["2|Tomek"])
        #expect(NamingRig.names(document) == ["Kasia", "Tomek", "Tomek", "Kasia"])
    }

    @Test func askingWhoAGoneSpeakerIsShowsTheTranscriptAndNoField() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        rig.model.showSpeaker("9", of: NamingRig.key)
        #expect(document.speakerNaming.editor == nil && rig.renames.isEmpty)
    }

    /// Not switched on: the words and the look of the button wait for Design and the owner.
    @Test func theWhoIsThisButtonIsOff() {
        #expect(!ActionUnnamedVoice.isEnabled)
        #expect(!ActionCardContext(appName: "Jira").namesVoices)
    }

    @Test func escapeKeepsTheOldName() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        document.beginRenaming(SpeakerPlace(speakerID: "2", block: 1))
        #expect(document.speakerNaming.draft == "Speaker 2")
        document.speakerNaming.draft = "Tomek"
        document.cancelRenaming()
        // The field loses the keyboard after Escape: that saves nothing.
        document.commitRenaming(at: SpeakerPlace(speakerID: "2", block: 1))
        #expect(rig.renames.isEmpty)
        #expect(document.speakerNaming.work == nil)
    }

    @Test func openingAnotherNameSavesTheFirstAndItsLateFocusLossDoesNotCloseTheSecond() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        let first = SpeakerPlace(speakerID: "2", block: 1)
        let second = SpeakerPlace(speakerID: "1", block: 0)
        document.beginRenaming(first)
        document.speakerNaming.draft = "Tomek"
        document.beginRenaming(second)
        document.commitRenaming(at: first)
        #expect(document.speakerNaming.editor == second)
        await document.speakerNaming.work?.value
        #expect(rig.renames == ["2|Tomek"])
    }

    @Test func aFailedWriteShowsTheStripKeepsTheOldNameAndLeavesNothingToUndo() async throws {
        let rig = NamingRig()
        rig.failure = NoteEditingError.unsupported
        let document = try await rig.open()
        await NamingRig.rename(document, to: "Tomek")
        #expect(document.actionFailed)
        #expect(rig.model.strips.contains { $0.id == "actionFailed" })
        #expect(NamingRig.names(document) == ["Kasia", "Speaker 2", "Speaker 2", "Kasia"])
        #expect(!document.speakerNaming.showsNotice)
        #expect(!rig.model.undoSpeakerChange())
    }

    @Test func aNameChangedSomewhereElseSinceIsNotUndone() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        await NamingRig.rename(document, to: "Tomek")
        rig.change { $0[1].name = "Ola" }
        await rig.model.loadContent(document.id)
        #expect(rig.model.undoSpeakerChange())
        await document.speakerNaming.work?.value
        #expect(rig.renames == ["2|Tomek"] && rig.undoneRenames == 0)
        #expect(NamingRig.names(document)[1] == "Ola")
    }

    @Test func aNameAnotherSpeakerHasAsksBeforeAnythingIsSaved() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        await NamingRig.rename(document, to: "kasia")
        let offer = try #require(document.mergeOffer)
        #expect(offer.place == SpeakerPlace(speakerID: "2", block: 1))
        #expect(offer.targetID == "1" && offer.targetName == "Kasia" && offer.name == "kasia")
        #expect(rig.renames.isEmpty && rig.merges.isEmpty)
        #expect(!document.speakerNaming.showsNotice)
        #expect(!rig.model.undoSpeakerChange())
    }

    @Test func mergeJoinsTheTwoAndNoUndoTakesAnEarlierChangeBackInstead() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        document.markAsSelf("2")
        await document.speakerNaming.work?.value
        await NamingRig.rename(document, to: "Kasia")
        document.acceptMerge()
        await document.speakerNaming.work?.value
        #expect(rig.merges == ["2>1"] && rig.renames.isEmpty)
        #expect(document.mergeOffer == nil)
        #expect(NamingRig.names(document) == ["Kasia", "Kasia", "Kasia", "Kasia"])
        #expect(document.speakerNaming.showsNotice)
        #expect(!rig.model.undoSpeakerChange(), "a merge cannot be taken back, and nothing before it is instead")
        #expect(!rig.model.redoSpeakerChange())
        #expect(rig.undone.isEmpty)
    }

    @Test func aMergeThatFailsKeepsWhatCouldBeUndone() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        document.markAsSelf("2")
        await document.speakerNaming.work?.value
        await NamingRig.rename(document, to: "Kasia")
        rig.failure = NoteEditingError.unsupported
        document.acceptMerge()
        await document.speakerNaming.work?.value
        #expect(document.actionFailed)
        rig.failure = nil
        #expect(rig.model.undoSpeakerChange())
        await document.speakerNaming.work?.value
        #expect(rig.undone.count == 1)
    }

    @Test func keepSeparateSavesTheNameAtBothAndCanBeUndone() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        await NamingRig.rename(document, to: "Kasia")
        document.keepSpeakersSeparate()
        await document.speakerNaming.work?.value
        #expect(rig.renames == ["2|Kasia"] && rig.merges.isEmpty)
        #expect(document.speakers.map(\.name) == ["Kasia", "Kasia"])
        #expect(document.mergeOffer == nil)
        #expect(rig.model.undoSpeakerChange())
        await document.speakerNaming.work?.value
        #expect(NamingRig.names(document) == ["Kasia", "Speaker 2", "Speaker 2", "Kasia"])
    }

    @Test(arguments: [true, false]) func cancelAndEscapeSaveNothing(_ byEscape: Bool) async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        await NamingRig.rename(document, to: "Kasia")
        if byEscape {
            #expect(!rig.model.handleEscape(textHasFocus: true), "Escape in a text field is the field's")
            #expect(document.mergeOffer != nil)
            #expect(rig.model.handleEscape(textHasFocus: false))
        } else {
            document.cancelMerge()
        }
        #expect(document.mergeOffer == nil)
        #expect(rig.renames.isEmpty && rig.merges.isEmpty)
    }

    @Test(arguments: [false, true]) func yesOnASuggestedNameAsksTooAndKeepSeparateConfirmsIt(
        _ merges: Bool
    ) async throws {
        let rig = NamingRig()
        rig.change {
            $0[1].nameStatus = .suggested
            $0[1].suggestion = "Kasia"
        }
        let document = try await rig.open()
        document.answerSpeakerSuggestion?("2", "Kasia", true)
        let asked = await pollUntil("the question", guard: .seconds(10)) {
            document.mergeOffer != nil && document.answeringSpeaker == nil
        }
        #expect(asked)
        #expect(rig.confirmed.isEmpty && rig.merges.isEmpty)
        if merges { document.acceptMerge() } else { document.keepSpeakersSeparate() }
        await document.speakerNaming.work?.value
        #expect(rig.confirmed == (merges ? [] : ["2|Kasia"]))
        #expect(rig.merges == (merges ? ["2>1"] : []))
        #expect(rig.renames.isEmpty)
    }

    @Test func theQuestionGoesWhenTheOtherSpeakerNoLongerHasTheNameOrAnotherNameIsBeingGiven() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        await NamingRig.rename(document, to: "Kasia")
        rig.change { $0[0].name = "Ola" }
        await rig.model.loadContent(document.id)
        #expect(document.mergeOffer == nil)
        document.acceptMerge()
        #expect(rig.merges.isEmpty)

        await NamingRig.rename(document, to: "Ola")
        #expect(document.mergeOffer != nil)
        document.beginRenaming(SpeakerPlace(speakerID: "1", block: 0))
        #expect(document.mergeOffer == nil)
        #expect(rig.renames.isEmpty && rig.merges.isEmpty)
    }

    /// A transcript the user corrected keeps their words; who speaks still comes from the meeting, so a merged
    /// speaker's lines are not left without a name.
    @Test func aCorrectedTranscriptTakesItsSpeakersFromTheMeeting() throws {
        let rig = NamingRig()
        let summary = rig.source.items[0]
        let merged = NamingRig.content([rig.speakers[0]], summary: summary, of: ["1", "1", "1", "1"])
        let head = OverlayLayerHead(
            layerID: "transcript", markdown: "Corrected.",
            provenance: [NoteBlockProvenance(blockIndex: 0, speakerID: "2", startMs: 1000, segmentRef: "1")],
            seedSpeakers: [])
        let content = NoteOverlayContent.compose(
            item: .live(NamingRig.key), source: merged, heads: [head], summary: summary)
        let layer = try #require(content?.layers.first { $0.id == "transcript" })
        #expect(layer.markdown == "Corrected.")
        #expect(layer.provenance.map(\.speakerID) == ["1"])
    }

    @Test func thisIsMeMarksTheSpeakerAndUndoHandsTheMarkBack() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        document.markAsSelf("2")
        await document.speakerNaming.work?.value
        #expect(rig.marks == ["2"])
        #expect(document.speakers[1].isSelf)
        #expect(document.speakerNaming.showsNotice)
        #expect(rig.model.undoSpeakerChange())
        await document.speakerNaming.work?.value
        #expect(rig.undone == [try #require(rig.mark)])
        #expect(!document.speakers[1].isSelf)
        #expect(rig.model.redoSpeakerChange())
        await document.speakerNaming.work?.value
        #expect(rig.marks == ["2", "2"])
        #expect(document.speakers[1].isSelf)
    }

    @Test func aMarkThatCannotBeTakenBackLeavesNothingToUndo() async throws {
        let rig = NamingRig()
        rig.mark = nil
        let document = try await rig.open()
        document.markAsSelf("2")
        await document.speakerNaming.work?.value
        #expect(rig.marks == ["2"])
        #expect(!rig.model.undoSpeakerChange())
    }

    @Test func thisIsMeIsNotSentForASpeakerTheOwnerDoesNotOffer() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        document.markAsSelf("1")
        #expect(rig.marks.isEmpty)
        #expect(document.speakerNaming.work == nil)
    }

    @Test func undoActsOnlyWhileThatTranscriptIsOnScreen() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        await NamingRig.rename(document, to: "Tomek")
        document.selectLayer("notes")
        #expect(!rig.model.undoSpeakerChange())
        document.selectLayer("transcript")
        rig.model.hidesContent = true
        #expect(!rig.model.undoSpeakerChange())
        rig.model.hidesContent = false
        #expect(rig.model.undoSpeakerChange())
        await document.speakerNaming.work?.value
        #expect(NamingRig.names(document)[1] == "Speaker 2")
    }

    /// What the plugin and the gallery install: the three calls reach the note's owner.
    @Test func theCallsReachTheOwnerOfTheNote() async throws {
        let sources = NotesQASpeakerNames.editable(NotesQAFixtureSource.all(now: Date(timeIntervalSince1970: 0)))
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox(sources)), pasteboard: RecordingPasteboard())
        environment.installSpeakerEditing()
        let key = NotesQAFixtures.meetingID
        let owner = try await environment.library.speakerEditing(of: key)
        let original = try #require(try await owner.content(for: key)?.speakers.first { $0.id == "2" })
        let renaming = try #require(try await environment.renameSpeaker(key, "2", "Tomek"))
        #expect(try await owner.content(for: key)?.speakers.first { $0.id == "2" }?.name == "Tomek")
        try await environment.undoRenameSpeaker(key, renaming)
        #expect(try await owner.content(for: key)?.speakers.first { $0.id == "2" } == original)
        _ = try await environment.renameSpeaker(key, "2", "Tomek")
        let mark = try #require(try await environment.markSelf(key, "2"))
        #expect(try await owner.content(for: key)?.speakers.first { $0.id == "2" }?.isSelf == true)
        try await environment.undoMarkSelf(key, mark)
        #expect(try await owner.content(for: key)?.speakers.first { $0.id == "2" }?.isSelf == false)
        let other = try #require(try await owner.content(for: key)?.speakers.first { $0.id == "1" }?.name)
        #expect(try await environment.speakerHolding(key, other.uppercased(), "2") == "1")
        try await environment.mergeSpeakers(key, "2", "1")
        let content = try #require(try await owner.content(for: key))
        #expect(content.speakers.allSatisfy { $0.id != "2" })
        #expect(content.layers.flatMap(\.provenance).allSatisfy { $0.speakerID != "2" })
    }

    @Test func namesArePlainTextWhereTheyCannotBeChanged() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        #expect(document.nameableSpeaker(of: document.blocks[1])?.id == "2")
        document.selectLayer("notes")
        #expect(document.blocks.allSatisfy { document.nameableSpeaker(of: $0) == nil })

        let detached = NoteDocumentModel(id: .detached(NamingRig.key, startedAtMs: 1))
        detached.apply(NamingRig.content(rig.speakers, summary: rig.source.items[0]))
        detached.selectLayer("transcript")
        detached.canEditSpeakers = true
        detached.speakerNaming.perform = { _ in }
        #expect(detached.blocks.allSatisfy { detached.nameableSpeaker(of: $0) == nil })

        let unwired = NoteDocumentModel(id: .live(NamingRig.key))
        unwired.apply(NamingRig.content(rig.speakers, summary: rig.source.items[0]))
        unwired.selectLayer("transcript")
        #expect(unwired.blocks.allSatisfy { unwired.nameableSpeaker(of: $0) == nil })
    }
}

@MainActor @Observable private final class Hidden {
    var value = false
}

private struct HidingLine: View {
    let hidden: Hidden
    let line: TranscriptLine

    var body: some View { line.hiddenContent(hidden.value) }
}

/// The name, its menu and its field in a real (off-screen) window.
@MainActor
@Suite(.serialized) struct NotesSpeakerNameViewTests {
    /// `takesKeyboard` is for a test that types. A key window takes the keyboard from tests of other suites that run
    /// meanwhile (`ActionsTabDateFocusTests` types a digit), so the rest leave it where it is.
    private func window(_ view: some View, takesKeyboard: Bool = true) -> NSWindow {
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 560, height: 200), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.show()
        if takesKeyboard { window.takeKey() }
        return window
    }

    private func key(_ window: NSWindow, _ code: UInt16, _ characters: String) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false,
                keyCode: code)
            {
                window.sendEvent(event)
            }
        }
    }

    private func fieldEditor(in window: NSWindow) -> NSTextView? {
        guard let editor = window.firstResponder as? NSTextView else { return nil }
        let delegate: AnyObject? = editor.delegate
        return delegate is NoteSpeakerTextField ? editor : nil
    }

    @Test func returnOnTheNameOpensTheMenuAndRenameTurnsItIntoAFieldThatReturnSaves() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        var menus: [NSMenu] = []
        let presenter = SpeakerMenuPresenter { menu, _, closed in
            menus.append(menu)
            closed()
        }
        let window = window(
            TranscriptLine(document: document, block: document.blocks[1])
                .environment(\.speakerMenuPresenter, presenter).padding(16))
        defer { window.close() }
        let focused = await pollUntil("the name to take the keyboard", guard: .seconds(10)) {
            if window.firstResponder === window { key(window, 48, "\t") }
            return window.firstResponder !== window
        }
        #expect(focused)
        key(window, 36, "\r")
        let opened = await pollUntil("Return to open the menu", guard: .seconds(10)) { !menus.isEmpty }
        #expect(opened)
        let menu = try #require(menus.first)
        #expect(menu.items.count == 2, "Rename… and This is me")
        let rename = try #require(menu.items.first as? SpeakerMenuItem)
        rename.choose()
        let editing = await pollUntil("the field to take the keyboard", guard: .seconds(10)) {
            fieldEditor(in: window) != nil
        }
        #expect(editing)
        let editor = try #require(fieldEditor(in: window))
        editor.selectAll(nil)
        editor.insertText("Tomek", replacementRange: editor.selectedRange())
        key(window, 36, "\r")
        let saved = await pollUntil("Return to save", guard: .seconds(10)) { !rig.renames.isEmpty }
        #expect(saved)
        #expect(rig.renames == ["2|Tomek"])
    }

    @Test func escapeInTheFieldSavesNothing() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        let window = window(TranscriptLine(document: document, block: document.blocks[1]).padding(16))
        defer { window.close() }
        document.beginRenaming(SpeakerPlace(speakerID: "2", block: 1))
        let editing = await pollUntil("the field to take the keyboard", guard: .seconds(10)) {
            fieldEditor(in: window) != nil
        }
        #expect(editing)
        let editor = try #require(fieldEditor(in: window))
        editor.insertText("Tomek", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(document.speakerNaming.editor == nil)
        #expect(rig.renames.isEmpty)
    }

    /// Hide content: a blur does not cover an AppKit field, so it saves what was typed and goes.
    @Test func hidingContentClosesTheField() async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        let hidden = Hidden()
        let window = window(
            HidingLine(hidden: hidden, line: TranscriptLine(document: document, block: document.blocks[1])))
        defer { window.close() }
        document.beginRenaming(SpeakerPlace(speakerID: "2", block: 1))
        let editing = await pollUntil("the field to take the keyboard", guard: .seconds(10)) {
            fieldEditor(in: window) != nil
        }
        #expect(editing)
        hidden.value = true
        let closed = await pollUntil("the field to save and go", guard: .seconds(10)) {
            document.speakerNaming.editor == nil && fieldEditor(in: window) == nil
        }
        #expect(closed)
    }

    /// Says that an assistive client asks, without which SwiftUI builds no accessibility tree.
    private func assistive(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }

    @Test(arguments: [false, true]) func voiceOverReadsWhoWhenAndTheWords(_ isStacked: Bool) async throws {
        let rig = NamingRig()
        let document = try await rig.open()
        assistive(true)
        defer { assistive(false) }
        func heard(_ isNameable: Bool) async throws -> [StartElement] {
            document.canEditSpeakers = isNameable
            let line = TranscriptLine(document: document, block: document.blocks[1])
                .environment(\.notesCompact, isStacked).padding(16)
            let window = window(line, takesKeyboard: false)
            defer { window.close() }
            let host = try #require(window.contentView)
            var elements: [StartElement] = []
            _ = await pollUntil("the words in the accessibility tree", guard: .seconds(10)) {
                host.layoutSubtreeIfNeeded()
                elements = StartElement(object: host).andBelow
                return elements.flatMap(\.names).contains { $0.contains("I will send the build.") }
            }
            return elements
        }
        let time = NoteQuote.clock(milliseconds: 1000)
        let plain = try await heard(false).flatMap(\.names)
        #expect(plain.contains("Speaker 2, \(time), I will send the build."), "\(plain)")

        let elements = try await heard(true)
        let named = elements.flatMap(\.names)
        #expect(named.contains("\(time), I will send the build."), "\(named)")
        let button = try #require(elements.first { $0.role == "AXButton" && $0.names.contains("Speaker 2") })
        let hint = String(localized: "Rename this speaker", comment: "Meeting window: hint of a speaker's name")
        #expect(button.names.contains(hint), "\(button.names)")
    }

    /// Escape is the question's Cancel in the list's preview too, not only in the full window.
    @Test func escapeCancelsTheMergeQuestionUnderTheListsPreview() async throws {
        let rig = NamingRig()
        await rig.model.refresh()
        let item = NoteItemID.live(NamingRig.key)
        rig.model.select(row: item)
        await rig.model.loadPreview(item)
        rig.model.selectPreviewTab(.transcript)
        let document = try #require(rig.model.previewDocument)
        let window = window(
            NotesSectionView(model: rig.model).frame(width: 900, height: 600), takesKeyboard: false)
        defer { window.close() }
        await NamingRig.rename(document, to: "Kasia")
        #expect(document.mergeOffer != nil)
        let cancelled = await pollUntil("Escape to cancel the question", guard: .seconds(10)) {
            window.makeFirstResponder(nil)
            if document.mergeOffer != nil,
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
                    charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)
            {
                NSApplication.shared.sendEvent(event)
            }
            return document.mergeOffer == nil
        }
        #expect(cancelled)
        #expect(rig.renames.isEmpty && rig.merges.isEmpty)
    }

    @Test func theMenuOffersThisIsMeOnlyWhenTheOwnerDoes() {
        #expect(SpeakerMenu.make(rename: {}, markSelf: nil).items.count == 1)
        var chosen: [String] = []
        let menu = SpeakerMenu.make(rename: { chosen.append("rename") }, markSelf: { chosen.append("self") })
        for item in menu.items { (item as? SpeakerMenuItem)?.choose() }
        #expect(chosen == ["rename", "self"])
    }

    @Test func shiftCommandZReachesTheRedoHandler() async throws {
        var undos = 0
        var redos = 0
        let window = window(
            VStack { Text(verbatim: "x") }
                .background(
                    UndoKeyMonitor {
                        undos += 1
                        return true
                    } redo: {
                        redos += 1
                        return true
                    }), takesKeyboard: false)
        defer { window.close() }
        window.makeFirstResponder(nil)
        let reached = await pollUntil("⇧⌘Z to reach the monitor", guard: .seconds(10)) {
            if redos == 0,
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "Z", charactersIgnoringModifiers: "Z",
                    isARepeat: false, keyCode: 6)
            {
                NSApplication.shared.sendEvent(event)
            }
            return redos > 0
        }
        #expect(reached)
        #expect(undos == 0 && redos == 1)
    }

    @Test func commandZOutsideTextReachesTheHandler() async throws {
        var undos = 0
        let window = window(
            VStack { Text(verbatim: "x") }
                .background(
                    UndoKeyMonitor {
                        undos += 1
                        return true
                    }))
        defer { window.close() }
        window.makeFirstResponder(nil)
        let reached = await pollUntil("⌘Z to reach the monitor", guard: .seconds(10)) {
            if undos == 0,
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z",
                    isARepeat: false, keyCode: 6)
            {
                NSApplication.shared.sendEvent(event)
            }
            return undos > 0
        }
        #expect(reached)
        #expect(undos == 1)
    }
}
