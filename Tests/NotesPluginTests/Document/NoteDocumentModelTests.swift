import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

@MainActor
@Suite("Note document")
struct NoteDocumentModelTests {
    private func meeting(now: Date = Fixtures.epoch) -> NoteDocumentModel {
        let document = NoteDocumentModel(id: .live(NotesQAFixtures.meetingID))
        document.apply(NotesQAFixtures.content(for: NotesQAFixtures.meetingID, now: now))
        return document
    }

    @Test("a loaded meeting shows its notes first and parses them")
    func loaded() {
        let document = meeting()
        #expect(document.phase == .loaded)
        #expect(document.layerID == "notes")
        #expect(document.blocks.count == 12)
        #expect(document.speakers.map(\.name) == ["Kasia", "Marek", "You"])
    }

    @Test("switching layers re-parses, and the shown layer survives a reload")
    func layers() {
        let document = meeting()
        document.selectLayer("transcript")
        #expect(document.blocks.count == 5)
        document.apply(NotesQAFixtures.content(for: NotesQAFixtures.meetingID))
        #expect(document.layerID == "transcript")
        document.selectLayer("nothing")
        #expect(document.layerID == "transcript")
    }

    /// Segments start at 761, 762, 763, 764 and 766 s and are named "0" to "4".
    private func quote(_ ref: String? = "2", startMs: Int? = 763_000, text: String = "words") -> ActionQuote {
        ActionQuote(text: text, startMs: startMs, segmentRef: ref)
    }

    @Test("Show in Transcript tints the fragment the words came from and asks to scroll there")
    func jump() {
        let document = meeting()
        document.showQuote(quote())
        #expect(document.layerID == "transcript")
        #expect(document.highlightedBlock == 2)
        #expect(document.takeScroll() == NoteDocumentModel.ScrollRequest(blockIndex: 2, serial: 1))
        // A view that comes back does not scroll again; the same link pressed again does.
        #expect(document.takeScroll() == nil)
        document.showQuote(quote())
        #expect(document.takeScroll()?.serial == 2)
        // A view that comes on screen later (the full window) asks for the same fragment itself.
        #expect(document.askForHighlightAgain())
        #expect(document.takeScroll() == NoteDocumentModel.ScrollRequest(blockIndex: 2, serial: 3))
        // A reload keeps the tint on its fragment; leaving the transcript clears it.
        document.apply(NotesQAFixtures.content(for: NotesQAFixtures.meetingID))
        #expect(document.highlightedBlock == 2)
        document.selectLayer("notes")
        #expect(document.highlightedBlock == nil)
        #expect(!document.askForHighlightAgain(), "nothing is tinted")
        #expect(document.takeScroll() == nil)
    }

    @Test("asked before the note is read, the jump happens when it is")
    func jumpAfterTheRead() {
        let document = NoteDocumentModel(id: .live(NotesQAFixtures.meetingID))
        document.preferredLayerID = "transcript"
        document.showQuote(quote())
        #expect(document.highlightedBlock == nil)
        document.apply(NotesQAFixtures.content(for: NotesQAFixtures.meetingID))
        #expect(document.layerID == "transcript")
        #expect(document.highlightedBlock == 2)
    }

    @Test("another layer picked while the note is read ends the wait")
    func anotherLayerEndsTheWait() {
        let document = NoteDocumentModel(id: .live(NotesQAFixtures.meetingID))
        document.showQuote(quote())
        document.preferredLayerID = "notes"
        document.selectLayer("notes")
        document.apply(NotesQAFixtures.content(for: NotesQAFixtures.meetingID))
        #expect(document.layerID == "notes")
        #expect(document.highlightedBlock == nil)
    }

    @Test(
        "a fragment that is gone shows the transcript with nothing tinted",
        arguments: [("9", 763_000), ("2", 900_000), ("3", 763_000)])
    func goneFragment(ref: String, startMs: Int) {
        let document = meeting()
        document.showQuote(quote(ref, startMs: startMs))
        #expect(document.layerID == "transcript")
        #expect(document.highlightedBlock == nil)
        #expect(document.scrollRequest == nil)
    }

    @Test("words without a fragment's name are found only where they start then")
    func jumpByTimeAndWords() throws {
        let document = meeting()
        document.selectLayer("transcript")
        let words = document.blocks[2].source.replacingOccurrences(of: "\\", with: "")
        document.showQuote(quote(nil, text: words))
        #expect(document.highlightedBlock == 2)
        // The time is right and the words are not there: nothing.
        document.showQuote(quote(nil, text: "words nobody said"))
        #expect(document.highlightedBlock == nil)
        // The words are there and the time is not.
        document.showQuote(quote(nil, startMs: 763_500, text: words))
        #expect(document.highlightedBlock == nil)
    }

    @Test("a note without a transcript cannot jump")
    func noTranscript() {
        let document = NoteDocumentModel(id: .live(NotesQAFixtures.dictationID))
        document.apply(NotesQAFixtures.content(for: NotesQAFixtures.dictationID))
        document.showQuote(quote())
        #expect(document.layerID == "cleaned")
        #expect(document.scrollRequest == nil)
    }

    @Test("a dictation switches between its cleaned and original text")
    func dictation() {
        let document = NoteDocumentModel(id: .live(NotesQAFixtures.dictationID))
        document.apply(NotesQAFixtures.content(for: NotesQAFixtures.dictationID))
        #expect(document.layers.map(\.id) == ["cleaned", "original"])
        #expect(
            document.blocks.map(\.source) == [
                "Hi Kasia, I moved the review to Thursday at 10. Could you send me the agenda beforehand?"
            ])
        document.selectLayer("original")
        #expect(document.blocks.first?.source.hasPrefix("hi kasia") == true)
    }

    @Test("speaker names come from the note's speakers")
    func speakers() {
        let document = meeting()
        document.selectLayer("transcript")
        #expect(document.blocks.map { document.speakerName(of: $0) } == ["Kasia", "You", "Marek", "Kasia", "Marek"])
    }

    @Test("a note whose source is switched off keeps nothing that was read from it")
    func withdrawn() {
        let document = meeting()
        document.canRenameTitle = true
        document.canEditSpeakers = true
        document.setActions([NoteSourceAction(id: "a", title: "Example", symbolName: "circle") {}])
        document.selectLayer("transcript")
        document.setCompare(
            CompareState(
                layer: "notes", revisionID: 1, baseAuthor: .agent, baseDate: Fixtures.epoch, author: .human,
                date: Fixtures.epoch, result: NoteDiff.Result(lines: [], added: 0, removed: 0)))
        document.withdraw()
        #expect(document.compare == nil, "an open comparison shows the note's words")
        #expect(document.phase == .unavailable)
        #expect(document.content == nil && document.markdown == nil && document.layerID == nil)
        #expect(document.blocks.isEmpty && document.blockInfos.isEmpty && document.actions.isEmpty)
        #expect(!document.canRenameTitle && !document.canEditSpeakers)
        // The source is back: the note is read like any other.
        document.apply(NotesQAFixtures.content(for: NotesQAFixtures.meetingID))
        #expect(document.phase == .loaded && !document.blocks.isEmpty)
    }

    @Test("gone and unavailable are different")
    func phases() {
        let document = meeting()
        document.markUnavailable()
        #expect(document.phase == .loaded)
        document.apply(nil)
        #expect(document.phase == .gone)
        #expect(document.blocks.isEmpty)
        let fresh = NoteDocumentModel(id: .live(NotesQAFixtures.meetingID))
        fresh.markUnavailable()
        #expect(fresh.phase == .unavailable)
    }
}
