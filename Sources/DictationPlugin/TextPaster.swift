import CoreGraphics
import Foundation
import LintelKit
import os

/// Puts dictated text into the app in front: through the pasteboard and a synthetic Command-V, like the
/// clipboard history does (spec: `TextPaster`).
///
/// - The text is written with the transient marker, so the clipboard history does not record it, and stays on
///   this Mac (no Universal Clipboard). What is put back keeps the options it had.
/// - The previous contents come back one second later, but only when that is safe: pasteboard access is
///   allowed, nothing on it is marked concealed/transient (a password manager's copy is left alone, since
///   writing again would stop its automatic clearing) unless Lintel wrote it itself, it was read completely,
///   and nobody copied anything since the paste. What comes back keeps the markers and write options it had.
/// - Without Accessibility, under Secure Event Input, when the target is gone or is Lintel itself, the text
///   is only copied and nothing is restored.
@MainActor
final class TextPaster {
    enum Outcome: Equatable, Sendable {
        case pasted
        case copied(CopyReason)
        /// `mayPaste` said no: nothing was pasted and the pasteboard was not touched.
        case withheld
    }

    enum CopyReason: Equatable, Sendable {
        case noAccessibility
        case secureEventInput
        case targetGone
        /// Lintel is in front (Settings, the "Try it" box): the text goes to the pasteboard only.
        case ownApp
    }

    /// How long the previous contents wait before they are put back.
    static let restoreDelay: Duration = .seconds(1)
    /// How long to wait for the shortcut's modifier keys to be released before pasting anyway.
    static let modifierTimeout: Duration = .milliseconds(500)
    private static let modifierPoll: Duration = .milliseconds(20)

    private let pasteboard: any PasteboardClient
    private let events: any EventPoster
    private let workspace: any WorkspaceClient
    private let permissions: any PermissionsReader
    private let clock: any Clock<Duration>
    private let restoresClipboard: () -> Bool
    private let ownBundleID: String?
    private let modifiersHeld: () -> Bool
    private let logger: Logger

    /// What a restore puts back.
    private struct Previous {
        let items: [PasteboardItem]
        let options: PasteboardWriteOptions
    }

    /// What the restore that is still waiting will put back, and the change count of the paste it waits on. Kept
    /// only until that restore is over.
    private var waiting: (after: Int, previous: Previous)?

    /// The scheduled restore of the last paste, for tests to wait on.
    private(set) var pendingRestore: Task<Void, Never>?
    /// True from the paste that scheduled a restore until that restore has written or been skipped. The
    /// controller reports it as `.processing`, so an update does not quit Lintel between the paste and the
    /// restore and leave the dictated text on the clipboard.
    private(set) var isRestorePending = false
    /// Counts scheduled restores, so only the latest one clears `isRestorePending`.
    private var restoreGeneration = 0

    init(
        pasteboard: any PasteboardClient,
        events: any EventPoster,
        workspace: any WorkspaceClient,
        permissions: any PermissionsReader,
        clock: any Clock<Duration>,
        restoresClipboard: @escaping () -> Bool,
        ownBundleID: String? = Bundle.main.bundleIdentifier,
        modifiersHeld: @escaping () -> Bool = TextPaster.systemModifiersHeld,
        logger: Logger
    ) {
        self.pasteboard = pasteboard
        self.events = events
        self.workspace = workspace
        self.permissions = permissions
        self.clock = clock
        self.restoresClipboard = restoresClipboard
        self.ownBundleID = ownBundleID
        self.modifiersHeld = modifiersHeld
        self.logger = logger
    }

    nonisolated static func systemModifiersHeld() -> Bool {
        let flags = CGEventSource.flagsState(.hidSystemState)
        return !flags.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand]).isEmpty
    }

    /// The app in front now.
    var frontmostApplication: RunningApplication? { workspace.frontmostApplication }

    /// The running app with this process identifier.
    func runningApplication(processIdentifier: pid_t) -> RunningApplication? {
        workspace.runningApplication(processIdentifier: processIdentifier)
    }

    /// Writes `text` to the pasteboard and pastes it into the app in front now.
    @discardableResult
    func paste(_ text: String) async -> Outcome {
        await paste(text, into: workspace.frontmostApplication)
    }

    /// Writes `text` to the pasteboard and pastes it into `target`, which has to be in front when Command-V goes
    /// out; otherwise the text is only copied. `mayPaste` is asked after the wait for the shortcut's keys, with
    /// nothing awaited between it and Command-V: when it says no, the result is `.withheld` and the pasteboard has not
    /// been touched.
    @discardableResult
    func paste(
        _ text: String, into target: RunningApplication?, mayPaste: @MainActor () -> Bool = { true }
    ) async -> Outcome {
        if let reason = copyOnlyReason(target: target) {
            copy(text)
            return .copied(reason)
        }
        guard let target else {
            copy(text)
            return .copied(.targetGone)
        }

        await waitForModifiers()
        guard mayPaste() else { return .withheld }
        let snapshot = restoresClipboard() ? previousContents() : nil
        let written = copy(text)
        guard workspace.runningApplication(processIdentifier: target.processIdentifier) != nil,
            workspace.frontmostApplicationPID == target.processIdentifier
        else {
            return .copied(.targetGone)
        }
        do {
            try events.postPaste()
        } catch .secureEventInput {
            return .copied(.secureEventInput)
        } catch {
            // `.notPermitted`, or nothing else the poster can throw.
            return .copied(.noAccessibility)
        }
        if let snapshot {
            scheduleRestore(snapshot, expecting: written)
        }
        return .pasted
    }

    /// Puts `text` on the pasteboard for the user to paste, as every paste first does: this Mac only, marked
    /// transient, and nothing is put back. Returns the new change count.
    @discardableResult
    func copy(_ text: String) -> Int {
        pasteboard.write([Self.item(for: text)], options: [.currentHostOnly])
    }

    private func copyOnlyReason(target: RunningApplication?) -> CopyReason? {
        guard permissions.status(of: .accessibility) == .granted else { return .noAccessibility }
        guard let target else { return .targetGone }
        if let ownBundleID, target.bundleIdentifier == ownBundleID { return .ownApp }
        return nil
    }

    private static func item(for text: String) -> PasteboardItem {
        PasteboardItem(representations: [
            PasteboardRepresentation(type: PasteboardRepresentation.plainTextType, data: Data(text.utf8)),
            PasteboardRepresentation(type: PasteboardRepresentation.transientMarkerType, data: Data()),
        ])
    }

    // MARK: Waiting for the shortcut's keys

    private func waitForModifiers() async {
        var waited: Duration = .zero
        while modifiersHeld(), waited < Self.modifierTimeout {
            try? await clock.sleep(for: Self.modifierPoll)
            waited += Self.modifierPoll
        }
    }

    // MARK: Restoring the clipboard

    private func previousContents() -> Previous? {
        // The last paste is still there and its restore has not run: what it will put back is already in hand.
        if let waiting, waiting.after == pasteboard.changeCount { return waiting.previous }
        return readPreviousContents()
    }

    private func readPreviousContents() -> Previous? {
        guard pasteboard.accessBehavior == .alwaysAllow else { return nil }
        let changeCount = pasteboard.changeCount
        // What Lintel wrote itself may carry a marker and is still its to read.
        let own = pasteboard.ownWriteOptions()
        // A password manager's copy, a transient or auto-generated one: do not read it and do not restore it.
        if own == nil {
            guard pasteboard.types().allSatisfy({ !PasteboardRepresentation.markerTypes.contains($0) }) else {
                return nil
            }
        }
        let maximum = 20 << 20
        guard let contents = pasteboard.readContents(maxBytes: maximum, including: { _ in true }) else {
            return nil
        }
        guard !contents.exceedsLimit, contents.changeCount == changeCount, pasteboard.changeCount == changeCount
        else { return nil }
        // `readContents` silently skips a type it cannot read, so compare each item's types with what was read
        // (dynamic types are not readable data and are left out of the comparison).
        let expected = pasteboard.itemTypes().map { Set($0.filter { !$0.hasPrefix("dyn.") }) }
        let read = contents.items.map { Set($0.types.filter { !$0.hasPrefix("dyn.") }) }
        guard !expected.isEmpty, expected == read else { return nil }
        return Previous(items: contents.items, options: own ?? [])
    }

    private func scheduleRestore(_ previous: Previous, expecting written: Int) {
        let pasteboard = pasteboard
        let clock = clock
        let logger = logger
        restoreGeneration &+= 1
        let generation = restoreGeneration
        isRestorePending = true
        waiting = (written, previous)
        pendingRestore = Task { @MainActor [weak self] in
            defer {
                if let self, self.restoreGeneration == generation {
                    self.isRestorePending = false
                    self.waiting = nil
                }
            }
            try? await clock.sleep(for: Self.restoreDelay)
            guard !Task.isCancelled, pasteboard.changeCount == written else {
                logger.info("The pasteboard changed after the paste; not restoring it")
                return
            }
            // The restored write is marked transient too, so the clipboard history does not take it again.
            var restored = previous.items
            if let first = restored.first, !first.types.contains(PasteboardRepresentation.transientMarkerType) {
                restored[0] = PasteboardItem(
                    representations: first.representations + [
                        PasteboardRepresentation(type: PasteboardRepresentation.transientMarkerType, data: Data())
                    ])
            }
            pasteboard.write(restored, options: previous.options)
        }
    }
}
