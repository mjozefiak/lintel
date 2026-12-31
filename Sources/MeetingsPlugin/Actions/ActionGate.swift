import Synchronization

/// The one place every decision of the user or the Mac about an action passes through (LIN-59).
///
/// **The rule:** a decision voids every Approve and Open as Draft that was pressed before it and has started nothing
/// yet. It does so at the moment it is pressed (`press`, synchronous, before the first `await` of what it does) and
/// whether or not it then succeeds. A decision never voids a click pressed after it. Decisions: an edit, the account
/// or the owner, a confirmation, Dismiss, Restore, Undo, a meeting's move to Recently deleted and back, its permanent
/// delete, Clear Library, Erase Data, sleep, switching Meetings off and Quit.
///
/// A new write of a decision cannot leave this out: the methods of the store that write one take an `ActionPress`,
/// which only this file can make.
///
/// Kept in memory, one per library: it holds when the database cannot be written, and a launch has no click to void.
final class ActionGate: Sendable {
    /// What a decision is about.
    enum Scope: Hashable, Sendable {
        case card(String)
        case meeting(uuid: String)
        case meeting(id: Int64)
        case everyMeeting
        case sleep
        /// Meetings is switched off; `turnOn` ends it.
        case off
        /// Never ends.
        case quit
    }

    /// The meeting of a card, by both names a decision about it may use.
    struct Meeting: Hashable, Sendable {
        var id: Int64
        var uuid: String
    }

    /// What the gate knows. A copy read under the gate's lock (`read`).
    struct State: Sendable {
        /// One card as it was shown: the order of clicks counts only within it, so a click in a window that was not
        /// redrawn takes nothing from a click on the card as it is.
        fileprivate struct Shown: Hashable, Sendable {
            var uuid: String
            var revision: String
        }

        fileprivate var number = 0
        fileprivate var last: [Scope: Int] = [:]
        /// Undo, by card: the end of a countdown leaves such a card to the Undo that is on its way.
        fileprivate var undos: [String: Int] = [:]
        fileprivate var newest: [Shown: Int] = [:]
        fileprivate(set) var hasQuit = false
        fileprivate(set) var isOff = false

        /// No decision about the card, its meeting or everything came after the click.
        func holds(_ click: ActionClick, in meeting: Meeting) -> Bool {
            !hasQuit && !isOff
                && isNewer(
                    click.number,
                    than: [
                        .card(click.uuid), .meeting(uuid: meeting.uuid), .meeting(id: meeting.id), .everyMeeting,
                        .sleep, .off,
                    ])
        }

        /// No later click on the card as this one saw it.
        func isNewest(_ click: ActionClick) -> Bool {
            newest[Shown(uuid: click.uuid, revision: click.revision)] == click.number
        }

        /// Undo of this card was pressed after the click.
        func wasUndone(_ click: ActionClick) -> Bool { undos[click.uuid, default: 0] > click.number }

        /// Whether the removal an Undo asked for may still leave the Mac: no Quit, switching off or sleep since it was
        /// pressed. A later decision about the card does not stop it: a second Undo would leave both undone.
        func mayRemove(_ undo: ActionPress) -> Bool {
            !hasQuit && !isOff && isNewer(undo.number, than: [.sleep, .off])
        }

        private func isNewer(_ number: Int, than scopes: [Scope]) -> Bool {
            scopes.allSatisfy { number > last[$0, default: 0] }
        }
    }

    private let state = Mutex(State())

    /// A decision is pressed: taken before the first `await` of what it does.
    @discardableResult
    func press(_ scopes: Scope...) -> ActionPress { press(scopes) }

    @discardableResult
    func press(_ scopes: [Scope]) -> ActionPress {
        state.withLock { state in
            state.number += 1
            for scope in scopes {
                state.last[scope] = state.number
                if scope == .quit { state.hasQuit = true }
                if scope == .off { state.isOff = true }
            }
            return ActionPress(number: state.number)
        }
    }

    /// `press` of the card, noted as an Undo too.
    func pressUndo(_ uuid: String) -> ActionPress {
        state.withLock { state in
            state.number += 1
            state.last[.card(uuid)] = state.number
            state.undos[uuid] = state.number
            return ActionPress(number: state.number)
        }
    }

    /// The user pressed Approve or Open as Draft: taken before the first `await` of what the click does.
    func click(_ uuid: String, revision: String) -> ActionClick {
        state.withLock { state in
            state.number += 1
            state.newest[State.Shown(uuid: uuid, revision: revision)] = state.number
            return ActionClick(uuid: uuid, revision: revision, number: state.number)
        }
    }

    /// Meetings is on again. What was clicked while it was off stays void.
    func turnOn() {
        state.withLock {
            guard $0.isOff else { return }
            $0.number += 1
            $0.last[.off] = $0.number
            $0.isOff = false
        }
    }

    /// What the gate knows now. A decision may be pressed right after: what starts something uses `locked`.
    var current: State { state.withLock { $0 } }

    /// `body` under the gate's lock: no decision is pressed until it returns, so what it starts was decided on. The
    /// lock is taken before the database, never inside a transaction.
    func locked<T: Sendable>(_ body: (State) throws -> T) throws -> T {
        try state.withLock { try body($0) }
    }
}

/// One decision, as `ActionGate` numbered it. The writes of a decision ask for it; only this file makes one.
struct ActionPress: Sendable {
    fileprivate let number: Int
}

/// One click on one card. It can start something only until the next decision (`ActionGate.State.holds`).
struct ActionClick: Sendable {
    let uuid: String
    /// The card as the screen showed it (`ActionItem.revision`).
    let revision: String
    fileprivate let number: Int
}
