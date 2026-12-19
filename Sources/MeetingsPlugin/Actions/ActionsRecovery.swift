import Foundation
import os

/// Crash recovery of the post-meeting actions, at every open of the library and before anyone else has the store. A
/// detection left `running` goes back to `none`; nothing starts it again by itself. An action that was held was not
/// sent and waits again; one that was running may have gone through and becomes `unknownOutcome`.
///
/// Nothing here stops the open: on a database a newer Lintel migrated the actions are read-only and stay as they are.
enum ActionsRecovery {
    struct Report: Equatable, Sendable {
        var detections = 0
        var reopened = 0
        var unknown = 0
        /// A newer Lintel migrated the database, or it could not be written: nothing was changed.
        var skipped = false
    }

    @discardableResult
    static func run(store: MeetingsStore, logger: Logger) -> Report {
        var report = Report()
        do {
            report.detections = try store.recoverInterruptedDetection()
            let actions = try store.recoverInterruptedActions()
            (report.reopened, report.unknown) = (actions.reopened, actions.unknown)
            if report != Report() {
                logger.notice(
                    "Actions interrupted: \(report.detections, privacy: .public) detections, \(report.reopened, privacy: .public) held, \(report.unknown, privacy: .public) running"
                )
            }
        } catch MeetingsStoreError.schemaNewer {
            report.skipped = true
            logger.notice("The library is from a newer Lintel: its actions are read-only")
        } catch {
            report.skipped = true
            logger.error("Actions recovery could not write the library")
        }
        return report
    }
}
