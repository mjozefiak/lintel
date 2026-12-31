import Foundation

/// When "Ready · N actions" of a meeting is due (spec `2026-12-09-post-meeting-actions`, step 2.8, Stage 1): a run
/// of this start stored actions **and** the meeting's notes are there, whichever comes last. N is how many cards of
/// that meeting wait for the user at that moment (the same definition as `ActionSource.waitingCount()`); with none
/// nothing is said. In memory only: after a start no pill comes back, the menu bar dot is what is left.
@MainActor
final class ReadyActionsAnnouncer {
    /// The meetings whose actions were stored and that were not announced yet.
    private var due: Set<Int64> = []
    /// The looks that have not ended (tests).
    private var looks: [UUID: Task<Void, Never>] = [:]
    private let store: @MainActor () -> MeetingsStore?
    private let show: @MainActor (_ meetingID: Int64, _ count: Int) -> Void

    init(store: @escaping @MainActor () -> MeetingsStore?, show: @escaping @MainActor (Int64, Int) -> Void) {
        self.store = store
        self.show = show
    }

    /// A run stored actions for the meeting.
    @discardableResult
    func actionsStored(_ meetingID: Int64) -> Task<Void, Never> {
        due.insert(meetingID)
        return look(meetingID)
    }

    /// The notes of the meeting were stored. Says nothing unless actions of this start wait to be announced, so notes
    /// written again do not bring an old pill back.
    @discardableResult
    func notesStored(_ meetingID: Int64) -> Task<Void, Never> { look(meetingID) }

    /// For tests: every look asked for so far has ended.
    func settle() async {
        while let task = looks.values.first { await task.value }
    }

    private func look(_ meetingID: Int64) -> Task<Void, Never> {
        let number = UUID()
        let task = Task { [weak self] in
            await self?.announce(meetingID)
            self?.looks[number] = nil
        }
        looks[number] = task
        return task
    }

    private func announce(_ meetingID: Int64) async {
        guard due.contains(meetingID), let store = store() else { return }
        // Notes that are being written again, and a library that cannot say: the meeting stays due.
        guard let waiting = await Self.waiting(meetingID, in: store) else { return }
        // Asked twice (the notes and the actions came together): one of the two looks says it.
        guard due.remove(meetingID) != nil, waiting > 0 else { return }
        show(meetingID, waiting)
    }

    /// The meeting's waiting cards, or `nil` while its notes are not there.
    @concurrent private static func waiting(_ meetingID: Int64, in store: MeetingsStore) async -> Int? {
        await ActionsIO.database {
            guard let notes = try? store.notesStatus(of: meetingID), notes == .ok || notes == .partial else {
                return nil
            }
            return try? store.waitingActionCount(meetingID: meetingID)
        }
    }
}
