import AppKit
import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import NotesPlugin

/// The views are hosted outside any window: nothing shows and nothing takes the keyboard.
@MainActor
private func views<Found: NSView>(_ type: Found.Type, in view: NSView) -> [Found] {
    (view as? Found).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
}

enum CardEntry: CaseIterable, Sendable { case text, newPerson, address }

@MainActor
private func draw(_ host: NSView) async {
    for _ in 0..<3 {
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(5))
    }
    host.layoutSubtreeIfNeeded()
}

/// One card's fields as the Actions tab of a note draws them.
@MainActor
private final class CardFields {
    let document = NoteDocumentModel(id: .live(ActionCards.note))
    let host: NSHostingView<AnyView>

    init(_ entry: CardEntry) async {
        var item = ActionCards.mail()
        // Somebody without an address has a box for it.
        if entry == .address, let index = item.fields.firstIndex(where: { $0.type == .people }) {
            item.fields[index].value = .people([ActionPerson(name: "Marek")])
        }
        let presentation = ActionCardPresentation(item, ActionCardContext(appName: "Mail"))
        host = NSHostingView(
            rootView: AnyView(
                ActionFieldsForm(presentation: presentation, handlers: ActionCardHandlers())
                    .environment(\.noteHolder, document)))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 700)
        await draw(host)
    }

    /// Writes into the field, or takes the written words back with `false`.
    func write(_ entry: CardEntry, _ writing: Bool) async throws {
        if entry == .text {
            let view = try #require(views(NSTextView.self, in: host).first)
            let name = writing ? NSText.didBeginEditingNotification : NSText.didEndEditingNotification
            let notification = Notification(name: name, object: view)
            if writing {
                view.delegate?.textDidBeginEditing?(notification)
            } else {
                view.delegate?.textDidEndEditing?(notification)
            }
        } else {
            let fields = views(NSTextField.self, in: host).filter(\.isEditable)
            let wanted =
                entry == .address ? ActionStrings.fieldEnterAddress : nil
            let field = try #require(
                fields.first { field in wanted.map { field.placeholderString == $0 } ?? true },
                "\(fields.map { $0.placeholderString ?? "-" })")
            field.stringValue = writing ? "marek@" : ""
            field.delegate?.controlTextDidChange?(
                Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        await draw(host)
    }
}

/// Says which note the tab it stands in was given.
private struct HolderProbe: View {
    final class Seen { var holder: NoteDocumentModel? }
    let seen: Seen
    @Environment(\.noteHolder) private var holder

    var body: some View {
        seen.holder = holder
        return Color.clear.frame(width: 10, height: 10)
    }
}

@MainActor
@Suite("Notes: a field of the Actions tab holds its note", .serialized, .finishesRigs, .timeLimit(.minutes(5)))
struct ActionsEntryHoldTests {
    @Test(arguments: CardEntry.allCases)
    func writingHoldsTheNoteAndTakingItBackLetsGo(entry: CardEntry) async throws {
        let card = await CardFields(entry)
        #expect(!card.document.holdsEditor)
        try await card.write(entry, true)
        #expect(card.document.holdsEditor)
        try await card.write(entry, false)
        #expect(!card.document.holdsEditor)
    }

    @Test(arguments: CardEntry.allCases)
    func theFieldThatGoesLetsGo(entry: CardEntry) async throws {
        let card = await CardFields(entry)
        try await card.write(entry, true)
        try #require(card.document.holdsEditor)
        card.host.rootView = AnyView(EmptyView())
        await draw(card.host)
        #expect(!card.document.holdsEditor)
    }

    @Test func theTabBesideTheListBelongsToTheNoteShown() async throws {
        let note = try SlowNote()
        defer { note.end() }
        await note.model.refresh()
        note.model.select(row: note.id)
        await note.model.loadPreview(note.id)
        let document = try #require(note.model.previewDocument)
        let seen = HolderProbe.Seen()
        let tab = NotePreviewActions(isSelected: true) { AnyView(HolderProbe(seen: seen)) }
        let host = NSHostingView(
            rootView: NotePreviewView(model: note.model, compact: false, actions: tab)
                .environment(note.model.preferences))
        host.frame = NSRect(x: 0, y: 0, width: 600, height: 700)
        await draw(host)
        #expect(seen.holder === document)
    }

    @Test func theTabOfTheFullWindowBelongsToTheNoteShown() async throws {
        let actions = ScriptedActionSource()
        let note = try SlowNote { $0.actionSources = { [actions] } }
        defer { note.end() }
        actions.put([ActionCards.mail(note: note.rig.key)], for: note.rig.key, status: nil)
        await note.model.refresh()
        note.model.select(row: note.id)
        let document = try await note.open()
        let following = Task { await note.model.actions.follow(note.rig.key) }
        defer { following.cancel() }
        #expect(await waitForObserved("the tab") { note.model.actions.offersTab(for: note.rig.key) })
        note.model.actions.selectTab(true)
        try #require(note.model.showsFullWindowActions)
        let seen = HolderProbe.Seen()
        let tab = NotePreviewActions(isSelected: true) { AnyView(HolderProbe(seen: seen)) }
        let host = NSHostingView(
            rootView: NoteDocumentView(model: note.model, document: document, actions: tab)
                .environment(note.model.preferences))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 700)
        await draw(host)
        #expect(seen.holder === document)
    }
}
