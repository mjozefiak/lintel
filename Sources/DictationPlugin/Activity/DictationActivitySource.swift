import Foundation
import LintelKit

/// The dictation numbers as an `ActivitySource`. The hub is told of every change (the store's `changed`), and the
/// plugin ends its streams when it is deactivated.
struct DictationActivitySource: ActivitySource {
    let pluginID = DictationPresentation.pluginID
    let store: DictationActivityStore
    let hub: NoteChangeHub

    func days(from first: CalendarDay, to last: CalendarDay) async throws -> [ActivityDay] {
        try await store.days(from: first, to: last)
    }

    func changes() -> AsyncStream<Void> { hub.makeStream() }
}
