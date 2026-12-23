import Foundation
import LintelCore
import LintelKit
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
    /// Cards whose draft is on its way to the mail app, or whose Undo is asking the app.
    private var claimed: Set<String> = []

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
    func open() { isOpen = true }

    /// The click: holds the card for `hold`, or sends it now when there is none, in the transaction that looks at it.
    /// Nothing is started for a card that another click, draft or call has; the answer is its state then.
    func start(_ uuid: String, draft: ActionDraft, hold: Duration?, look: Look) throws -> ActionState {
        guard isOpen else { throw MeetingActionSourceError.unavailable }
        guard let store = store() else { throw MeetingActionSourceError.storeUnavailable }
        let isFree = calls[uuid] == nil && !claimed.contains(uuid)
        let date = now()
        let until = hold.map { date.addingTimeInterval($0.seconds) }
        let started: (state: ActionState, token: UUID?, runs: Bool)
        do {
            started = try store.changeAction(uuid) { card in
                let seen = try look(card)
                guard isFree, seen.holds else { return (seen.state, nil, false) }
                if let until {
                    guard let token = try card.hold(until: until, at: date) else { return (seen.state, nil, false) }
                    return (.holding(until: until), token, false)
                }
                guard try card.start(at: date) else { return (seen.state, nil, false) }
                return (.running, nil, true)
            }
        } catch {
            throw MeetingActionSourceError(storeFailure: error)
        }
        if let token = started.token, let hold, let until {
            holds[uuid] = (token, timer(uuid, token: token, hold: hold, until: until, draft: draft))
            changed()
        } else if started.runs {
            changed()
            send(uuid, draft)
        }
        return started.state
    }

    /// Undo during the hold: nothing is sent. `false` when the card is not held.
    func cancel(_ uuid: String) throws -> Bool {
        guard let store = store() else { throw MeetingActionSourceError.storeUnavailable }
        let cancelled: Bool
        do {
            cancelled = try store.cancelHeldAction(uuid)
        } catch {
            throw MeetingActionSourceError(storeFailure: error)
        }
        if cancelled {
            holds.removeValue(forKey: uuid)?.timer.cancel()
            changed()
        }
        return cancelled
    }

    /// One draft or Undo per card at a time: `false` while another one or a call is under way, and while the plugin is
    /// off. While it is claimed, no click starts the card.
    func claim(_ uuid: String) -> Bool {
        guard isOpen, calls[uuid] == nil else { return false }
        return claimed.insert(uuid).inserted
    }

    func release(_ uuid: String) { claimed.remove(uuid) }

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
        do {
            // The sleep measured the hold. A wall clock set back meanwhile must not leave the card counting for good.
            if try store.startHeldAction(uuid, token: token, at: max(now(), until)) {
                changed()
                send(uuid, draft)
            }
        } catch {
            logger.error("A held action could not be started")
            _ = try? store.cancelHeldAction(uuid)
            changed()
        }
    }

    /// The card is `running` in the database by now, so a quit from here on reads as `unknownOutcome`.
    private func send(_ uuid: String, _ draft: ActionDraft) {
        calls[uuid] = Task {
            let context = ActionExecutionContext(reached: { checkpoint in await self.record(uuid, checkpoint) })
            let result = await self.connectors.execute(draft, context: context)
            self.finish(uuid, result)
        }
    }

    private func record(_ uuid: String, _ checkpoint: ActionCheckpoint) -> Bool {
        (try? store()?.recordActionCheckpoint(uuid, checkpoint)) ?? false
    }

    private func finish(_ uuid: String, _ result: ActionExecution) {
        calls[uuid] = nil
        do {
            switch result {
            case .done(let receipt): _ = try store()?.completeAction(uuid, receipt: receipt)
            case .failed(let failure, let trace): _ = try store()?.failAction(uuid, failure: failure, trace: trace)
            }
        } catch {
            // The row stays `running`; the next launch names it `unknownOutcome`, never sends it again.
            logger.error("The end of an action could not be stored")
        }
        changed()
    }
}

extension Duration {
    fileprivate var seconds: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
