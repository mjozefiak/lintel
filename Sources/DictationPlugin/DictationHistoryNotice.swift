import Foundation
import LintelKit

/// The line above the panel's results while `DictationHistoryHold` runs: a number and a date, never an entry.
struct DictationHistoryNotice: Equatable, Sendable {
    /// How many entries go, at least, at the first deletion: one that is late (the Mac asleep) finds more.
    var count: Int
    var date: Date

    static let id = "dictation.history.expiry"
    static let settingsActionID = "dictation.history.expiry.settings"
    static let dismissActionID = "dictation.history.expiry.dismiss"

    var message: LocalizedStringResource {
        // The region's order of day and month ("2 January", "January 2", "2 stycznia").
        let day = date.formatted(.dateTime.day().month(.wide))
        return LocalizedStringResource(
            "Dictation history is off. From \(day) Lintel will delete old entries, at least \(count) at first.",
            comment:
                "Panel notice before a switched-off dictation history deletes old entries for the first time: the date it starts, then how many entries go at least"
        )
    }

    func status(
        openSettings: @escaping @MainActor @Sendable () -> Void,
        dismiss: @escaping @MainActor @Sendable () -> Void
    ) -> SearchStatus {
        SearchStatus(
            id: Self.id, symbolName: "clock", message: message,
            actions: [
                // `.run`, not `.openSettings`: the press also has to end the notice.
                SearchStatusAction(
                    id: Self.settingsActionID,
                    title: LocalizedStringResource(
                        "History Settings",
                        comment: "Panel button that opens the Dictation settings, where the history is"),
                    kind: .run(openSettings)),
                SearchStatusAction(
                    id: Self.dismissActionID,
                    title: LocalizedStringResource("Got it", comment: "Panel button that hides a notice for good"),
                    kind: .run(dismiss)),
            ])
    }
}
