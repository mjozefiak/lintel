import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

private let subject = ActionFieldID(rawValue: "subject")
private let recipients = ActionFieldID(rawValue: "to")
private let origin = Date(timeIntervalSince1970: 10_000)
/// A subject that claims a file: a card with it asks.
private let claim = "W załączeniu oferta"

/// One call or draft that left, by the card its recipient names.
private struct Sent: Sendable {
    var card: Int
    var subject: String
    var endsUnanswered = false
}

/// A call that stays out until the sequence lets it answer.
private struct Stall: Sendable {
    var gate = Latch()
    var arrived = CountLatch()
}

/// Answers at once, except where a click or a change is told to wait for the app's status, and a call to stay out.
private final class ParkingConnectors: ActionConnectors {
    /// The status call, counted from the arming, that parks; `gate` lets it answer and `arrived` says it got there.
    let arm = Shared<(after: Int, gate: Latch, arrived: CountLatch)?>(nil)
    let holds = Shared(true)
    let failsNext = Shared(false)
    let endsUnknownNext = Shared(false)
    /// By card: the next call on it stays out. Taken by that call.
    let stalls = Shared<[Int: Stall]>([:])
    let sent = Shared<[Sent]>([])

    func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
        var parked: (after: Int, gate: Latch, arrived: CountLatch)?
        arm.update { armed in
            guard let current = armed else { return }
            if current.after == 1 {
                parked = current
                armed = nil
            } else {
                armed = (current.after - 1, current.gate, current.arrived)
            }
        }
        if let parked {
            parked.arrived.increment()
            await parked.gate.wait()
        }
        return ConnectionStatusSummary(state: .connected, appName: "Google")
    }

    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] {
        [
            ActionFieldSpec(id: recipients, label: .verbatim("To"), type: .people),
            ActionFieldSpec(id: subject, label: .verbatim("Subject"), type: .text, isRequired: true),
        ]
    }

    @discardableResult
    private func record(_ draft: ActionDraft, endsUnanswered: Bool = false) -> Int {
        var card = -1
        var text = ""
        for field in draft.values {
            if case .people(let people) = field.value { card = people.first.flatMap { Int($0.name) } ?? -1 }
            if case .text(let value) = field.value { text = value }
        }
        sent.update { $0.append(Sent(card: card, subject: text, endsUnanswered: endsUnanswered)) }
        return card
    }

    func hold(for draft: ActionDraft, automation: String?) async -> Duration? { holds.get() ? .seconds(6) : nil }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        var (fails, unknown) = (false, false)
        failsNext.update {
            fails = $0
            $0 = false
        }
        endsUnknownNext.update {
            unknown = $0
            $0 = false
        }
        let card = record(draft, endsUnanswered: unknown)
        var stall: Stall?
        stalls.update { stall = $0.removeValue(forKey: card) }
        if let stall {
            stall.arrived.increment()
            await stall.gate.wait()
        }
        if unknown { return .failed(.unknownOutcome) }
        return fails ? .failed(.offline) : .done(ActionReceipt(remoteID: "made", completedAt: origin))
    }
    func openDraft(_ draft: ActionDraft) async -> ActionExecution {
        record(draft)
        return .done(ActionReceipt(completedAt: origin))
    }
    func revert(kind: ActionKind, connector: ConnectorID, remoteID: String) async throws(ActionFailure) {}
    func preferredMailAccount() async -> ActionAccount? { nil }
    func targets() async -> [ActionTarget] { [] }
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] { [] }
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func automations() async -> [ActionAutomation] { [] }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution {
        .failed(.notConnected)
    }
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        .drop(.notConnected)
    }
}

private struct Click: Sendable {
    var id: Int
    var card: Int
    var revision: String
    /// The step of the sequence it was made at.
    var step: Int
    var isDraft: Bool
}

/// What a part of a click is checked against: the cards and the marks as they were before it ran.
private struct Before {
    var cards: [Int: ActionItem]
    var sent: Int
    var token: String?
    var sleeps: Int
}

private struct Waiting {
    var click: Click
    var gate: Latch
    var task: Task<Void, Never>
}

/// A change that was pressed and waits for the app.
private struct PendingChange {
    var card: Int
    var gate: Latch
    var task: Task<Bool, Never>
}

/// One launch of the app: its library, with the gate, and the two sources over it.
private struct Launch {
    var library: MeetingsLibrary
    var source: MeetingActionSource
    var notes: MeetingNoteSource
}

/// One random sequence, with what must be true of it kept beside the real thing. The model is the rule, not the code:
/// a decision voids, when it is pressed, every click made before it, and nothing else does.
@MainActor
private final class ClickSequence {
    static let cards = 3
    /// The card that needs a file and so asks until the user says it may go without.
    static let fileCard = 1

    let rig: ActionsRig
    /// `ActionFileReady`: the file card stands ready, and still only ever opens as a draft.
    let readiesFileMail: Bool
    /// In memory: a sequence is about the order of events, and a disk would only slow it.
    let store: MeetingsStore
    let connectors = ParkingConnectors()
    let clock = LintelTestSupport.TestClock()
    let drift = Shared<TimeInterval>(0)
    private var launches: [Launch] = []
    var keys: [ActionKey] = []
    private var random: QueueSeed
    private(set) var log: [String] = []
    private(set) var violation: String?

    private var step = 0
    private var clicks = 0
    private var isOn = true
    private var isTrashed = false
    private var isBroken = false
    /// "Quit" was pressed and the app has not shut down yet.
    private var isQuitting = false
    /// What each of the two windows shows.
    private var windows: [[Int: String]] = [[:], [:]]
    private var waiting: [Waiting] = []
    private var pending: [PendingChange] = []
    /// Calls that are out, by card: the launch that made them and what lets them answer.
    private var out: [Int: (launch: Int, stall: Stall)] = [:]
    /// The click whose countdown each card is in.
    private var holdOwner: [Int: Click] = [:]
    /// The step of the last decision about a card, and of the last thing that voids every click.
    private var decided = [Int](repeating: 0, count: cards)
    private var stopped = 0
    /// The newest click on a card as it was shown.
    private var newest: [String: Int] = [:]
    /// Rows that may stay `holding` with no countdown: their card could not be written when it was to go back. The next
    /// launch puts them back.
    private var stuck: Set<Int> = []
    /// Clicks with nothing in their way: each must end in a call or a draft.
    private var owed: [Int: Click] = [:]
    private var used: Set<Int> = []
    /// Cards whose mail may be out: a send of one got no answer and the user has not said since that it is not there.
    private var unanswered: Set<Int> = []
    private(set) var sends = 0
    private(set) var kept = 0

    var note: NoteKey { NoteKey(pluginID: "meetings", id: "m-click") }
    private var launch: Launch { launches[launches.count - 1] }
    private var source: MeetingActionSource { launch.source }

    init(rig: ActionsRig, seed: UInt64, readiesFileMail: Bool) async throws {
        self.rig = rig
        self.readiesFileMail = readiesFileMail
        random = QueueSeed(seed: seed)
        let queue = try DatabaseQueue()
        try MeetingsStore.migrator.migrate(queue)
        let store = MeetingsStore(database: queue)
        self.store = store
        let meeting = try store.insertMeeting(
            uuid: "m-click", startedAt: Date(timeIntervalSince1970: 1000), speechModelID: "m", status: .ready)
        let speaker = try store.insertSpeaker(
            meetingID: meeting, label: "Anna Testowa", isSelf: false, channel: .system)
        let segment = try store.insertSegment(
            meetingID: meeting, channel: .system, startMs: 4200, endMs: 6000, text: "I will send it",
            speakerID: speaker)
        _ = try store.beginDetection(meeting)
        let actions = (0..<Self.cards).map { card in
            DetectedAction(
                content: NewActionContent(
                    kind: .mail, connector: ConnectorID(rawValue: "google"), title: "Card \(card)",
                    fields: [
                        StoredActionField(
                            id: recipients, type: .people,
                            value: .people([ActionPerson(name: "\(card)", address: "c\(card)@example.com")])),
                        StoredActionField(id: subject, type: .text, value: .text("Offer")),
                    ],
                    flags: ActionFlags(needsFile: card == Self.fileCard)),
                evidence: ActionEvidence(
                    quote: "I will send it", segmentID: segment, speakerID: speaker, speakerName: "Speaker 1",
                    speakerRole: .other),
                taskRef: nil)
        }
        let uuids = try #require(
            try store.finishDetection(
                meeting, actions: actions, writer: ActionsFixtureSet.claudeMark, promptVersion: "p",
                at: Date(timeIntervalSince1970: 2000)))
        keys = uuids.map { ActionKey(pluginID: "meetings", id: $0) }
        launches.append(makeLaunch())
        await refresh(0)
        await refresh(1)
    }

    /// A launch has a library of its own, so nothing pressed in an earlier one is known to it.
    private func makeLaunch() -> Launch {
        let library = rig.harness.library()
        library.storeBox.withLock { $0 = store }
        let (date, drift) = (clock.date(origin: origin), drift)
        let now: @Sendable () -> Date = { date().addingTimeInterval(drift.get()) }
        let source = MeetingActionSource(
            library: library, settings: rig.settings, connectors: connectors, board: rig.service.board,
            hub: NoteChangeHub(), retry: { _ in false }, changed: {}, now: now, pasteboard: RecordingPasteboard(),
            runs: ActionRuns(
                library: library, connectors: connectors, clock: clock, now: now, changed: {},
                logger: rig.harness.context.logger),
            readiesFileMail: readiesFileMail)
        let notes = MeetingNoteSource(
            library: library, board: nil, hub: NoteChangeHub(), regenerate: nil,
            openNotesModel: {}, now: { origin })
        return Launch(library: library, source: source, notes: notes)
    }

    private func roll(_ bound: Int) -> Int { Int.random(in: 0..<bound, using: &random) }

    private func fail(_ what: String) {
        if violation == nil { violation = "step \(step): \(what)" }
    }

    private func shown() async -> [Int: ActionItem] {
        guard !isTrashed, let items = try? await source.actions(for: note) else { return [:] }
        var cards: [Int: ActionItem] = [:]
        for (card, key) in keys.enumerated() { cards[card] = items.first { $0.key == key } }
        return cards
    }

    private func refresh(_ window: Int) async {
        for (card, item) in await shown() { windows[window][card] = item.revision }
    }

    private func state(_ card: Int) -> StoredActionState? { (try? store.action(uuid: keys[card].id))??.state }

    private func isHolding(_ card: Int) -> Bool { state(card) == .holding }

    /// A countdown ended by something while nothing can be written leaves its row as it was.
    private func noteStuck() {
        if isBroken { stuck.formUnion((0..<Self.cards).filter { isHolding($0) }) }
    }

    /// No decision leaves its card counting down.
    private func expectNoCountdown(_ card: Int, _ after: String) {
        if isHolding(card), !isBroken, !stuck.contains(card) { fail("\(after) left card \(card) counting down") }
    }

    /// Mostly a card in one of `states`, so that the sequence keeps having something to do.
    private func pick(_ states: [StoredActionState]) -> Int {
        let fitting = (0..<Self.cards).filter { state($0).map(states.contains) ?? false }
        return fitting.isEmpty || roll(4) == 0 ? roll(Self.cards) : fitting[roll(fitting.count)]
    }

    private func token(_ card: Int) -> String? {
        try? store.read {
            try String.fetchOne(
                $0, sql: "SELECT hold_token FROM meeting_action WHERE uuid = ? AND state = 'holding'",
                arguments: [self.keys[card].id])
        }
    }

    private func asks(_ card: Int, _ item: ActionItem) -> Bool {
        if item.questions.contains(where: { $0.kind == .unconfirmedSend }) { return true }
        if item.fields.first(where: { $0.id == subject })?.value == .text(claim) { return true }
        guard card == Self.fileCard else { return false }
        return (try? store.action(uuid: keys[card].id))??.flags.fileConfirmed != true
    }

    /// A click that asks for what the card never does: a mail with a file is opened as a draft, never sent.
    private func isRefused(_ click: Click) -> Bool {
        readiesFileMail && click.card == Self.fileCard && !click.isDraft
    }

    /// Waits until every call that is not held back has its end on the row.
    private func settle() async {
        for (card, call) in out where call.launch == launches.count - 1 && state(card) == .running {
            if await !call.stall.arrived.wait(atLeast: 1) {
                fail("card \(card) is running and no call of this launch is out")
            }
        }
        let held = out.filter { $0.value.launch == launches.count - 1 }.map { keys[$0.key].id }
        await source.settleCalls(except: Set(held))
    }

    // MARK: What voids a click

    /// A decision about the card is pressed: what was clicked before it starts nothing, and its countdown ends.
    private func decide(_ card: Int) {
        noteStuck()
        decided[card] = step
        owed = owed.filter { $0.value.card != card }
        holdOwner[card] = nil
    }

    private func decideAll() {
        for card in 0..<Self.cards { decide(card) }
    }

    private func stopAll() {
        noteStuck()
        stopped = step
        owed = [:]
        holdOwner = [:]
    }

    /// The card was written and is no longer as a click saw it: not a decision, but such a click has no card to send.
    private func changedCard(_ card: Int) { owed = owed.filter { $0.value.card != card } }

    // MARK: What leaves

    /// Books what left since the last look to the click that started it.
    private func book(_ before: Int, to click: Click?) {
        for sent in connectors.sent.get().dropFirst(before) {
            guard let click = click ?? holdOwner.removeValue(forKey: sent.card) else {
                fail("card \(sent.card) sent with no click behind it")
                continue
            }
            sends += 1
            if isQuitting { fail("click \(click.id) sent after Quit") }
            if isRefused(click) { fail("click \(click.id) sent a mail with a file instead of opening it") }
            if click.card != sent.card { fail("click \(click.id) on card \(click.card) sent card \(sent.card)") }
            if !used.insert(click.id).inserted { fail("click \(click.id) sent twice") }
            if click.step <= decided[sent.card] { fail("click \(click.id) sent after a later decision") }
            if click.step <= stopped { fail("click \(click.id) sent after a later stop") }
            if sent.subject == claim { fail("click \(click.id) sent a card whose text claims a file") }
            if unanswered.contains(sent.card) { fail("click \(click.id) sent a mail that may be out already") }
            if sent.endsUnanswered { unanswered.insert(sent.card) }
            if owed.removeValue(forKey: click.id) != nil { kept += 1 }
        }
    }

    /// Read before the part of a click runs, so that nothing it does is taken for what was there.
    private func look(_ card: Int) async -> Before {
        let cards = await shown()
        return Before(cards: cards, sent: connectors.sent.get().count, token: token(card), sleeps: clock.sleepCalls)
    }

    /// Checks what the part of a click that just ran, up to where it waits or ends, has started.
    private func check(_ click: Click, since before: Before) async {
        await settle()
        let after = token(click.card)
        let heldNow = after != nil && after != before.token
        if heldNow {
            // The countdown is asleep before anything moves the clock.
            await clock.waitForSleepCalls(before.sleeps + 1)
            holdOwner[click.card] = click
        }
        let sentNow = connectors.sent.get().count > before.sent
        if heldNow || sentNow {
            if isQuitting { fail("click \(click.id) started after Quit") }
            if isRefused(click) { fail("click \(click.id) started a mail with a file that only opens as a draft") }
            // What a start must find: the card the click saw, asking nothing, and no later click on it.
            let card = before.cards[click.card]
            if card?.revision != click.revision { fail("click \(click.id) started a card it did not see") }
            if let card, asks(click.card, card) { fail("click \(click.id) started a card that asks") }
            if let last = newest["\(click.card) \(click.revision)"], last != click.id {
                fail("click \(click.id) started although click \(last) waited on the same card")
            }
            // Whoever else waits for this card has been answered by this start.
            owed = owed.filter { $0.value.card != click.card || $0.key == click.id }
            if click.step <= decided[click.card] || click.step <= stopped {
                fail("click \(click.id) started after it was voided")
            }
        }
        if sentNow { book(before.sent, to: click) }
    }

    private func makeClick() async {
        let (window, card) = (roll(2), pick([.ready, .failed, .unknownOutcome, .holding]))
        if roll(10) < 8 { await refresh(window) }
        guard let revision = windows[window][card] else { return }
        clicks += 1
        let click = Click(id: clicks, card: card, revision: revision, step: step, isDraft: roll(5) == 0)
        newest["\(card) \(revision)"] = click.id
        owed = owed.filter { $0.value.card != card || $0.value.revision != revision }
        let before = await look(card)
        if isOn, !isBroken, !isQuitting, !isRefused(click), let item = before.cards[card], item.revision == revision,
            !asks(card, item)
        {
            switch item.state {
            case .ready, .failed, .unknownOutcome: owed[click.id] = click
            default: break
            }
        }
        // Where the app is slow to answer: the first or the second question, or not at all.
        let park = roll(3)
        let gate = Latch()
        let arrived = CountLatch()
        connectors.holds.update { $0 = roll(5) != 0 }
        connectors.arm.update { $0 = park == 0 ? nil : (park, gate, arrived) }
        log.append("\(step) click \(click.id)\(click.isDraft ? " draft" : "") w\(window) c\(card) park \(park)")
        let (source, key) = (source, keys[card])
        let task = Task {
            if click.isDraft {
                _ = try? await source.openAsDraft(key, revision: revision, shownAccountID: nil)
            } else {
                _ = try? await source.approve(key, revision: revision, shownAccountID: nil)
            }
            arrived.increment()
        }
        _ = await arrived.wait(atLeast: 1)
        connectors.arm.update { $0 = nil }
        await check(click, since: before)
        // Parked or over: an open gate tells nobody anything when the click is over.
        waiting.append(Waiting(click: click, gate: gate, task: task))
    }

    private func answer(_ index: Int) async {
        let next = waiting.remove(at: index)
        log.append("\(step) answer \(next.click.id)")
        let before = await look(next.click.card)
        // A card that is not as the click saw it is in its way.
        if before.cards[next.click.card]?.revision != next.click.revision { owed[next.click.id] = nil }
        connectors.holds.update { $0 = roll(5) != 0 }
        next.gate.open()
        await next.task.value
        await check(next.click, since: before)
    }

    private func endCountdowns() async {
        noteStuck()
        let before = connectors.sent.get().count
        clock.advance(by: .seconds(6))
        await source.settleTimers()
        await settle()
        book(before, to: nil)
    }

    // MARK: Decisions

    /// A change that answers at once: pressed, then written or refused.
    private func change(_ card: Int, _ run: (ActionKey) async throws -> Void) async {
        guard !isTrashed else { return }
        decide(card)
        do {
            try await run(keys[card])
            changedCard(card)
        } catch {}
        expectNoCountdown(card, "a decision")
    }

    /// A change pressed and left waiting for the app: the decision is made now, the write comes later or never.
    private func pressChange() async {
        let card = waiting.isEmpty || roll(3) == 0 ? roll(Self.cards) : waiting[roll(waiting.count)].click.card
        guard !isTrashed else { return }
        let which = roll(3)
        log.append("\(step) change \(which) pressed c\(card), waits")
        decide(card)
        let (gate, arrived) = (Latch(), CountLatch())
        connectors.arm.update { $0 = (1, gate, arrived) }
        let (source, key, text) = (source, keys[card], roll(4) == 0 ? claim : "Other \(step)")
        let task = Task {
            var isWritten = true
            do {
                switch which {
                case 0: try await source.edit(key, field: subject, value: .text(text))
                case 1: try await source.chooseAccount(key, "gone")
                default: try await source.confirmNeededFile(key)
                }
            } catch { isWritten = false }
            arrived.increment()
            return isWritten
        }
        _ = await arrived.wait(atLeast: 1)
        connectors.arm.update { $0 = nil }
        pending.append(PendingChange(card: card, gate: gate, task: task))
    }

    private func finishChange(_ index: Int) async {
        let next = pending.remove(at: index)
        log.append("\(step) the waiting change of c\(next.card) goes on")
        next.gate.open()
        if await next.task.value { changedCard(next.card) }
    }

    // MARK: The sequence

    private func setBroken(_ broken: Bool) throws {
        log.append("\(step) writes \(broken ? "fail" : "work again")")
        isBroken = broken
        try store.write {
            try $0.execute(
                sql: broken
                    ? """
                    CREATE TRIGGER broken BEFORE UPDATE ON meeting_action
                    BEGIN SELECT RAISE(ABORT, 'synthetic'); END
                    """ : "DROP TRIGGER broken")
        }
        if broken { owed = [:] }
    }

    private func restoreMeeting() async {
        log.append("\(step) meeting restored")
        decideAll()
        do {
            if roll(2) == 0 {
                _ = try await launch.notes.restore([note])
            } else {
                _ = try await launch.notes.restoreBatch(deletedAt: origin)
            }
            isTrashed = false
        } catch {}
    }

    private func trashMeeting() async {
        guard !isTrashed else { return }
        log.append("\(step) meeting to Recently deleted")
        decideAll()
        do {
            if roll(2) == 0 {
                _ = try await launch.notes.trash(note)
            } else {
                _ = try await launch.notes.trashAll(at: origin)
            }
            isTrashed = true
        } catch {}
    }

    /// The move to Recently deleted, or the permanent delete, fails: a decision about every card all the same.
    private func failToRemoveMeeting() async throws {
        guard !isTrashed else { return }
        let permanent = roll(2) == 0
        log.append("\(step) \(permanent ? "delete" : "trash") of the meeting FAILS")
        let event = permanent ? "BEFORE DELETE" : "BEFORE UPDATE OF deleted_at"
        try store.write {
            try $0.execute(
                sql: "CREATE TRIGGER stays \(event) ON meeting BEGIN SELECT RAISE(ABORT, 'synthetic'); END")
        }
        decideAll()
        do {
            if permanent { try await launch.notes.delete(note) } else { _ = try await launch.notes.trash(note) }
            fail("the meeting went although its row could not be written")
        } catch {}
        try store.write { try $0.execute(sql: "DROP TRIGGER stays") }
    }

    private func undo(_ card: Int) async {
        log.append("\(step) undo c\(card)")
        guard !isTrashed else { return }
        let was = state(card)
        decide(card)
        try? await source.undo(keys[card])
        if was == .done, state(card) != .done { changedCard(card) }
        expectNoCountdown(card, "Undo")
    }

    private func dismiss(_ card: Int) async {
        log.append("\(step) dismiss c\(card)")
        await change(card) { try await self.source.dismiss($0) }
    }

    /// There and back: the card ends as it was.
    private func editThereAndBack(_ card: Int) async {
        log.append("\(step) edit and undo the edit c\(card)")
        await change(card) {
            try await self.source.edit($0, field: subject, value: .text("Other"))
            try await self.source.edit($0, field: subject, value: .text("Offer"))
        }
    }

    /// The other two answers of the user: to "Who will do it?" and to a reported withdrawal. The card is made to ask
    /// for as long as the answer takes.
    private func answerAQuestion(_ card: Int) async {
        guard !isTrashed, !isBroken, !isHolding(card) else { return }
        func set(_ sql: String) {
            try? store.write { try $0.execute(sql: sql + " WHERE uuid = ?", arguments: [self.keys[card].id]) }
        }
        if roll(2) == 0 {
            log.append("\(step) choose the owner c\(card)")
            set("UPDATE meeting_action SET speaker_role = 'unsure'")
            await change(card) { try await self.source.chooseOwner($0, "self") }
            set("UPDATE meeting_action SET speaker_role = 'other', chosen_owner = NULL")
        } else {
            log.append("\(step) confirm a reported withdrawal c\(card)")
            set("UPDATE meeting_action SET flags_json = json_set(flags_json, '$.withdrawalReported', json('true'))")
            await change(card) { try await self.source.confirmReportedWithdrawal($0) }
            set("UPDATE meeting_action SET flags_json = json_set(flags_json, '$.withdrawalReported', json('false'))")
        }
    }

    /// A decision about a card somebody waits on, while nothing can be written: it must hold all the same.
    private func decideWhileNothingCanBeWritten() async throws {
        guard !isBroken, !isTrashed, !waiting.isEmpty else { return }
        let card = waiting[roll(waiting.count)].click.card
        try setBroken(true)
        switch roll(3) {
        case 0: await undo(card)
        case 1: await dismiss(card)
        default: await editThereAndBack(card)
        }
        try setBroken(false)
    }

    private func turnOn() async {
        log.append("\(step) plugin on")
        await source.start()
        isOn = true
    }

    /// The plugin goes off; a call that is out is waited for until the shutdown gives up.
    private func shutDown() async {
        let isOut = out.values.contains { $0.launch == launches.count - 1 && $0.stall.arrived.count > 0 }
        let (source, sleeps) = (source, clock.sleepCalls)
        let off = Task { await source.shutDown() }
        if isOut {
            await clock.waitForSleepCalls(sleeps + 1)
            clock.advance(by: .seconds(5))
        }
        await off.value
    }

    /// Lets a call that is out answer.
    private func answerCall(_ card: Int) async {
        guard let call = out.removeValue(forKey: card) else { return }
        log.append("\(step) the call of c\(card) answers")
        connectors.stalls.update { $0[card] = nil }
        call.stall.gate.open()
        if call.launch == launches.count - 1 {
            await settle()
        } else {
            await launches[call.launch].source.settleCalls(except: Set(keys.map(\.id)).subtracting([keys[card].id]))
        }
        changedCard(card)
    }

    private func holdBackACall() {
        let card = pick([.ready])
        // A card still `running` because its end could not be written has no next call to hold back.
        guard out[card] == nil, state(card) != .running else { return }
        log.append("\(step) the next call of c\(card) stays out")
        let stall = Stall()
        connectors.stalls.update { $0[card] = stall }
        out[card] = (launches.count - 1, stall)
    }

    /// The app shuts down and is launched again.
    private func relaunch() async {
        log.append("\(step) shut down and launched again")
        while !pending.isEmpty { await finishChange(0) }
        // A stall nobody took yet belongs to the next call of the next launch.
        out = out.filter { $0.value.stall.arrived.count > 0 }
        connectors.stalls.update { $0 = [:] }
        await shutDown()
        // Sometimes the app was killed while a call was out: the launch finds that card `running`.
        let card = pick([.ready])
        if roll(3) == 0, !isTrashed, !isBroken, state(card) == .ready {
            try? store.write {
                try $0.execute(
                    sql: "UPDATE meeting_action SET state = 'running', started_at = decided_at WHERE uuid = ?",
                    arguments: [self.keys[card].id])
            }
            unanswered.insert(card)
        }
        // What a launch does with the database before anyone has it.
        ActionsRecovery.run(store: store, logger: rig.harness.context.logger)
        if !isBroken { stuck = [] }
        launches.append(makeLaunch())
        isQuitting = false
        isOn = true
        stopAll()
    }

    private func event() async throws {
        if isQuitting, roll(4) == 0 { return await relaunch() }
        if isBroken, roll(4) == 0 { return try setBroken(false) }
        if isTrashed, roll(3) == 0 { return await restoreMeeting() }
        if !isOn, roll(3) == 0 { return await turnOn() }
        let card = roll(Self.cards)
        switch roll(60) {
        case 0...12: await makeClick()
        case 13...20:
            if !waiting.isEmpty { await answer(roll(waiting.count)) }
        case 21...25:
            log.append("\(step) countdowns end")
            await endCountdowns()
        case 26...28: await undo(pick([.holding, .done]))
        case 29: await dismiss(card)
        case 30:
            let card = pick([.dismissed])
            log.append("\(step) restore c\(card)")
            await change(card) { try await self.source.restore($0) }
        case 31: await editThereAndBack(card)
        case 32:
            let text = roll(3) == 0 ? claim : "Offer"
            log.append("\(step) write '\(text)' c\(card)")
            await change(card) { try await self.source.edit($0, field: subject, value: .text(text)) }
        case 33:
            log.append("\(step) confirm the file")
            await change(Self.fileCard) { try await self.source.confirmNeededFile($0) }
        case 34: await trashMeeting()
        case 35:
            if !isBroken { try setBroken(true) }
        case 36:
            log.append("\(step) sleep")
            stopAll()
            await source.willSleep().value
        case 37:
            // A sleep nothing announced: the countdowns run out long after their end.
            log.append("\(step) unannounced sleep")
            for card in (0..<Self.cards).filter({ isHolding($0) }) { decide(card) }
            drift.update { $0 += 60 }
            await endCountdowns()
        case 38:
            if roll(2) == 0 {
                guard isOn else { return }
                log.append("\(step) plugin off")
                stopAll()
                await shutDown()
                isOn = false
            } else if !isQuitting {
                log.append("\(step) quit")
                stopAll()
                source.prepareForQuit()
                isQuitting = true
            }
        case 39: await answerAQuestion(card)
        case 40, 41: try await decideWhileNothingCanBeWritten()
        case 42: connectors.failsNext.update { $0 = true }
        case 43: connectors.endsUnknownNext.update { $0 = true }
        case 44...46: await pressChange()
        case 47...49:
            if !pending.isEmpty { await finishChange(roll(pending.count)) }
        case 50: try await failToRemoveMeeting()
        case 51, 52: holdBackACall()
        case 56...59:
            let card = pick([.unknownOutcome])
            log.append("\(step) the mail of c\(card) is not in Sent")
            await change(card) {
                _ = try await self.source.confirmNotSent($0)
                self.unanswered.remove(card)
            }
        default:
            if let card = out.keys.sorted().first(where: { out[$0]?.stall.arrived.count ?? 0 > 0 }) {
                await answerCall(card)
            }
        }
    }

    func run(steps: Int) async throws {
        for _ in 0..<steps where violation == nil {
            step += 1
            try await event()
        }
        // Everything works again and every answer arrives.
        step += 1
        if isBroken { try store.write { try $0.execute(sql: "DROP TRIGGER broken") } }
        if isQuitting { await relaunch() }
        if !isOn { await source.start() }
        while !pending.isEmpty { await finishChange(0) }
        while !waiting.isEmpty, violation == nil {
            await answer(roll(waiting.count))
            await endCountdowns()
        }
        for card in out.keys.sorted() { await answerCall(card) }
        await endCountdowns()
        await source.shutDown()
        if let lost = owed.values.min(by: { $0.id < $1.id }) {
            fail("click \(lost.id) on card \(lost.card) had nothing in its way and sent nothing")
        }
    }
}

/// The rule of LIN-59 over random orders of what meets on a card: clicks from two windows, slow answers of the app,
/// changes that wait for the app themselves, countdowns, Undo, Dismiss and Restore, Recently deleted and a delete that
/// fails, the other answers of the user, writes that fail, calls that stay out, sleep, the plugin going off, the app
/// quitting or being killed. (i) Every call and every draft has a click newer than the last decision about its card and
/// than the last stop, on the card as that click saw it, and no click sends twice. (ii) A card that asks sends nothing.
/// (iii) A click with nothing in its way ends in a call or a draft. (iv) No decision leaves its card counting down.
/// Manual time, no real waiting; a failure names the seed, which replays the sequence: `LINTEL_CLICK_SEED`. A longer
/// run: `LINTEL_CLICK_SEEDS`.
@MainActor @Suite struct ActionClickRandomTests {
    /// In both states of `ActionFileReady`: off, the file card asks until the user answers; on, it stands ready.
    @Test(arguments: [false, true])
    func everySendHasAClickNewerThanTheLastDecision(readiesFileMail: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        let count = environment["LINTEL_CLICK_SEEDS"].flatMap(UInt64.init) ?? 40
        let seeds = environment["LINTEL_CLICK_SEED"].flatMap(UInt64.init).map { $0...$0 } ?? 0...(count - 1)
        let rig = try ActionsRig(settings: ProviderFixtures.chosen)
        var sends = 0
        var kept = 0
        for seed in seeds {
            let sequence = try await ClickSequence(rig: rig, seed: seed, readiesFileMail: readiesFileMail)
            try await sequence.run(steps: 60)
            sends += sequence.sends
            kept += sequence.kept
            if let violation = sequence.violation {
                Issue.record("seed \(seed), \(violation)\n\(sequence.log.suffix(40).joined(separator: "\n"))")
                return
            }
        }
        // Not vacuous: cards did leave, many of them from clicks that had to.
        if environment["LINTEL_CLICK_SEED"] == nil {
            #expect(sends > seeds.count && kept > seeds.count / 2, "\(sends) sends, \(kept) of them owed")
        }
    }
}
