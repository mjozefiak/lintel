import Foundation
import LintelKit

/// The head of one overlaid layer, as the document shows it instead of the source's text.
struct OverlayLayerHead: Sendable, Equatable {
    var layerID: String
    var markdown: String
    var provenance: [NoteBlockProvenance]
    /// The speakers the seed kept (transcript layers); used only when there is no source to ask.
    var seedSpeakers: [NoteSpeaker]
    /// Who wrote each block and which blocks keep their quote chips (step 4.3).
    var attribution: LayerAttribution?
    /// Revisions kept aside and not yet applied or discarded (step 6.3).
    var pendingProposals = 0
}

/// Puts overlays and sources together for one open note (spec "Components": the document shows the head revision,
/// or the source layer when no overlay exists; a detached item shows only its overlaid layers and never falls back
/// to the source). Pure apart from the store reads in `heads`.
enum NoteOverlayContent {
    /// The heads of the overlaid layers of the note a tab names.
    static func heads(for item: NoteItemID, in store: NotesStore) throws -> [OverlayLayerHead] {
        let documents: [DocumentRecord]
        switch item {
        case .live(let key): documents = try store.liveDocuments(key: key)
        case .detached(let key, let started): documents = try store.detachedDocuments(key: key, startedAtMs: started)
        }
        return try documents.compactMap { document -> OverlayLayerHead? in
            guard let head = try store.headRevision(of: document.id) else { return nil }
            let provenance = (StoredBlocks.decode(head.blocksJSON)?.blocks ?? []).enumerated().compactMap {
                $1.provenance(blockIndex: $0)
            }
            var speakers: [NoteSpeaker] = []
            let chain = try store.revisions(of: document.id)
            if let first = chain.first { speakers = seedSpeakers(first.metaJSON) }
            // The layer's own author is the seed's (an overlay of a manual note is all `human`).
            let layerAuthor = NoteAuthor(rawValue: chain.first?.author ?? NoteAuthor.human.rawValue)
            return OverlayLayerHead(
                layerID: document.layer, markdown: head.body, provenance: provenance, seedSpeakers: speakers,
                attribution: .overlay(
                    layerAuthor: layerAuthor, chain: chain, head: StoredBlocks.decode(head.blocksJSON)),
                pendingProposals: chain.filter { $0.state == .proposed }.count)
        }
    }

    private struct SeedMeta: Decodable {
        struct Speaker: Decodable {
            var id: String
            var name: String
            var isSelf: Bool
        }
        var speakers: [Speaker]?
    }

    private static func seedSpeakers(_ json: String?) -> [NoteSpeaker] {
        guard let data = json?.data(using: .utf8), let meta = try? JSONDecoder().decode(SeedMeta.self, from: data)
        else { return [] }
        return (meta.speakers ?? []).map { NoteSpeaker(id: $0.id, name: $0.name, isSelf: $0.isSelf) }
    }

    /// The attribution of every overlaid layer, by layer id; a layer without an overlay is the source's own text.
    static func attributions(heads: [OverlayLayerHead]) -> [String: LayerAttribution] {
        Dictionary(heads.compactMap { head in head.attribution.map { (head.layerID, $0) } }) { first, _ in first }
    }

    /// The heads that may be shown over what the source returned: a layer the source says nobody may change
    /// (`NoteLayer.isEditable`) is always the source's own text, whatever the store holds for it.
    static func usable(_ heads: [OverlayLayerHead], over source: NoteContent?) -> [OverlayLayerHead] {
        let fixed = Set((source?.layers ?? []).filter { !$0.isEditable }.map(\.id))
        return heads.filter { !fixed.contains($0.layerID) }
    }

    /// The pending proposals by layer id (only layers that have one).
    static func proposals(heads: [OverlayLayerHead]) -> [String: Int] {
        Dictionary(heads.filter { $0.pendingProposals > 0 }.map { ($0.layerID, $0.pendingProposals) }) { a, _ in a }
    }

    /// What the document model gets. `source` is what the source returned (`nil`: gone or never asked).
    static func compose(
        item: NoteItemID, source: NoteContent?, heads: [OverlayLayerHead], summary: NoteSummary?
    ) -> NoteContent? {
        switch item {
        case .live(let key) where key.pluginID == NotesStore.manualPluginID:
            // A manual note has no source: its one `body` layer is the head of its document, written by the user.
            guard !heads.isEmpty else { return nil }
            let summary = summary ?? NoteSummary(id: key, kind: .manual, startedAt: Date(), state: .ready)
            return NoteContent(summary: summary, layers: ownLayers(heads), speakers: [])
        case .live:
            guard var content = source else { return nil }
            for head in heads {
                guard let index = content.layers.firstIndex(where: { $0.id == head.layerID }) else { continue }
                // What the source says of its own text ("3 points … were left out") is not said of another one: the
                // user's, or an older version, while the source's newest text waits as a proposal.
                if head.markdown != content.layers[index].markdown { content.layers[index].notices = [] }
                content.layers[index].markdown = head.markdown
                content.layers[index].provenance = speakers(of: content.layers[index], on: head.provenance)
            }
            return content
        case .detached(let key, let started):
            guard !heads.isEmpty else { return nil }
            let summary =
                summary
                ?? NoteSummary(id: key, kind: .meeting, startedAt: NoteTime.date(milliseconds: started), state: .ready)
            return NoteContent(
                summary: summary, layers: ownLayers(heads),
                speakers: heads.first { !$0.seedSpeakers.isEmpty }?.seedSpeakers ?? [])
        }
    }

    /// Who speaks is the source's fact, not the user's text: after a merge (or speakers assigned again) a stored
    /// transcript takes each segment's speaker from the source. `segmentRef` is the stable link.
    private static func speakers(of source: NoteLayer, on stored: [NoteBlockProvenance]) -> [NoteBlockProvenance] {
        let bySegment = Dictionary(
            source.provenance.compactMap { block in block.segmentRef.map { ($0, block.speakerID) } }
        ) { first, _ in first }
        return stored.map { block in
            var block = block
            if let segment = block.segmentRef, let speaker = bySegment[segment] { block.speakerID = speaker }
            return block
        }
    }

    /// My notes as written (the head of the `mine` document), or `nil` when there is none. My notes is never one of
    /// the note's layers: it is shown on its own tab.
    static func mine(heads: [OverlayLayerHead]) -> String? {
        heads.first { $0.layerID == NotesStore.mineLayer }?.markdown
    }

    /// The layers of a note that has no source to ask (manual, detached): the heads themselves, My notes aside.
    private static func ownLayers(_ heads: [OverlayLayerHead]) -> [NoteLayer] {
        heads.filter { $0.layerID != NotesStore.mineLayer }.sorted { $0.layerID < $1.layerID }.map {
            NoteLayer(id: $0.layerID, author: .human, markdown: $0.markdown, provenance: $0.provenance, version: "")
        }
    }
}
