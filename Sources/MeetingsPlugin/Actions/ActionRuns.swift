import Foundation
import LintelCore
import LintelKit
import Synchronization
import os

/// The holds that count down and the calls under way, of this process (spec `2026-12-09-post-meeting-actions`,
/// "Execution, hold and undo").
///
/// Every step that starts, cancels or ends a hold runs on this actor, so an Undo, a hold that ends and the plugin
/// switching off never cross: each sees what the other left. That a click sends at most once is the database's doing:
/// one transaction looks at the card and starts it.
actor ActionRuns {
    /// How long `shutDown` waits for calls that are under way.
    static let shutdownLimit: Duration = .seconds(5)
    /// A countdown that ends this long after its deadline was slept through: there was no time left to press Undo.
    static let lateLimit: TimeInterval = 2

    /// One call under way: the start that names it on the row, and whether a try before it was never confirmed.
    private struct Call: Sendable {
        var startedAt: Date
        var earlierTry: Bool
        /// The user said, after that try, that what it was to make is not there.
        var notThereConfirmed: Bool
    }

    /// The card as the starting transaction sees it: whether the click still holds, and the state to answer when not.
    typealias Look = @Sendable (ActionCardClick) throws -> (holds: Bool, state: ActionState)

    /// What a click that also confirms the card's one proposal writes (`ActionSource.approve(_:confirming:)`), in the
    /// click's own transaction and only when the click may start: `false` when the card would still ask after it.
    typealias Confirm = @Sendable (ActionCardClick) throws -> Bool

    /// Thrown inside a click's transaction so that it keeps nothing of a confirmation that started nothing.
    struct Unconfirmed: Error {
        var state: ActionState
    }

    private let library: MeetingsLibrary
    private let connectors: any ActionConnectors
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let changed: @Sendable () -> Void
    private let logger: Logger

    /// One countdown: the token is the one on the row, so a timer of an earlier approval starts nothing.
    private struct Hold {
        var token: UUID
        var click: ActionClick
        var meeting: ActionGate.Meeting
        var timer: Task<Void, Never>
    }

    /// By action uuid.
    private var holds: [String: Hold] = [:]
    private var calls: [String: Task<Void, Never>] = [:]
    /// Successes that found no library to be stored in. `open` writes them.
    private var late: [String: (call: Call, receipt: ActionReceipt)] = [:]
    /// Cards whose draft is on its way to the mail app, or whose Undo is asking the app. Behind a lock rather than the
    /// actor, so a change of a card can ask inside its own transaction (`isBusy`).
    private nonisolated let claimed = Mutex<Set<String>>([])
    /// Cards with a call whose end is not on the row yet: the call is out (also while the plugin is off), or its
    /// success waits in `late`. A lock for the same reason as `claimed`.
    private nonisolated let unsettled = Mutex<Set<String>>([])
    /// The library's gate. A start is decided under its lock, so none begins after a press has returned.
    private nonisolated let gate: ActionGate

    /// Whether no decision has voided the click so far. Not for use inside a transaction.
    nonisolated func isValid(_ click: ActionClick, in meeting: ActionGate.Meeting) -> Bool {
        gate.current.holds(click, in: meeting)
    }

    /// The Mac is going to sleep: every click and countdown so far is void, from this call on. The task puts the held
    /// cards back; one it does not reach in time is stopped at its end, by the gate or by `lateLimit`.
    @discardableResult
    nonisolated func macWillSleep() -> Task<Void, Never> {
        gate.press(.sleep)
        return Task { await self.putBackVoided() }
    }

    /// One transaction over the card of a click. `mayStart`: no decision voided the click and no later one waits on the
    /// card as it saw it. `isValid`: the first of the two alone, for a draft, whose turn was settled by `claim`.
    nonisolated func decide<T: Sendable>(
        _ click: ActionClick, meeting: ActionGate.Meeting, in store: MeetingsStore,
        _ body: (ActionCardClick, _ isValid: Bool, _ mayStart: Bool) throws -> T
    ) throws -> T {
        try gate.locked { state in
            let isValid = state.holds(click, in: meeting)
            let mayStart = isValid && state.isNewest(click)
            return try store.clickAction(click.uuid) { try body($0, isValid, mayStart) }
        }
    }

    /// How many cards count down. For tests.
    var holdCount: Int { holds.count }

    /// Waits for the calls under way to be answered and stored. For tests; `except`: cards whose call is held back.
    func settleCalls(except held: Set<String> = []) async {
        for (uuid, call) in calls where !held.contains(uuid) { await call.value }
    }

    /// Waits for the hold timers that were not cancelled to do their work. For tests, after the clock has passed
    /// their deadlines; before that it waits for them.
    func settleTimers() async {
        for hold in holds.values where !hold.timer.isCancelled { await hold.timer.value }
    }

    init(
        library: MeetingsLibrary, connectors: any ActionConnectors, clock: any Clock<Duration>,
        now: @escaping @Sendable () -> Date = { Date() }, changed: @escaping @Sendable () -> Void, logger: Logger
    ) {
        self.library = library
        gate = library.actionGate
        self.connectors = connectors
        self.clock = clock
        self.now = now
        self.changed = changed
        self.logger = logger
    }

    /// The library open now, asked at every step: it can be closed and opened again while a hold counts down.
    private func store() -> MeetingsStore? { library.storeBox.withLock { $0 } }

    /// The plugin is on again.
    func open() {
        gate.turnOn()
        let waiting = late
        late = [:]
        for (uuid, answer) in waiting { keep(uuid, answer.call, answer.receipt) }
        if !waiting.isEmpty { changed() }
    }

    /// The click: holds the card for `hold`, or sends it now when there is none, in the transaction that looks at it.
    /// Nothing is started for a card that another click, draft or call has; the answer is its state then.
    func start(
        _ click: ActionClick, meeting: ActionGate.Meeting, draft: ActionDraft, hold: Duration?, look: Look,
        confirm: Confirm? = nil
    ) throws -> ActionState {
        let uuid = click.uuid
        guard !gate.current.isOff else { throw MeetingActionSourceError.unavailable }
        guard let store = store() else { throw MeetingActionSourceError.storeUnavailable }
        let isFree = calls[uuid] == nil && late[uuid] == nil && !claimed.withLock { $0.contains(uuid) }
        let date = now()
        let until = hold.map { date.addingTimeInterval($0.seconds) }
        let started: (state: ActionState, token: UUID?, call: Call?)
        do {
            started = try decide(click, meeting: meeting, in: store) { card, _, mayStart in
                let seen = try look(card)
                guard isFree, mayStart, seen.holds else { return (seen.state, nil, nil) }
                /// Nothing started: a confirmation written for this start goes back with the transaction.
                func refused() throws -> (ActionState, UUID?, Call?) {
                    guard confirm == nil else { throw Unconfirmed(state: seen.state) }
                    return (seen.state, nil, nil)
                }
                if let confirm, try !confirm(card) { return try refused() }
                if let until {
                    guard let token = try card.hold(until: until, at: date) else { return try refused() }
                    return (.holding(until: until), token, nil)
                }
                let flags = try card.read()?.0.flags
                guard try card.start(at: date) else { return try refused() }
                return (
                    .running, nil,
                    Call(
                        startedAt: date, earlierTry: flags?.unconfirmedTry ?? false,
                        notThereConfirmed: flags?.sentChecked == true)
                )
            }
        } catch let unconfirmed as Unconfirmed {
            return unconfirmed.state
        } catch {
            throw MeetingActionSourceError(storeFailure: error)
        }
        if let token = started.token, let hold, let until {
            let timer = timer(uuid, token: token, hold: hold, until: until, draft: draft)
            holds[uuid] = Hold(token: token, click: click, meeting: meeting, timer: timer)
            changed()
        } else if let call = started.call {
            changed()
            send(uuid, draft, call)
        }
        return started.state
    }

    /// Undo during the hold: nothing is sent. `false` when the card is not held.
    func cancel(_ uuid: String) throws -> Bool {
        // The timer first: whatever the write below does, nothing is sent after Undo.
        let held = holds.removeValue(forKey: uuid)
        held?.timer.cancel()
        guard let store = store() else { throw MeetingActionSourceError.storeUnavailable }
        let cancelled: Bool
        do {
            // Nothing held, nothing to write. A row may still be `holding` without a timer (a write that failed).
            guard try held != nil || store.action(uuid: uuid)?.state == .holding else { return false }
            cancelled = try store.cancelHeldAction(uuid)
        } catch {
            throw MeetingActionSourceError(storeFailure: error)
        }
        if cancelled { changed() }
        return cancelled
    }

    /// One draft or Undo per card at a time: `false` while another one or a call is under way or not stored, and while
    /// the plugin is off or the app quits. While it is claimed, no click starts the card. `draft`: a draft's click,
    /// which gets no claim when it is void or a later one waits.
    func claim(_ uuid: String, for draft: (click: ActionClick, meeting: ActionGate.Meeting)? = nil) -> Bool {
        guard calls[uuid] == nil, late[uuid] == nil else { return false }
        let isClaimed = try? gate.locked { state in
            guard !state.hasQuit, !state.isOff else { return false }
            if let draft, !(state.holds(draft.click, in: draft.meeting) && state.isNewest(draft.click)) { return false }
            return claimed.withLock { $0.insert(uuid).inserted }
        }
        return isClaimed == true
    }

    func release(_ uuid: String) { claimed.withLock { _ = $0.remove(uuid) } }

    /// Whether something of this card is on its way: a draft, an Undo, or a call whose end is not on the row. The card
    /// cannot be changed meanwhile.
    nonisolated func isBusy(_ uuid: String) -> Bool {
        claimed.withLock { $0.contains(uuid) } || unsettled.withLock { $0.contains(uuid) }
    }

    /// The plugin goes off or the app quits: every countdown ends with nothing sent and its card back as it was. Calls
    /// already made are waited for, for `shutdownLimit`; one that takes longer finds the library closed and is
    /// `unknownOutcome` at the next launch.
    nonisolated func shutDown() async {
        // Before the hop to the actor: what the user switched off is void from this call on.
        gate.press(.off)
        await close()
    }

    private func close() async {
        putBackVoided()
        let pending = Array(calls.values)
        guard !pending.isEmpty else { return }
        _ = await withDeadline(Self.shutdownLimit, clock: clock) {
            for call in pending { await call.value }
        }
    }

    /// Ends every countdown whose click a decision has voided, with nothing sent. `card`: that card alone, and not one
    /// whose Undo is on its way.
    func putBackVoided(card: String? = nil) {
        let state = gate.current
        let voided = holds.filter { uuid, hold in
            guard card == nil || (uuid == card && !state.wasUndone(hold.click)) else { return false }
            return !state.holds(hold.click, in: hold.meeting)
        }
        let store = store()
        for (uuid, hold) in voided {
            holds[uuid] = nil
            hold.timer.cancel()
            // A row that cannot be written stays `holding`; the next launch puts it back.
            do { _ = try store?.cancelHeldAction(uuid) } catch { logger.error("A held action could not be put back") }
        }
        if !voided.isEmpty { changed() }
    }

    private func timer(_ uuid: String, token: UUID, hold: Duration, until: Date, draft: ActionDraft) -> Task<
        Void, Never
    > {
        Task { [clock] in
            do { try await clock.sleep(for: hold) } catch { return }
            self.end(uuid, token: token, until: until, draft: draft)
        }
    }

    /// What became of a countdown that ended.
    private enum End {
        case started
        /// The click is void or the countdown ran over: the card goes back with nothing sent. `ranOver`: no decision
        /// voided it.
        case putBack(ranOver: Bool)
        /// Undo was pressed and `cancel` is on its way: the card is its to put back.
        case leftToUndo
        /// The row is not held by this hold any more.
        case gone
    }

    /// The hold is over: the card starts when this hold is still the one on it and no decision voided its click.
    private func end(_ uuid: String, token: UUID, until: Date, draft: ActionDraft) {
        // An Undo, a decision or `shutDown` that got here first took the entry.
        guard let held = holds[uuid], held.token == token else { return }
        guard let store = store() else {
            holds[uuid] = nil
            return
        }
        let date = now()
        // The Mac slept through the end: there was no time left to press Undo.
        let isLate = date.timeIntervalSince(until) > Self.lateLimit
        do {
            let flags = try store.action(uuid: uuid)?.flags
            let earlierTry = flags?.unconfirmedTry ?? false
            let notThereConfirmed = flags?.sentChecked == true
            // The sleep measured the hold. A wall clock set back meanwhile must not leave the card counting for good.
            let startedAt = max(date, until)
            // Under the lock of the gate, so no call starts after what voids the click has returned.
            let end: End = try gate.locked { state in
                if state.wasUndone(held.click) { return .leftToUndo }
                let holds = state.holds(held.click, in: held.meeting)
                guard !isLate, holds else { return .putBack(ranOver: holds) }
                return try store.startHeldAction(uuid, token: token, at: startedAt) ? .started : .gone
            }
            if case .leftToUndo = end { return }
            holds[uuid] = nil
            switch end {
            case .started:
                changed()
                let call = Call(startedAt: startedAt, earlierTry: earlierTry, notThereConfirmed: notThereConfirmed)
                send(uuid, draft, call)
            case .putBack(let ranOver):
                // A countdown that ran over ends with nothing sent: that voids the clicks that waited on its card.
                // Where a decision ended it, that one has voided them; a click pressed after it stands.
                if ranOver { gate.press(.card(uuid)) }
                if try store.cancelHeldAction(uuid) { changed() }
            case .leftToUndo, .gone: break
            }
        } catch {
            holds[uuid] = nil
            gate.press(.card(uuid))
            logger.error("A held action could not be started")
            _ = try? store.cancelHeldAction(uuid)
            changed()
        }
    }

    /// The card is `running` in the database by now, so a quit from here on reads as `unknownOutcome`.
    private func send(_ uuid: String, _ draft: ActionDraft, _ call: Call) {
        unsettled.withLock { _ = $0.insert(uuid) }
        calls[uuid] = Task {
            let context = ActionExecutionContext(
                reached: { checkpoint in await self.record(uuid, checkpoint) }, actionID: uuid,
                notThereConfirmed: call.notThereConfirmed)
            var result = await self.connectors.execute(draft, context: context)
            // Undo is held to the account the thing was made with.
            if case .done(var receipt) = result, receipt.account == nil {
                receipt.account = draft.account?.address
                result = .done(receipt)
            }
            self.finish(uuid, call, result)
        }
    }

    private func record(_ uuid: String, _ checkpoint: ActionCheckpoint) -> Bool {
        (try? store()?.recordActionCheckpoint(uuid, checkpoint)) ?? false
    }

    private func finish(_ uuid: String, _ call: Call, _ result: ActionExecution) {
        calls[uuid] = nil
        switch result {
        case .done(let receipt): keep(uuid, call, receipt)
        case .failed(let failure, let trace):
            // A failure that finds no library stays `unknownOutcome` after the next launch or open.
            do { _ = try store()?.failAction(uuid, failure: failure, trace: trace) } catch {
                logger.error("The end of an action could not be stored")
            }
            settle(uuid)
        }
        changed()
    }

    /// What the app says it made is made: stored also when the library was closed meanwhile and recovery has named the
    /// call unknown, so that Try Again cannot make it a second time.
    private func keep(_ uuid: String, _ call: Call, _ receipt: ActionReceipt) {
        guard let store = store() else {
            late[uuid] = (call, receipt)
            return
        }
        do {
            if try !store.completeAction(uuid, receipt: receipt) {
                _ = try store.completeLateAction(
                    uuid, receipt: receipt, startedAt: call.startedAt, earlierTry: call.earlierTry)
            }
            settle(uuid)
        } catch {
            // The row stays `running`; the next launch names it `unknownOutcome`, never sends it again.
            late[uuid] = (call, receipt)
            logger.error("The end of an action could not be stored")
        }
    }

    private func settle(_ uuid: String) { unsettled.withLock { _ = $0.remove(uuid) } }
}

extension Duration {
    fileprivate var seconds: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
