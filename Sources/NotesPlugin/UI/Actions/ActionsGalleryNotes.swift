#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the client call of the actions scenes as a note, so the Actions tab is drawn inside the real preview.
struct ActionsGalleryNoteSource: NoteSource {
    let pluginID: PluginID = "meetings"
    let title: String
    let notes: String
    /// What was said, where a scene needs the Transcript segment of the switch.
    var transcript: String?

    private var summary: NoteSummary {
        NoteSummary(
            id: ActionsFixtures.nordlys, kind: .meeting, title: title,
            startedAt: ActionsFixtures.date(2026, 11, 24, 11),
            durationMs: 2_520_000, sourceApp: "Zoom", state: .ready)
    }

    @MainActor static func nordlys() -> ActionsGalleryNoteSource {
        ActionsGalleryNoteSource(
            title: ActionsFixtures.text("Client call: Nordlys Energy", "Rozmowa z klientem: Nordlys Energy"),
            notes: ActionsFixtures.text(
                """
                ### Summary

                Nordlys accepts the price if work starts in January. Ingrid needs the service levels in writing before she signs.

                ### Action items

                - [ ] **You:** Send Ingrid a recap · today
                - [ ] **You:** Set up the kick-off on 12 January
                - [ ] **Marek Lis:** Write up the service levels · by Wednesday
                - [ ] **You:** Send the contract draft to Nordlys’ lawyer
                - [ ] **You or Marek Lis:** Book a room in Bergen for the workshop
                - [ ] **Ingrid Halvorsen:** Confirm the start date with her board
                """,
                """
                ### Podsumowanie

                Nordlys przyjmuje cenę, jeśli prace ruszą w styczniu. Ingrid potrzebuje poziomów usług na piśmie przed podpisem.

                ### Zadania

                - [ ] **Ty:** Wysłać Ingrid podsumowanie · dzisiaj
                - [ ] **Ty:** Umówić spotkanie startowe 12 stycznia
                - [ ] **Marek Lis:** Spisać poziomy usług · do środy
                - [ ] **Ty:** Wysłać projekt umowy do prawnika Nordlys
                - [ ] **Ty albo Marek Lis:** Zarezerwować salę w Bergen na warsztat
                - [ ] **Ingrid Halvorsen:** Potwierdzić datę startu z zarządem
                """))
    }

    /// The task lines as the preview draws them, in order.
    var taskTexts: [String] {
        notes.split(separator: "\n").compactMap { line in
            line.hasPrefix("- [ ] ") ? String(line.dropFirst(6)) : nil
        }
    }

    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        NotePage(items: [summary], next: nil, total: 1)
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { Set(keys).intersection([ActionsFixtures.nordlys]) }
    func content(for key: NoteKey) async throws -> NoteContent? {
        guard key == ActionsFixtures.nordlys else { return nil }
        var layers = [NoteLayer(id: "notes", author: .agent, markdown: notes, version: "1")]
        if let transcript {
            layers.append(NoteLayer(id: "transcript", author: .stt, markdown: transcript, version: "1"))
        }
        return NoteContent(summary: summary, layers: layers)
    }
    func delete(_ key: NoteKey) async throws {}
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

/// The preview of the client call over a model of its own, with the given Actions tab.
struct ActionsPreviewGalleryHost: View {
    let model: NotesWorkspaceModel
    var actions: NotePreviewActions?
    @State private var isDone = false

    var body: some View {
        NotePreviewView(model: model, actions: actions)
            .background(LintelBrand.windowBackground)
            .galleryWaits(for: model, done: isDone)
            .task {
                defer { isDone = true }
                await model.galleryList()
                let id = NoteItemID.live(ActionsFixtures.nordlys)
                model.select(row: .live(ActionsFixtures.nordlys))
                await model.galleryPreview(id)
            }
    }

    @MainActor static func model() -> NotesWorkspaceModel {
        let source = ActionsGalleryNoteSource.nordlys()
        var environment = NotesWorkspaceModel.Environment(
            library: .gallery(sources: { [source] }, overlays: NoOverlays(), detacher: NoOverlays()),
            pasteboard: GalleryPasteboard(), now: { ActionsFixtures.now }, calendar: ActionsFixtures.calendar,
            locale: ActionsFixtures.format.locale)
        // As in `galleryModel`: a late read is waited for, not given up on.
        environment.contentBudget = .seconds(3600)
        let model = NotesWorkspaceModel(environment: environment)
        model.animationsDisabled = true
        return model
    }
}
#endif
