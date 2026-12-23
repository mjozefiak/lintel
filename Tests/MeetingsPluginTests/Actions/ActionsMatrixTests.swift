import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

private enum MatrixPrevious: String, CaseIterable, Sendable { case none, failed }
private enum MatrixOutcome: String, CaseIterable, Sendable {
    case actions, empty, nothingToAsk, cancelled, answerCut, writerFailed
}
private enum MatrixNotes: String, CaseIterable, Sendable { case same, rewriting, rewritten, trashed }
private enum MatrixWrite: String, CaseIterable, Sendable { case stored, refused }

private struct MatrixPlan: Sendable {
    var outcome: MatrixOutcome
    var gate: LintelTestSupport.Latch
}

private final class MatrixPlans: Sendable {
    let map = Mutex<[Int64: MatrixPlan]>([:])
}

private struct MatrixRow: Sendable, CustomStringConvertible {
    var previous: MatrixPrevious
    var outcome: MatrixOutcome
    var notes: MatrixNotes
    var write: MatrixWrite
    /// What `meeting.actions_status` should say when the settlement is written.
    var status: ActionsStatus
    /// What the board shows.
    var board: ActionDetectionStatus
    /// Why this cell follows from the rules (the table is the spec of the matrix, not code under test).
    var why: String

    var description: String {
        "\(previous.rawValue)/\(outcome.rawValue)/\(notes.rawValue)/\(write.rawValue) (\(why))"
    }
}

private func row(
    _ previous: MatrixPrevious, _ outcome: MatrixOutcome, _ notes: MatrixNotes, _ write: MatrixWrite,
    _ status: ActionsStatus, _ board: ActionDetectionStatus, _ why: String
) -> MatrixRow {
    MatrixRow(
        previous: previous, outcome: outcome, notes: notes, write: write, status: status, board: board, why: why)
}

/// The full matrix of a job that ends after its claim: previous status × detector result × what happened to the
/// notes meanwhile × whether the settlement can be written. Every expected status and board entry is written out
/// below, before any fix, so the table says what each cell should be and the test shows which cells differ:
///
/// - a meeting in Recently deleted goes back to what it had before the job (`claim.previous`);
/// - notes changed or being written again while the job ran make a retry end in `claim.previous` (`failed` stays
///   `failed`, Try Again stays; I12), and a success cannot be stored;
/// - otherwise the result is the normal one: actions `ok`, no actions `empty`, nothing to ask `none` (never
///   `empty`), a cut answer with no actions or a detector error `failed`;
/// - when the settlement itself cannot be written the row stays `running` (the raw column) and the store answers,
///   and the board shows, what the transaction decided.
@MainActor
@Suite struct ActionsMatrixTests {
    private static let refuseWrites = """
        CREATE TRIGGER refuse BEFORE UPDATE OF actions_status ON meeting WHEN OLD.actions_status = 'running'
        BEGIN SELECT RAISE(ABORT, 'no'); END
        """
    private static let dropRefusal = "DROP TRIGGER refuse"

    private static let rows: [MatrixRow] = [
        // MARK: previous none, settlement stored
        row(.none, .actions, .same, .stored, .ok, .ready(count: 1), "the result is stored"),
        row(.none, .actions, .rewriting, .stored, .none, .none, "notes written again: the result is refused"),
        row(.none, .actions, .rewritten, .stored, .none, .none, "notes changed: the result is refused"),
        row(.none, .actions, .trashed, .stored, .none, .none, "trashed: back to what the meeting had"),
        row(.none, .empty, .same, .stored, .empty, .empty, "no actions is a result too"),
        row(.none, .empty, .rewriting, .stored, .none, .none, "notes written again: nothing is stored"),
        row(.none, .empty, .rewritten, .stored, .none, .none, "notes changed: nothing is stored"),
        row(.none, .empty, .trashed, .stored, .none, .none, "trashed: back to what the meeting had"),
        row(.none, .nothingToAsk, .same, .stored, .none, .none, "nothing was asked: none, never empty"),
        row(.none, .nothingToAsk, .rewriting, .stored, .none, .none, "notes written again: back to none"),
        row(.none, .nothingToAsk, .rewritten, .stored, .none, .none, "notes changed: back to none"),
        row(.none, .nothingToAsk, .trashed, .stored, .none, .none, "trashed: back to what the meeting had"),
        row(.none, .cancelled, .same, .stored, .none, .none, "cancelled: back to what the meeting had"),
        row(.none, .cancelled, .rewriting, .stored, .none, .none, "cancelled: back to what the meeting had"),
        row(.none, .cancelled, .rewritten, .stored, .none, .none, "cancelled: back to what the meeting had"),
        row(.none, .cancelled, .trashed, .stored, .none, .none, "cancelled and trashed: back to what it had"),
        row(.none, .answerCut, .same, .stored, .failed, .failed, "a cut answer with no actions is a failure"),
        row(.none, .answerCut, .rewriting, .stored, .none, .none, "notes written again: back to none"),
        row(.none, .answerCut, .rewritten, .stored, .none, .none, "notes changed: back to none"),
        row(.none, .answerCut, .trashed, .stored, .none, .none, "trashed: back to what the meeting had"),
        row(.none, .writerFailed, .same, .stored, .failed, .failed, "a detector error is a failure"),
        row(.none, .writerFailed, .rewriting, .stored, .none, .none, "notes written again: back to none"),
        row(.none, .writerFailed, .rewritten, .stored, .none, .none, "notes changed: back to none"),
        row(.none, .writerFailed, .trashed, .stored, .none, .none, "trashed: back to what the meeting had"),
        // MARK: previous none, settlement refused (the row stays running; the store answers what was decided)
        row(.none, .actions, .same, .refused, .failed, .failed, "actions could not be stored: failure"),
        row(.none, .actions, .rewriting, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .actions, .rewritten, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .actions, .trashed, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .empty, .same, .refused, .failed, .failed, "empty could not be stored: failure"),
        row(.none, .empty, .rewriting, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .empty, .rewritten, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .empty, .trashed, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .nothingToAsk, .same, .refused, .none, .none, "none cannot be written: store answers none"),
        row(.none, .nothingToAsk, .rewriting, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .nothingToAsk, .rewritten, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .nothingToAsk, .trashed, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .cancelled, .same, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .cancelled, .rewriting, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .cancelled, .rewritten, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .cancelled, .trashed, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .answerCut, .same, .refused, .failed, .failed, "failure cannot be written: store answers failed"),
        row(.none, .answerCut, .rewriting, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .answerCut, .rewritten, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .answerCut, .trashed, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .writerFailed, .same, .refused, .failed, .failed, "failure cannot be written: store answers failed"),
        row(.none, .writerFailed, .rewriting, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .writerFailed, .rewritten, .refused, .none, .none, "back to none, also when unwritable"),
        row(.none, .writerFailed, .trashed, .refused, .none, .none, "back to none, also when unwritable"),

        // MARK: previous failed (a retry), settlement stored
        row(.failed, .actions, .same, .stored, .ok, .ready(count: 1), "the retry's result is stored"),
        row(.failed, .actions, .rewriting, .stored, .failed, .failed, "notes written again: ends failed"),
        row(.failed, .actions, .rewritten, .stored, .failed, .failed, "notes changed: ends failed"),
        row(.failed, .actions, .trashed, .stored, .failed, .failed, "trashed: back to failed"),
        row(.failed, .empty, .same, .stored, .empty, .empty, "no actions is a result too"),
        row(.failed, .empty, .rewriting, .stored, .failed, .failed, "notes written again: ends failed"),
        row(.failed, .empty, .rewritten, .stored, .failed, .failed, "notes changed: ends failed"),
        row(.failed, .empty, .trashed, .stored, .failed, .failed, "trashed: back to failed"),
        row(.failed, .nothingToAsk, .same, .stored, .none, .none, "nothing was asked: none, never empty"),
        row(.failed, .nothingToAsk, .rewriting, .stored, .failed, .failed, "notes written again: Try Again stays"),
        row(.failed, .nothingToAsk, .rewritten, .stored, .failed, .failed, "notes changed: Try Again stays"),
        row(.failed, .nothingToAsk, .trashed, .stored, .failed, .failed, "trashed: back to failed"),
        row(.failed, .cancelled, .same, .stored, .failed, .failed, "cancelled: back to what it had (failed)"),
        row(.failed, .cancelled, .rewriting, .stored, .failed, .failed, "cancelled: back to failed"),
        row(.failed, .cancelled, .rewritten, .stored, .failed, .failed, "cancelled: back to failed"),
        row(.failed, .cancelled, .trashed, .stored, .failed, .failed, "cancelled and trashed: back to failed"),
        row(.failed, .answerCut, .same, .stored, .failed, .failed, "a cut answer with no actions is a failure"),
        row(.failed, .answerCut, .rewriting, .stored, .failed, .failed, "notes written again: ends failed"),
        row(.failed, .answerCut, .rewritten, .stored, .failed, .failed, "notes changed: ends failed"),
        row(.failed, .answerCut, .trashed, .stored, .failed, .failed, "trashed: back to failed"),
        row(.failed, .writerFailed, .same, .stored, .failed, .failed, "a detector error is a failure"),
        row(.failed, .writerFailed, .rewriting, .stored, .failed, .failed, "notes written again: ends failed"),
        row(.failed, .writerFailed, .rewritten, .stored, .failed, .failed, "notes changed: ends failed"),
        row(.failed, .writerFailed, .trashed, .stored, .failed, .failed, "trashed: back to failed"),
        // MARK: previous failed, settlement refused (the row stays running; the store answers what was decided)
        row(.failed, .actions, .same, .refused, .failed, .failed, "actions could not be stored: failure"),
        row(.failed, .actions, .rewriting, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .actions, .rewritten, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .actions, .trashed, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .empty, .same, .refused, .failed, .failed, "empty could not be stored: failure"),
        row(.failed, .empty, .rewriting, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .empty, .rewritten, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .empty, .trashed, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .nothingToAsk, .same, .refused, .none, .none, "none cannot be written: store answers none"),
        row(.failed, .nothingToAsk, .rewriting, .refused, .failed, .failed, "Try Again stays, also when unwritable"),
        row(.failed, .nothingToAsk, .rewritten, .refused, .failed, .failed, "Try Again stays, also when unwritable"),
        row(.failed, .nothingToAsk, .trashed, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .cancelled, .same, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .cancelled, .rewriting, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .cancelled, .rewritten, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .cancelled, .trashed, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .answerCut, .same, .refused, .failed, .failed, "failure cannot be written: store answers failed"),
        row(.failed, .answerCut, .rewriting, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .answerCut, .rewritten, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .answerCut, .trashed, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(
            .failed, .writerFailed, .same, .refused, .failed, .failed, "failure cannot be written: store answers failed"
        ),
        row(.failed, .writerFailed, .rewriting, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .writerFailed, .rewritten, .refused, .failed, .failed, "back to failed, also when unwritable"),
        row(.failed, .writerFailed, .trashed, .refused, .failed, .failed, "back to failed, also when unwritable"),
    ]

    @Test func everyCellLeavesTheExpectedRowAndBoard() async throws {
        let plans = MatrixPlans()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            guard let plan = plans.map.withLock({ $0[material.document.id] }) else { throw .writerFailed }
            let opened: Bool = await plan.gate.wait()
            if !opened { throw ActionsDetectionFailure.cancelled }
            return switch plan.outcome {
            case .actions: ActionsFixtureSet.detection(for: material)
            case .empty: ActionsDetection(actions: [], promptVersion: ActionsPrompt.version)
            case .answerCut:
                ActionsDetection(
                    actions: [], promptVersion: ActionsPrompt.version, isPartial: true)
            case .nothingToAsk: throw ActionsDetectionFailure.nothingToAsk
            case .cancelled: throw ActionsDetectionFailure.cancelled
            case .writerFailed: throw ActionsDetectionFailure.writerFailed
            }
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        defer { rig.library.close() }
        #expect(Self.rows.count == 96, "2 previous × 6 outcomes × 4 note states × 2 write states")
        for cell in Self.rows {
            try await run(cell, in: rig, plans: plans, detector: detector)
        }
    }

    private func run(
        _ cell: MatrixRow, in rig: ActionsRig, plans: MatrixPlans, detector: FakeDetector
    ) async throws {
        let id = try await rig.meeting()
        let uuid = try rig.uuid(id)
        if cell.previous == .failed {
            _ = try rig.store.beginDetection(id)
            try rig.store.settleDetection(id, as: .failed)
            #expect(try rig.status(id) == .failed, "\(cell): the meeting did not start failed")
        }
        plans.map.withLock { $0[id] = MatrixPlan(outcome: cell.outcome, gate: LintelTestSupport.Latch()) }
        let gate = plans.map.withLock { $0[id]!.gate }
        if cell.write == .refused {
            try rig.store.write { try $0.execute(sql: Self.refuseWrites) }
        }
        let calls = detector.started.count
        switch cell.previous {
        case .failed:
            let accepted = await rig.service.retry(id)
            #expect(accepted, "\(cell): the prepared retry was refused")
            if !accepted {
                if cell.write == .refused { try rig.store.write { try $0.execute(sql: Self.dropRefusal) } }
                return
            }
        case .none:
            rig.notesStored(id)
        }
        await detector.started.wait(atLeast: calls + 1)
        switch cell.notes {
        case .same: break
        case .rewriting:
            _ = try rig.store.beginNotes(id)
        case .rewritten:
            _ = try rig.store.beginNotes(id)
            _ = try rig.store.finishNotes(
                id, markdown: "Notes regenerated \(id)", status: .ok, promptVersion: "1", model: nil,
                provider: "claude-code", providerModel: "claude-sonnet-5-5", droppedCount: 0,
                generatedAt: Date(timeIntervalSince1970: 1_800_000_000 + Double(id)))
        case .trashed:
            _ = try rig.store.trash(uuid: uuid, at: Date(timeIntervalSince1970: 1_800_000_001))
        }
        gate.open()
        await rig.settle()
        await detector.ended.wait(atLeast: calls + 1)
        if cell.write == .refused { try rig.store.write { try $0.execute(sql: Self.dropRefusal) } }

        let recorded = try rig.store.actionsStatus(of: id)
        let answered = try rig.store.detectionState(id)?.status
        let board = rig.service.board.status(of: uuid)
        let actions = try rig.store.read {
            try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting_action WHERE meeting_id = ?", arguments: [id]) ?? 0
        }
        // A settlement that cannot be written leaves the row `running`; the store answers what the transaction
        // decided and the board shows that.
        #expect(
            recorded == (cell.write == .refused ? .running : cell.status),
            "\(cell): the row says \(String(describing: recorded))")
        #expect(answered == cell.status, "\(cell): the store answers \(String(describing: answered))")
        #expect(board == cell.board, "\(cell): the board shows \(board)")
        #expect(actions == (cell.status == .ok ? 1 : 0), "\(cell): \(actions) actions stored")
    }
}
