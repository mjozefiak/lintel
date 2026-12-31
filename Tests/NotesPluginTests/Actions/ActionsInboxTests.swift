import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// The Actions inbox (LIN-59): every meeting's cards in one list, with the same state and the same clicks as the
/// meeting's Actions tab.
@MainActor
@Suite("Notes: the actions inbox", .timeLimit(.minutes(1)))
struct ActionsInboxTests {
    @Test("the gallery's inbox scrolls, as the window's does")
    func theGallerysInboxScrolls() {
        #expect(ActionsGallery.inboxView(ActionsInboxContent()).scrolls)
    }

    private let one = ActionCards.note
    private let two = ActionCards.other

    /// `meetings` are the notes the source still lists: one in Recently deleted is not among them.
    private func model(
        _ source: ScriptedActionSource, meetings: [String] = ["one", "two"],
        transcripts: [NoteKey: [NoteBlockProvenance]] = [:]
    ) -> NotesWorkspaceModel {
        let items = meetings.enumerated().map { at, id in
            Fixtures.summary("meetings", id, secondsAgo: Double(at + 1) * 3_600, title: "Meeting \(id)")
        }
        let notes = ScriptedNoteSource("meetings", items: items)
        notes.contents = Dictionary(
            uniqueKeysWithValues: items.compactMap { summary in
                transcripts[summary.id].map { provenance in
                    let layer = NoteLayer(
                        id: "transcript", author: .stt,
                        markdown: provenance.map { "Line \($0.blockIndex)" }.joined(separator: "\n\n"),
                        provenance: provenance, version: "1")
                    return (summary.id, NoteContent(summary: summary, layers: [layer], speakers: [], details: []))
                }
            })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var environment = NotesWorkspaceModel.Environment(
            library: NoteLibrary(box: SourceBox([notes])), pasteboard: RecordingPasteboard(),
            saver: ScriptedSaver(), now: { Fixtures.epoch }, calendar: calendar,
            locale: Locale(identifier: "en_US"), pageSize: 100)
        environment.actionSources = { [source] }
        return NotesWorkspaceModel(environment: environment)
    }

    private func source() -> ScriptedActionSource {
        let source = ScriptedActionSource()
        source.put([ActionCards.mail(), ActionCards.event()], for: one)
        source.put([ActionCards.mail("recap", note: two)], for: two)
        return source
    }

    private func openInbox(_ model: NotesWorkspaceModel, onScreen: Bool = true) async -> Task<Void, Never> {
        model.actions.isOnScreen = onScreen
        model.showInbox()
        let follow = Task { await model.actions.followInbox() }
        await waitUntil { model.actions.inboxContent.read == .done }
        return follow
    }

    private func key(_ id: String) -> ActionKey { ActionCards.key(id) }

    /// Every call that hands a card over: an approval or a draft.
    private func sends(of id: String, _ source: ScriptedActionSource) -> Int {
        source.calls.filter { call in
            switch call {
            case .approve(let card, _, _), .openAsDraft(let card, _, _): card == key(id)
            default: false
            }
        }.count
    }

    @Test("cards are grouped by meeting under its title, day and time, and one is picked")
    func groups() async {
        let model = model(source())
        let follow = await openInbox(model)
        defer { follow.cancel() }
        let content = model.actions.inboxContent
        // The scripted inbox goes by key: "event", "mail", "recap".
        #expect(content.groups.map(\.id) == [one, two])
        #expect(content.groups.first?.title == "Meeting one · Today, 7:00\u{202F}AM")
        #expect(content.groups.first?.items.map(\.key) == [key("event"), key("mail")])
        #expect(content.selected == key("event"))
        #expect(content.keptDays == nil)
    }

    @Test("a meeting that is not listed any more, as one in Recently deleted, has no group and no picked card")
    func trashedMeeting() async {
        let source = source()
        let model = model(source, meetings: ["two"])
        let follow = await openInbox(model)
        defer { follow.cancel() }
        let content = model.actions.inboxContent
        #expect(content.groups.map(\.id) == [two])
        #expect(content.selected == key("recap"))
        await source.marked.wait(atLeast: 1)
        #expect(source.seen == [two])
    }

    @Test("every page of the inbox is read")
    func pages() async {
        let source = ScriptedActionSource()
        let count = ActionsModel.inboxPageSize + 20
        source.put((0..<count).map { ActionCards.mail("card-\(1_000 + $0)") }, for: one)
        let model = model(source)
        let follow = await openInbox(model)
        defer { follow.cancel() }
        #expect(model.actions.inboxContent.groups.flatMap(\.items).count == count)
    }

    @Test("a click still under way in the inbox locks the same card in the tab, and it goes once")
    func oneStateInBoth() async {
        let source = source()
        let model = model(source)
        let follow = await openInbox(model)
        model.actions.pick(key("mail"))
        // Clicks kept from before the first one: what a screen that did not redraw would send.
        let stale = model.actions.inboxCardHandlers(key("mail")) { _, _ in }
        let gate = Gate()
        gate.hold(next: 1)
        source.approveGate = gate
        let first = model.actions.approveOpenCard()
        await gate.held.wait(atLeast: 1)

        model.showMeeting(one)
        follow.cancel()
        let tab = Task { await model.actions.follow(one) }
        await waitUntil { model.actions.loadedNote == one }
        model.actions.selectTab(true)
        if model.actions.openKey != key("mail") { model.actions.toggle(key("mail")) }
        #expect(model.actions.openKey == key("mail"))
        let item = model.actions.items.first { $0.key == key("mail") }
        #expect(item.map { model.actions.context(of: $0).awaitsSave } == true)
        #expect(model.actions.approveOpenCard() == nil)
        #expect(model.actions.approve(key("mail"), revision: "1", accountID: nil) == nil)
        stale.approve()
        model.actions.cardHandlers(key("mail")).approve()

        gate.release()
        await first?.value
        #expect(sends(of: "mail", source) == 1)
        await waitUntil {
            model.actions.items.first { $0.key == key("mail") }.map { !ActionsModel.canOpen($0) } == true
        }
        let done = model.actions.items.first { $0.key == key("mail") }
        #expect(done.map { model.actions.content.presentation(of: $0).buttons.contains { $0.id == .approve } } == false)
        tab.cancel()
    }

    @Test("an approval in the inbox counts down on the picked card, which stays picked, and Undo takes it back")
    func holdAndUndo() async {
        let source = source()
        let model = model(source)
        let follow = await openInbox(model)
        defer { follow.cancel() }
        #expect(model.actions.openKey == key("event"))
        await model.actions.approveOpenCard()?.value
        #expect(model.actions.inboxContent.selected == key("event"))
        #expect(model.actions.toastContent?.canUndo == true)
        #expect(model.actions.inboxContent.picked?.item.state == .holding(until: .distantFuture))

        await model.actions.toastUndo()?.value
        #expect(source.item(key("event"))?.state == .ready)
        #expect(model.actions.toast == nil)
        model.actions.stop()
    }

    @Test("Command-Delete dismisses the picked card, which stays picked with Restore")
    func dismisses() async {
        let source = source()
        let model = model(source)
        let follow = await openInbox(model)
        defer { follow.cancel() }
        await model.actions.dismissOpenCard()?.value
        #expect(source.item(key("event"))?.state == .dismissed)
        #expect(model.actions.inboxContent.selected == key("event"))
    }

    @Test("a digit picks a person on the picked card, also when it is of the second meeting")
    func digitPicksOnThePickedCard() async {
        let assignee = ActionFieldID(rawValue: "assignee")
        func task(_ id: String, note: NoteKey, people: [String]) -> ActionItem {
            var item = ActionCards.event(id, note: note)
            item.kind = .task
            item.fields = [ActionField(id: assignee, label: .verbatim("Assignee"), type: .people, value: .people([]))]
            item.questions = [
                ActionQuestion(
                    kind: .owner, field: assignee,
                    candidates: people.map { ActionSpeaker.Candidate(id: $0, name: $0) })
            ]
            item.state = .needsYou
            return item
        }
        let source = ScriptedActionSource()
        source.put([task("a", note: one, people: ["Ola", "Jan"])], for: one)
        source.put([task("b", note: two, people: ["Ewa", "Piotr"])], for: two)
        let model = model(source)
        let follow = await openInbox(model)
        defer { follow.cancel() }
        model.actions.pick(key("b"))
        await model.actions.pickCandidate(2)?.value
        #expect(source.calls == [.edit(key("b"), assignee, .people([ActionPerson(name: "Piotr", speakerID: "Piotr")]))])
    }

    @Test("a change from elsewhere redraws the inbox")
    func followsChanges() async {
        let source = source()
        let model = model(source)
        let follow = await openInbox(model)
        defer { follow.cancel() }
        source.changeElsewhere(key("mail")) { $0.state = .dismissed }
        await waitUntil {
            model.actions.items.first { $0.key == key("mail") }?.state == .dismissed
        }
    }

    @Test("cards in an inbox whose window is closed are seen when the window is back, not before")
    func seenOnlyOnScreen() async {
        let source = source()
        let model = model(source)
        let follow = await openInbox(model, onScreen: false)
        defer { follow.cancel() }
        await Task { @MainActor in }.value
        #expect(source.seen.isEmpty)
        model.actions.isOnScreen = true
        await source.marked.wait(atLeast: 2)
        #expect(source.seen.count == 2)
    }

    @Test("each meeting is told once that its cards were seen")
    func seenOnce() async {
        let source = source()
        let model = model(source)
        let follow = await openInbox(model)
        defer { follow.cancel() }
        await model.actions.reload()
        await model.actions.reload()
        await waitUntil { model.actions.isIdle }
        #expect(source.seen.sorted { $0.rawValue < $1.rawValue } == [one, two])
    }

    @Test("a read that fails never says there is nothing to review, and one after a good read keeps the cards")
    func failedRead() async {
        let source = source()
        source.inboxFails = true
        let model = model(source)
        model.showInbox()
        let follow = Task { await model.actions.followInbox() }
        defer { follow.cancel() }
        await waitUntil { model.actions.inboxContent.read == .failed }
        #expect(model.actions.inboxContent.groups.isEmpty)

        source.inboxFails = false
        await model.actions.reload()
        #expect(model.actions.inboxContent.read == .done)
        source.inboxFails = true
        await model.actions.reload()
        #expect(model.actions.inboxContent.read == .failed)
        #expect(model.actions.inboxContent.groups.count == 2)
    }

    @Test("the meeting over a card opens it on its notes, the quote on its transcript")
    func wayToTheMeeting() async {
        let model = model(source())
        await model.refresh()
        model.showInbox()
        model.showMeeting(two)
        #expect(!model.explorer.showsInbox)
        #expect(model.explorer.selection == .live(two))
        #expect(model.previewTab == .notes)

        model.showInbox()
        model.showTranscript(of: two)
        #expect(!model.explorer.showsInbox)
        #expect(model.previewTab == .transcript)
    }

    @Test("Show in Transcript of a meeting that is not read yet tints the quoted fragment once it is")
    func showInTranscriptBeforeTheRead() async {
        let lines = [(0, 5_000, "7"), (1, 9_000, "8")].map { index, start, ref in
            NoteBlockProvenance(blockIndex: index, startMs: start, segmentRef: ref)
        }
        let model = model(source(), transcripts: [two: lines])
        await model.refresh()
        model.showInbox()
        model.showTranscript(of: two, at: ActionQuote(text: "Line 1", startMs: 9_000, segmentRef: "8"))
        #expect(model.previewTab == .transcript)
        #expect(model.previewDocument?.highlightedBlock == nil)

        await model.loadPreview(.live(two))
        #expect(model.previewDocument?.layerID == "transcript")
        #expect(model.previewDocument?.highlightedBlock == 1)

        // From the meeting's own tab: the note is read, so the jump is at once.
        model.showPreviewTranscript(at: ActionQuote(text: "Line 0", startMs: 5_000, segmentRef: "7"))
        #expect(model.previewDocument?.highlightedBlock == 0)
    }

    @Test("a collection or a note leaves the inbox, and the inbox is never the stored collection")
    func leaves() async {
        let model = model(source())
        await model.refresh()
        let collection = model.explorer.collection
        model.showInbox()
        #expect(model.explorer.showsInbox)
        #expect(model.explorer.collection == collection)
        await model.showCollectionFromSidebar(collection)
        #expect(!model.explorer.showsInbox)

        model.showInbox()
        model.open(.live(one))
        #expect(!model.explorer.showsInbox)
    }
}
