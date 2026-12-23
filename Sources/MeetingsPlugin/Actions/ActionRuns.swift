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
    }

    /// The card as the starting transaction sees it: whether the click still holds, and the state to answer when not.
    typealias Look = @Sendable (ActionCardChange) throws -> (holds: Bool, state: ActionState)

    private let library: MeetingsLibrary
    private let connectors: any ActionConnectors
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let changed: @Sendable () -> Void
    private let logger: Logger

    private var isOpen = true
    /// By action uuid. The token is the one on the row, so a timer of an earlier approval starts nothing.
    private var holds: [String: (token: UUID, timer: Task<Void, Never>)] = [:]
    private var calls: [String: Task<Void, Never>] = [:]
    /// Successes that found no library to be stored in. `open` writes them.
    private var late: [String: (call: Call, receipt: ActionReceipt)] = [:]
    /// Cards whose draft is on its way to the mail app, or whose Undo is asking the app. Behind a lock rather than the
    /// actor, so a change of a card can ask inside its own transaction (`isClaimed`).
    private nonisolated let claimed = Mutex<Set<String>>([])
    /// Cards with a call whose end is not on the row yet: the call is out (also while the plugin is off), or its
    /// success waits in `late`. A lock for the same reason as `claimed`.
    private nonisolated let unsettled = Mutex<Set<String>>([])
    /// Set by `quit()` and never cleared. A start is decided under this lock, so none begins after `quit()` returned.
    private nonisolated let isQuitting = Mutex(false)

    /// The app is quitting: no hold starts a call from now on, and nothing new is started. `shutDown` then puts the
    /// held cards back.
    nonisolated func quit() { isQuitting.withLock { $0 = true } }

    nonisolated var hasQuit: Bool { isQuitting.withLock { $0 } }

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
        isOpen = true
        let waiting = late
        late = [:]
        for (uuid, answer) in waiting { keep(uuid, answer.call, answer.receipt) }
        if !waiting.isEmpty { changed() }
    }

    /// The click: holds the card for `hold`, or sends it now when there is none, in the transaction that looks at it.
    /// Nothing is started for a card that another click, draft or call has; the answer is its state then.
    func start(_ uuid: String, draft: ActionDraft, hold: Duration?, look: Look) throws -> ActionState {
        guard isOpen else { throw MeetingActionSourceError.unavailable }
        guard let store = store() else { throw MeetingActionSourceError.storeUnavailable }
        let isFree = calls[uuid] == nil && late[uuid] == nil && !claimed.withLock { $0.contains(uuid) }
        let date = now()
        let until = hold.map { date.addingTimeInterval($0.seconds) }
        let started: (state: ActionState, token: UUID?, call: Call?)
        do {
            // Under the lock of `quit`, so nothing is held or started after it has returned.
            started = try isQuitting.withLock { quit in
                try store.changeAction(uuid) { card in
                    let seen = try look(card)
                    guard isFree, !quit, seen.holds else { return (seen.state, nil, nil) }
                    if let until {
                        guard let token = try card.hold(until: until, at: date) else { return (seen.state, nil, nil) }
                        return (.holding(until: until), token, nil)
                    }
                    let earlierTry = try card.read()?.0.flags.unconfirmedTry ?? false
                    guard try card.start(at: date) else { return (seen.state, nil, nil) }
                    return (.running, nil, Call(startedAt: date, earlierTry: earlierTry))
                }
            }
        } catch {
            throw MeetingActionSourceError(storeFailure: error)
        }
        if let token = started.token, let hold, let until {
            holds[uuid] = (token, timer(uuid, token: token, hold: hold, until: until, draft: draft))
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
    /// the plugin is off or the app quits. While it is claimed, no click starts the card.
    func claim(_ uuid: String) -> Bool {
        guard isOpen, calls[uuid] == nil, late[uuid] == nil else { return false }
        return isQuitting.withLock { quit in !quit && claimed.withLock { $0.insert(uuid).inserted } }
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
    func shutDown() async {
        isOpen = false
        let held = holds
        holds = [:]
        let store = store()
        for (uuid, hold) in held {
            hold.timer.cancel()
            // A row that cannot be written stays `holding`; the next launch puts it back.
            do { _ = try store?.cancelHeldAction(uuid) } catch { logger.error("A held action could not be put back") }
        }
        if !held.isEmpty { changed() }
        let pending = Array(calls.values)
        guard !pending.isEmpty else { return }
        _ = await withDeadline(Self.shutdownLimit, clock: clock) {
            for call in pending { await call.value }
        }
    }

    private func timer(_ uuid: String, token: UUID, hold: Duration, until: Date, draft: ActionDraft) -> Task<
        Void, Never
    > {
        Task { [clock] in
            do { try await clock.sleep(for: hold) } catch { return }
            self.end(uuid, token: token, until: until, draft: draft)
        }
    }

    /// The hold is over: the card starts when this hold is still the one on it.
    private func end(_ uuid: String, token: UUID, until: Date, draft: ActionDraft) {
        // An Undo or `shutDown` that got here first took the entry.
        guard isOpen, holds[uuid]?.token == token else { return }
        holds[uuid] = nil
        guard let store = store() else { return }
        let date = now()
        do {
            guard date.timeIntervalSince(until) <= Self.lateLimit else {
                // The Mac slept through the end: nothing is sent, and the card waits for another click.
                if try store.cancelHeldAction(uuid) { changed() }
                return
            }
            let earlierTry = try store.action(uuid: uuid)?.flags.unconfirmedTry ?? false
            // The sleep measured the hold. A wall clock set back meanwhile must not leave the card counting for good.
            let startedAt = max(date, until)
            // Under the lock of `quit`, so no call starts after it has returned.
            let (started, quit) = try isQuitting.withLock { quit in
                (try !quit && store.startHeldAction(uuid, token: token, at: startedAt), quit)
            }
            if started {
                changed()
                send(uuid, draft, Call(startedAt: startedAt, earlierTry: earlierTry))
            } else if quit, try store.cancelHeldAction(uuid) {
                changed()
            }
        } catch {
            logger.error("A held action could not be started")
            _ = try? store.cancelHeldAction(uuid)
            changed()
        }
    }

    /// The card is `running` in the database by now, so a quit from here on reads as `unknownOutcome`.
    private func send(_ uuid: String, _ draft: ActionDraft, _ call: Call) {
        unsettled.withLock { _ = $0.insert(uuid) }
        calls[uuid] = Task {
            let context = ActionExecutionContext(reached: { checkpoint in await self.record(uuid, checkpoint) })
            let result = await self.connectors.execute(draft, context: context)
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
