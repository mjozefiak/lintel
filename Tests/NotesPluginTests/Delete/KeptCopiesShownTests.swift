import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import NotesPlugin

/// A kept copy shows as "Recording removed" as soon as its source can say the recording is gone, and the open list
/// follows by itself. All data is synthetic.
@MainActor
@Suite(.finishesRigs, .timeLimit(.minutes(5))) struct KeptCopiesShownTests {
    private static let key = NoteKey(pluginID: "meetings", id: "m1")
    /// The recording of `NewNoteDocument.overlay` starts 1000 ms after 1970.
    private static let startedMs: Int64 = 1_000

    @MainActor private final class Rig {
        let harness: NotesHarness
        let clock = TestClock()
        let passes = LintelTestSupport.CountLatch()
        let owner = TrashingNoteSource(ScriptedNoteSource("meetings"))
        let sourceSet = TrashChangeBroadcaster()
        let store: NotesStore
        let plugin: NotesPlugin
        private let active: ActiveFlag

        init(active isActive: Bool) throws {
            harness = try NotesHarness()
            store = try harness.openStore()
            let owner = owner
            let sourceSet = sourceSet
            let flag = ActiveFlag(isActive)
            active = flag
            plugin = NotesPlugin(
                context: makeContext(
                    storage: harness.directory, settings: harness.settingsStore, keychain: harness.keychain,
                    noteSources: { flag.value ? [owner] : [] }, noteSourcesChanged: { sourceSet.makeStream() },
                    clock: clock))
            plugin.trashSweepPassFinished = { [passes] in passes.increment() }
        }

        /// What the shell does when the owner's plugin was switched on or off.
        func setActive(_ value: Bool) {
            active.value = value
            sourceSet.signal()
        }

        /// A meeting with the user's own words: a kept copy.
        func editedCopy() throws {
            try store.insertDocument(.overlay("m1", body: "my words", author: "human"))
        }

        func start() async throws {
            try await plugin.activate()
            await passes.wait(atLeast: 1)
        }

        func finish() async {
            await plugin.deactivate()
            clock.finish()
        }
    }

    private func isDetached(_ r: Rig) throws -> Bool { try !r.store.detachedOverlays().isEmpty }

    @Test func aRecordingGoneBeforeItsSourceIsReadyIsDetachedAsSoonAsTheSourceIs() async throws {
        let r = try Rig(active: false)
        try r.editedCopy()
        r.owner.inner.existing = []
        try await r.start()
        #expect(try !isDetached(r))

        r.setActive(true)
        await r.passes.wait(atLeast: 2)

        #expect(try isDetached(r))
        await r.finish()
    }

    @Test func aSourceThatSaysItChangedDetachesTheGoneRecordingAtOnce() async throws {
        let r = try Rig(active: true)
        try r.editedCopy()
        try await r.start()
        await r.owner.inner.waitForChangeStream(1)

        r.owner.inner.existing = []  // Clear History with the box unticked
        r.owner.inner.signalChange()
        await r.passes.wait(atLeast: 2)

        #expect(try isDetached(r))
        await r.finish()
    }

    @Test func theOpenListShowsWhatASweepDetachedOrDeletedByItself() async throws {
        let r = try Rig(active: true)
        try r.editedCopy()
        r.owner.inner.items = [
            NoteSummary(
                id: Self.key, kind: .meeting, title: "m1", startedAt: Date(timeIntervalSince1970: 1), state: .ready)
        ]
        try await r.start()
        await r.clock.waitForSleepers(1)  // the 10-minute timer
        let model = r.plugin.workspace
        let view = Task { await model.run() }
        await waitForObserved("the live note") { model.rows.map(\.id) == [.live(Self.key)] }

        // Gone without a word from the source: only the sweep on the timer can find out, and only it can tell.
        r.owner.inner.items = []
        r.owner.inner.existing = []
        r.clock.advance(by: SourceReconciler.sweepInterval)
        await waitForObserved("the copy of a removed recording") {
            model.rows.map(\.id) == [.detached(Self.key, startedAtMs: Self.startedMs)]
        }
        #expect(model.total == 1)
        #expect(model.rows.first?.badge == .recordingRemoved)

        // "Also delete kept copies": the rows go with no source saying anything.
        #expect(await r.plugin.deleteKeptNoteCopies(ofOwner: "meetings", ownerErased: false))
        await waitForObserved("an empty list") { model.rows.isEmpty && model.total == 0 }

        view.cancel()
        await view.value
        await r.finish()
    }

    @Test func aSourceThatIsOffLockedOrSilentDetachesAndDeletesNothing() async throws {
        let r = try Rig(active: true)
        try r.editedCopy()
        try r.store.insertDocument(.overlay("m2"))  // nothing of the user's: a detach would delete it
        try await r.start()
        await r.clock.waitForSleepers(1)
        await r.owner.inner.waitForChangeStream(1)
        r.owner.inner.existing = []

        r.setActive(false)
        await r.passes.wait(atLeast: 2)

        r.owner.inner.existsBehavior = .throwsError
        r.setActive(true)
        await r.passes.wait(atLeast: 3)
        #expect(try !isDetached(r))

        r.owner.inner.existsBehavior = .hangs
        let asked = r.owner.inner.existsCalls.count
        r.sourceSet.signal()
        await r.owner.inner.waitForExistsStarts(asked + 1)
        await r.clock.waitForSleepers(2)  // the timer and the source's deadline
        r.clock.advance(by: SourceFanOut.defaultBudget)
        await r.passes.wait(atLeast: 4)
        #expect(try !isDetached(r))
        #expect(try r.store.liveOverlayKeys().count == 2)

        // The same rig does detach once the source answers.
        r.owner.inner.existsBehavior = .answers
        r.sourceSet.signal()
        await r.passes.wait(atLeast: 5)
        #expect(try isDetached(r))
        #expect(try r.store.liveOverlayKeys().isEmpty)
        await r.finish()
    }

    @Test func aSweepAfterASourceChangeNeverEmptiesRecentlyDeleted() async throws {
        let r = try Rig(active: true)
        try r.store.insertDocument(.manual("a"))
        try r.store.trashManualNotes([NoteKey(pluginID: "notes", id: "a")], at: Date().addingTimeInterval(-40 * 86_400))
        try await r.start()
        await r.clock.waitForSleepers(1)
        await r.owner.inner.waitForChangeStream(1)

        for pass in 2...3 {
            r.owner.inner.signalChange()
            await r.passes.wait(atLeast: pass)
        }
        #expect(try r.store.manualNoteCounts() == (live: 0, trashed: 1))

        r.clock.advance(by: SourceReconciler.sweepInterval)  // the timer purges, as before
        await r.passes.wait(atLeast: 4)
        #expect(try r.store.manualNoteCounts() == (live: 0, trashed: 0))
        await r.finish()
    }

    @Test func manyChangesDuringASweepLeaveOneSweepWaiting() async throws {
        let r = try Rig(active: true)
        try r.editedCopy()
        let requests = LintelTestSupport.CountLatch()
        r.plugin.trashSweepRequested = { requests.increment() }
        try await r.start()
        await r.owner.inner.waitForChangeStream(1)
        #expect(r.owner.inner.existsCalls.count == 1)

        let gate = Gate()
        gate.hold()
        r.owner.inner.existsGate = gate
        r.owner.inner.signalChange()
        await gate.held.wait(atLeast: 1)
        for change in 2...6 {
            r.owner.inner.signalChange()
            await requests.wait(atLeast: change)
        }
        #expect(r.owner.inner.existsCalls.count == 2)  // none started beside the running one

        gate.release()
        await r.passes.wait(atLeast: 3)
        r.clock.advance(by: SourceReconciler.sweepInterval)
        await r.passes.wait(atLeast: 4)
        #expect(r.owner.inner.existsCalls.count == 4)  // held, one waiting, then the timer's
        await r.finish()
    }

    @Test func aNoteDeletedInNotesDoesNotComeBackAsACopyWhenASweepRunsInBetween() async throws {
        let r = try ReconRig()
        let layer = r.rig.layer("notes", id: "notes", version: "n1")
        r.publish([layer])
        try await r.editedOverlay(layer, text: "my own words")
        let source = r.source
        let reconciler = r.reconciler
        let key = r.key
        // The owner has deleted the recording and says so before Notes has removed its own rows.
        r.box.sources = [
            DeletingSource(inner: source) {
                source.existing = []
                await reconciler.sweep()
            }
        ]

        try await NoteDeleter(library: r.library, store: r.store, registry: r.registry).delete(.live(key))

        #expect(try r.store.detachedOverlays().isEmpty)
        #expect(try r.store.liveDocuments(key: key).isEmpty)
        #expect(!r.registry.isDeleting(key))
    }

    @Test(arguments: [true, false])
    func aDeleteThatFailsOrIsCancelledIsNotHeldBackFromTheNextSweep(cancelled: Bool) async throws {
        let r = try ReconRig()
        let layer = r.rig.layer("notes", id: "notes", version: "n1")
        r.publish([layer])
        try await r.editedOverlay(layer, text: "my own words")
        r.box.sources = [
            DeletingSource(inner: r.source) {
                if cancelled { throw CancellationError() }
                throw ScriptedError()
            }
        ]
        let deleter = NoteDeleter(library: r.library, store: r.store, registry: r.registry)

        await #expect(throws: NoteDeleter.Failure.sourceFailed) { try await deleter.delete(.live(r.key)) }

        #expect(!r.registry.isDeleting(r.key))
        r.source.existing = []  // the owner lost the recording after all
        await r.reconciler.sweep()
        #expect(try r.store.detachedOverlays().count == 1)
    }
}

/// Whether the owner's plugin is active, as `PluginContext.noteSources` sees it.
private final class ActiveFlag: Sendable {
    private let state: Mutex<Bool>
    init(_ value: Bool) { state = Mutex(value) }
    var value: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// A source whose delete lets something else run before it answers.
private struct DeletingSource: NoteSource {
    let inner: ScriptedNoteSource
    let afterDelete: @Sendable () async throws -> Void

    var pluginID: PluginID { inner.pluginID }
    func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
        try await inner.list(matching: matching, after: after, limit: limit)
    }
    func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { try await inner.exists(keys) }
    func content(for key: NoteKey) async throws -> NoteContent? { try await inner.content(for: key) }
    func delete(_ key: NoteKey) async throws {
        try await inner.delete(key)
        try await afterDelete()
    }
    func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
    func makeChanges() -> AsyncStream<Void> { inner.makeChanges() }
}
