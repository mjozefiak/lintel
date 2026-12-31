import LintelKit

/// The menu bar dot of the actions (spec `2026-12-09-post-meeting-actions`, step 2.8): on while a card of any live
/// meeting waits that was never on screen (`MeetingsStore.hasUnseenWaitingActions`). Read from the database at every
/// change of the library, so a start shows it again; off while the plugin is off. While the "Ready" pill is up its
/// meeting does not count: the pill says it, the dot comes after. Started only with the actions released.
@MainActor
final class ActionsDot {
    private let store: @MainActor () -> MeetingsStore?
    private let set: @MainActor (MenuBarAttention) -> Void
    private var isRunning = false
    /// What the menu bar was last told.
    private var isOn = false
    private var pillMeeting: Int64?
    private var reading: Task<Void, Never>?
    private var readAgain = false

    init(store: @escaping @MainActor () -> MeetingsStore?, set: @escaping @MainActor (MenuBarAttention) -> Void) {
        self.store = store
        self.set = set
    }

    func start() {
        isRunning = true
        refresh()
    }

    func stop() {
        isRunning = false
        publish(false)
    }

    func pillChanged(_ meetingID: Int64?) {
        pillMeeting = meetingID
        refresh()
    }

    /// Reads the library again. A call while a read is under way makes it read once more.
    func refresh() {
        guard isRunning else { return }
        guard reading == nil else {
            readAgain = true
            return
        }
        reading = Task { [weak self] in await self?.read() }
    }

    /// For tests: every read asked for so far has ended.
    func settle() async {
        while let reading { await reading.value }
    }

    private func read() async {
        repeat {
            readAgain = false
            let waits = if let store = store() { await Self.waits(in: store, excluding: pillMeeting) } else { false }
            // `nil`: the library cannot say, so the dot stays as it is.
            if isRunning, let waits { publish(waits) }
        } while readAgain && isRunning
        reading = nil
    }

    private func publish(_ waits: Bool) {
        guard waits != isOn else { return }
        isOn = waits
        set(waits ? .actionsWaiting : .none)
    }

    @concurrent private static func waits(in store: MeetingsStore, excluding meetingID: Int64?) async -> Bool? {
        await ActionsIO.database { try? store.hasUnseenWaitingActions(excluding: meetingID) }
    }
}
