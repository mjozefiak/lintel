import Foundation
import LintelKit

/// The sentence over a meeting's actions in the inbox: its title and when it was. An action carries only its
/// note's key, so both come from the note's source. A source lists no note in Recently deleted, so a meeting that
/// is there gets no sentence, and its actions no group.
enum ActionsInboxMeetings {
    private static let pageSize = 200

    /// A source that is not there or does not answer throws: then no group is left out for it.
    static func sentences(
        of keys: Set<NoteKey>, in library: NoteLibrary, presentation: NoteRowPresentation, now: Date
    ) async throws -> [NoteKey: String] {
        var sentences: [NoteKey: String] = [:]
        for wanted in Dictionary(grouping: keys, by: \.pluginID).values {
            guard let first = wanted.first, let source = await library.source(for: first) else {
                throw ActionFailure.notFound
            }
            var missing = Set(wanted)
            var cursor: NoteCursor?
            repeat {
                try Task.checkCancellation()
                let page = try await source.list(matching: nil, after: cursor, limit: pageSize)
                for summary in page.items where missing.remove(summary.id) != nil {
                    sentences[summary.id] = sentence(summary, presentation: presentation, now: now)
                }
                cursor = page.items.isEmpty ? nil : page.next
            } while !missing.isEmpty && cursor != nil
        }
        return sentences
    }

    /// "Client call: Nordlys Energy · Today, 11:30", with the day named as the list of notes names it.
    static func sentence(_ summary: NoteSummary, presentation: NoteRowPresentation, now: Date) -> String {
        let day = NoteGroupingRules.dayKey(summary.startedAt, now: now, calendar: presentation.calendar)
        let when = ExplorerRowText(presentation: presentation).title(of: day, now: now)
        return "\(presentation.title(summary)) · \(when), \(presentation.time(summary.startedAt))"
    }
}
