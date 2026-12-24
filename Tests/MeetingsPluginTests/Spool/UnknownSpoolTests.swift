import Foundation
import Testing

@testable import LintelAudio
@testable import MeetingsPlugin

/// Audio folders no meeting owns, on a real `MeetingsLibrary`: kept aside, encrypted as they were, for thirty
/// days, and back when the row is back. All data is synthetic.
@MainActor
@Suite struct UnknownSpoolTests {
    private let now = RecoveryRig.now
    private let day = RecoveryRig.day

    private var long: Date { now.addingTimeInterval(-3 * day) }

    /// A folder with audio and no row, last written at `written`.
    private func orphan(_ rig: RecoveryRig, written: Date? = nil) throws -> UUID {
        let uuid = UUID()
        try folder(rig, uuid, written: written ?? long)
        return uuid
    }

    private func folder(_ rig: RecoveryRig, _ uuid: UUID, written: Date) throws {
        try rig.spool.prepare(meeting: uuid)
        try Data("sealed".utf8).write(to: rig.spool.file(for: uuid, track: .mic))
        try rig.age(uuid, to: written)
    }

    private func setAsideRoot(_ rig: RecoveryRig) -> URL {
        rig.pluginDirectory.appending(path: "SetAside", directoryHint: .isDirectory)
    }

    /// The folders set aside for `uuid` that still hold their audio.
    private func setAside(_ rig: RecoveryRig, _ uuid: UUID) -> [String] {
        let root = setAsideRoot(rig)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { name in
            name.hasPrefix(SpoolStorage.name(of: uuid))
                && (try? Data(contentsOf: root.appending(path: name).appending(path: "mic.spool")))
                    == Data("sealed".utf8)
        }
    }

    private func pass(_ library: MeetingsLibrary) async { _ = await library.applyRetention() }

    private func opened(_ rig: RecoveryRig) -> MeetingsLibrary {
        let library = rig.library()
        library.open()
        return library
    }

    private func row(_ library: MeetingsLibrary, _ uuid: UUID, _ status: MeetingStatus) throws -> Int64 {
        try #require(library.store).insertMeeting(
            uuid: SpoolStorage.name(of: uuid), startedAt: RecoveryRig.started, speechModelID: "m", status: status)
    }

    // MARK: Setting aside

    @Test func anAbandonedOldFolderIsSetAsideAndAFreshOneStays() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let fresh = try orphan(rig, written: now.addingTimeInterval(-60))
        let library = opened(rig)

        await pass(library)

        #expect(!rig.spoolExists(old))
        #expect(setAside(rig, old).count == 1)
        #expect(rig.spoolExists(fresh))
        #expect(setAside(rig, fresh).isEmpty)
        let mode = try FileManager.default.attributesOfItem(atPath: setAsideRoot(rig).path)[.posixPermissions]
        #expect((mode as? NSNumber)?.intValue == 0o700)
        let moved = setAsideRoot(rig).appending(path: try #require(setAside(rig, old).first))
        #expect(try moved.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func theRetentionJobSweepsOnItsOwnAfterTheLibraryOpens() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let library = rig.library(retention: true)
        library.open()

        #expect(await pollUntil { !setAside(rig, old).isEmpty })
        library.close()
    }

    /// The folders are listed before the rows are read: a meeting that starts in between is not looked at.
    @Test func aFolderMadeBetweenTheListingAndTheRowsIsNotTouched() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let library = opened(rig)
        let started = UUID()
        let spool = rig.spool
        let written = long
        library.retention.orphans?.knownMeetingUUIDs = { store in
            let rows = try store.allMeetingUUIDs()
            // Old by every file date, so only the order protects it.
            let directory = try spool.prepare(meeting: started)
            let inside = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            for path in inside.map({ directory.appending(path: $0).path }) + [directory.path] {
                try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: path)
            }
            return rows
        }

        await pass(library)

        #expect(setAside(rig, old).count == 1)
        #expect(rig.spoolExists(started))
    }

    @Test func aRecordingOfASecondCopyIsNeverTouched() async throws {
        let rig = try RecoveryRig()
        let first = opened(rig)
        let second = opened(rig)
        let recording = UUID()
        // Its row protects it, also when nothing was written for a long time (paused, or a long silence).
        _ = try row(second, recording, .recording)
        try folder(rig, recording, written: long)

        await pass(first)

        #expect(rig.spoolExists(recording))
        #expect(setAside(rig, recording).isEmpty)
    }

    @Test func meetingsWithARowStayWhateverTheirState() async throws {
        let rig = try RecoveryRig()
        let library = opened(rig)
        let kept = UUID()
        let interrupted = UUID()
        let trashed = UUID()
        let store = try #require(library.store)
        try store.setAudioState(try row(library, kept, .ready), state: .kept)
        _ = try row(library, interrupted, .incomplete)
        _ = try row(library, trashed, .incomplete)
        _ = try store.trash(uuid: SpoolStorage.name(of: trashed), at: now)
        for uuid in [kept, interrupted, trashed] { try folder(rig, uuid, written: long) }

        await pass(library)

        for uuid in [kept, interrupted, trashed] {
            #expect(rig.spoolExists(uuid))
            #expect(setAside(rig, uuid).isEmpty)
        }
    }

    @Test func aNewEmptyDatabaseDeletesNoRecording() async throws {
        let rig = try RecoveryRig()
        let meetings = [UUID(), UUID()]
        var library = opened(rig)
        for uuid in meetings {
            _ = try row(library, uuid, .ready)
            try folder(rig, uuid, written: long)
        }
        library.close()
        try FileManager.default.removeItem(at: rig.pluginDirectory.appending(path: MeetingsStore.fileName))

        library = opened(rig)
        await pass(library)

        #expect(try #require(library.store).meetingCount() == 0)
        for uuid in meetings { #expect(setAside(rig, uuid).count == 1) }
    }

    @Test func anOlderCopyOfTheDatabaseSetsNewRecordingsAsideAndTheNewerOneBringsThemBack() async throws {
        let rig = try RecoveryRig()
        let database = rig.pluginDirectory.appending(path: MeetingsStore.fileName)
        let older = rig.harness.directory.url.appending(path: "older.sqlite")
        let newer = rig.harness.directory.url.appending(path: "newer.sqlite")
        opened(rig).close()
        try FileManager.default.copyItem(at: database, to: older)
        var library = opened(rig)
        let meeting = UUID()
        // Interrupted, so its audio is what it can still be finished from.
        _ = try row(library, meeting, .incomplete)
        try folder(rig, meeting, written: long)
        library.close()
        try FileManager.default.copyItem(at: database, to: newer)
        try FileManager.default.removeItem(at: database)
        try FileManager.default.copyItem(at: older, to: database)

        library = opened(rig)
        await pass(library)
        #expect(setAside(rig, meeting).count == 1)
        library.close()

        try FileManager.default.removeItem(at: database)
        try FileManager.default.copyItem(at: newer, to: database)
        library = opened(rig)
        await pass(library)

        #expect(rig.spoolExists(meeting))
        #expect(setAside(rig, meeting).isEmpty)
        #expect(try Data(contentsOf: rig.spool.file(for: meeting, track: .mic)) == Data("sealed".utf8))
    }

    /// Recovery reads the folders at open: what was set aside is back before it judges the meeting.
    @Test func aFolderComesBackBeforeRecoveryLooksForIt() async throws {
        let rig = try RecoveryRig()
        let meeting = try orphan(rig)
        let first = opened(rig)
        await pass(first)
        #expect(setAside(rig, meeting).count == 1)
        // The newer database is back, with the meeting as it was when it was copied.
        let id = try row(first, meeting, .recording)
        first.close()

        let second = opened(rig)

        #expect(rig.spoolExists(meeting))
        #expect(setAside(rig, meeting).isEmpty)
        #expect(try #require(second.store).audioState(of: id) == .spool)
    }

    @Test func aDatabaseThatCannotBeReadMovesNothing() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let library = opened(rig)
        try #require(library.store).write { db in try db.execute(sql: "ALTER TABLE meeting RENAME TO gone") }

        await pass(library)

        #expect(rig.spoolExists(old))
        #expect(setAside(rig, old).isEmpty)
    }

    @Test func symbolicLinksAreNeitherMovedNorFollowed() async throws {
        let rig = try RecoveryRig()
        let manager = FileManager.default
        let elsewhere = rig.harness.directory.url.appending(path: "elsewhere", directoryHint: .isDirectory)
        try manager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let old = try orphan(rig)
        let linked = UUID()
        try manager.createSymbolicLink(at: rig.spool.directory(for: linked), withDestinationURL: elsewhere)
        try manager.createSymbolicLink(at: setAsideRoot(rig), withDestinationURL: elsewhere)
        let library = opened(rig)

        await pass(library)

        #expect(rig.spoolExists(old))
        #expect((try? manager.destinationOfSymbolicLink(atPath: rig.spool.directory(for: linked).path)) != nil)
        #expect(try manager.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    @Test func twoPassesAtOnceLoseNothing() async throws {
        let rig = try RecoveryRig()
        let old = (0..<20).map { _ in UUID() }
        for uuid in old { try folder(rig, uuid, written: long) }
        let library = opened(rig)

        async let first: Void = pass(library)
        async let second: Void = pass(library)
        _ = await (first, second)

        for uuid in old {
            #expect(!rig.spoolExists(uuid))
            #expect(setAside(rig, uuid).count == 1)
        }
    }

    // MARK: Thirty days

    /// A pass every day from `first` to `last` days after `now`.
    private func live(_ rig: RecoveryRig, _ library: MeetingsLibrary, from first: Int, to last: Int) async {
        for count in first...last {
            rig.clock.set(now.addingTimeInterval(Double(count) * day))
            await pass(library)
        }
    }

    @Test func aFolderSetAsideGoesAfterThirtyDays() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let library = opened(rig)
        await pass(library)

        await live(rig, library, from: 1, to: 29)
        #expect(setAside(rig, old).count == 1)

        await live(rig, library, from: 30, to: 30)
        #expect(setAside(rig, old).isEmpty)
        #expect(!rig.spoolExists(old))
    }

    @Test func oneWrongReadingOfTheClockDeletesNothing() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let library = opened(rig)
        await pass(library)

        for moment in [400 * day, -400 * day, 3_600] {
            rig.clock.set(now.addingTimeInterval(moment))
            await pass(library)
            #expect(setAside(rig, old).count == 1, "\(moment)")
        }
    }

    @Test func aWrongClockWhenTheFolderWasSetAsideDeletesNothingAtOnce() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig, written: now.addingTimeInterval(-900 * day))
        rig.clock.set(now.addingTimeInterval(-400 * day))
        let library = opened(rig)
        await pass(library)
        #expect(setAside(rig, old).count == 1)

        await live(rig, library, from: 0, to: 2)

        #expect(setAside(rig, old).count == 1)
    }

    @Test func aFolderWhoseDateCannotBeReadStays() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let manager = FileManager.default
        try manager.createDirectory(at: setAsideRoot(rig), withIntermediateDirectories: true)
        try manager.moveItem(
            at: rig.spool.directory(for: old),
            to: setAsideRoot(rig).appending(path: SpoolStorage.name(of: old) + "~soon"))
        let library = opened(rig)

        await live(rig, library, from: 0, to: 40)

        #expect(setAside(rig, old).count == 1)
    }

    // MARK: Coming back

    /// Sets one folder aside and then lets the meeting it belongs to be known again.
    private func comeBack(_ rig: RecoveryRig, _ status: MeetingStatus) async throws -> (MeetingsLibrary, UUID) {
        let meeting = try orphan(rig)
        let library = opened(rig)
        await pass(library)
        #expect(setAside(rig, meeting).count == 1)
        _ = try row(library, meeting, status)
        return (library, meeting)
    }

    /// The folder is in `Spool` again with its audio, and the meeting can still be finished from it.
    private func expectBack(_ rig: RecoveryRig, _ library: MeetingsLibrary, _ meeting: UUID) throws {
        #expect(rig.spoolExists(meeting))
        #expect(setAside(rig, meeting).isEmpty)
        #expect((try? Data(contentsOf: rig.spool.file(for: meeting, track: .mic))) == Data("sealed".utf8))
        let states = try #require(library.store).incompleteSpoolUUIDs()
        #expect(states == [SpoolStorage.name(of: meeting)])
    }

    @Test(arguments: [MeetingStatus.incomplete, .failed])
    func audioBackInAPassAfterAWeekStartsItsWeekAgain(status: MeetingStatus) async throws {
        let rig = try RecoveryRig()
        let (library, meeting) = try await comeBack(rig, status)

        rig.clock.set(now.addingTimeInterval(10 * day))
        await pass(library)
        try expectBack(rig, library, meeting)

        // Then the usual week of an interrupted meeting's audio, counted from its return.
        rig.clock.set(now.addingTimeInterval(16 * day))
        await pass(library)
        #expect(rig.spoolExists(meeting))
        rig.clock.set(now.addingTimeInterval(18 * day))
        await pass(library)
        #expect(!rig.spoolExists(meeting))
    }

    @Test(arguments: [MeetingStatus.incomplete, .failed])
    func audioBackAtOpenAfterAWeekSurvivesTheFirstPass(status: MeetingStatus) async throws {
        let rig = try RecoveryRig()
        let (first, meeting) = try await comeBack(rig, status)
        first.close()
        rig.clock.set(now.addingTimeInterval(10 * day))

        let second = opened(rig)
        await pass(second)

        try expectBack(rig, second, meeting)
    }

    @Test func audioWhoseDateCannotBeSetStaysAsideUntilItCan() async throws {
        let rig = try RecoveryRig()
        let (library, meeting) = try await comeBack(rig, .incomplete)
        let stamp = try #require(library.retention.orphans).aside.stamp
        library.retention.orphans?.aside.stamp = { _, _ in throw CocoaError(.fileWriteNoPermission) }

        for days in [10.0, 60] {
            rig.clock.set(now.addingTimeInterval(days * day))
            await pass(library)
            #expect(setAside(rig, meeting).count == 1, "\(days)")
        }

        library.retention.orphans?.aside.stamp = stamp
        await pass(library)
        try expectBack(rig, library, meeting)
    }

    // MARK: A return that failed at open

    /// An interrupted meeting whose folder is set aside, and whose first way back fails: recovery finds no audio
    /// and writes it off. `seeded` is the status the newer database has.
    private func writtenOff(_ rig: RecoveryRig, _ seeded: MeetingStatus) async throws -> (
        library: MeetingsLibrary, id: Int64, meeting: UUID, stamp: @Sendable (URL, Date) throws -> Void
    ) {
        let meeting = try orphan(rig)
        let library = opened(rig)
        await pass(library)
        #expect(setAside(rig, meeting).count == 1)
        let id = try row(library, meeting, seeded)
        let stamp = try #require(library.retention.orphans).aside.stamp
        library.retention.orphans?.aside.stamp = { _, _ in throw CocoaError(.fileWriteNoPermission) }
        library.close()
        library.open()
        #expect(setAside(rig, meeting).count == 1)
        return (library, id, meeting, stamp)
    }

    @Test(arguments: [MeetingStatus.recording, .processing])
    func audioBackAfterRecoveryWroteItOffCanBeFinishedFrom(seeded: MeetingStatus) async throws {
        let rig = try RecoveryRig()
        let (library, id, meeting, stamp) = try await writtenOff(rig, seeded)
        let store = try #require(library.store)
        // No segments and no folder: recovery had nothing to build on.
        #expect(try store.status(of: id) == .failed)
        #expect(try store.audioState(of: id) == .deleted)

        library.retention.orphans?.aside.stamp = stamp
        await pass(library)

        try expectBack(rig, library, meeting)
        #expect(try store.status(of: id) == .incomplete)
        #expect(try store.claimForFinishing(id))
        try store.releaseFinishing(id)

        // And the usual rule deletes it after its week.
        rig.clock.set(now.addingTimeInterval(8 * day))
        await pass(library)
        #expect(!rig.spoolExists(meeting))
        #expect(try store.audioState(of: id) == .deleted)
    }

    @Test func anInterruptedMeetingWhoseAudioWasWrittenOffGetsItBackToo() async throws {
        let rig = try RecoveryRig()
        let (library, id, meeting, stamp) = try await writtenOff(rig, .incomplete)
        let store = try #require(library.store)
        try store.setAudioState(id, state: .deleted)

        library.retention.orphans?.aside.stamp = stamp
        await pass(library)

        try expectBack(rig, library, meeting)
        #expect(try store.audioState(of: id) == .spool)
    }

    @Test func audioBackAtTheNextOpenIsAudioAgain() async throws {
        let rig = try RecoveryRig()
        let (library, id, meeting, _) = try await writtenOff(rig, .recording)
        library.close()

        // A new library stamps with the real function.
        let next = opened(rig)

        try expectBack(rig, next, meeting)
        #expect(try #require(next.store).audioState(of: id) == .spool)
        #expect(try #require(next.store).status(of: id) == .incomplete)
    }

    /// Only an interrupted meeting that is not in Recently deleted gets its audio state back.
    @Test(arguments: [
        (MeetingStatus.ready, AudioState.deleted, false), (.ready, .kept, false), (.incomplete, .kept, false),
        (.incomplete, .deleted, true), (.failed, .deleted, true),
    ])
    func otherMeetingsKeepTheirStateWhenAFolderComesBack(
        status: MeetingStatus, audio: AudioState, trashed: Bool
    ) async throws {
        let rig = try RecoveryRig()
        let meeting = try orphan(rig)
        let library = opened(rig)
        await pass(library)
        let id = try row(library, meeting, status)
        let store = try #require(library.store)
        try store.setAudioState(id, state: audio)
        if trashed { _ = try store.trash(uuid: SpoolStorage.name(of: meeting), at: now) }

        await pass(library)

        #expect(setAside(rig, meeting).isEmpty)
        #expect(try store.status(of: id) == status)
        #expect(try store.audioState(of: id) == audio)
    }

    // MARK: A key that is gone

    private func forgetKey(_ rig: RecoveryRig) throws {
        try rig.harness.keychain.deleteGenericPassword(service: "com.lintelapp.meetings", account: "master-key")
    }

    /// A library with one folder set aside, then closed.
    private func leftAside(_ rig: RecoveryRig) async throws -> (MeetingsLibrary, UUID) {
        let old = try orphan(rig)
        let library = opened(rig)
        await pass(library)
        #expect(setAside(rig, old).count == 1)
        library.close()
        return (library, old)
    }

    @Test func aKeyThatIsGoneDeletesWhatWasSetAsideToo() async throws {
        let rig = try RecoveryRig()
        let (library, old) = try await leftAside(rig)
        try forgetKey(rig)

        library.open()

        #expect(library.status == .ready)
        #expect(setAside(rig, old).isEmpty)
    }

    /// The other way the key can be found missing: an open in the background that a `close()` discards.
    @Test func aKeyThatIsGoneDeletesWhatWasSetAsideAlsoWhenTheOpenIsDiscarded() async throws {
        let rig = try RecoveryRig()
        let (_, old) = try await leftAside(rig)
        try forgetKey(rig)
        let library = rig.library()

        // Started and closed without giving the main actor back, so the open cannot finish in between.
        let open = Task.immediate { await library.openInBackground() }
        #expect(library.openLaunches == 1)
        library.close()
        await open.value
        await library.settleOpens()

        // Discarded: the opened state was never applied, so no recovery ran.
        #expect(library.lastRecovery == nil)
        #expect(setAside(rig, old).isEmpty)
    }

    @Test func anyOtherKeychainErrorLeavesWhatWasSetAside() async throws {
        let rig = try RecoveryRig()
        let (library, old) = try await leftAside(rig)
        rig.harness.keychain.failReads(with: .accessDenied)

        library.open()

        #expect(library.status != .ready)
        #expect(setAside(rig, old).count == 1)
    }

    // MARK: A clock that moved

    private func setAsideAt(_ library: MeetingsLibrary) -> Date? { library.setAside.entries().first?.setAsideAt }

    @Test(arguments: [400.0, -400])
    func jumpsThereAndBackTakeNoMoreThanAWeekOff(jump: Double) async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let library = opened(rig)
        await pass(library)

        for hour in 1...6 {
            rig.clock.set(now.addingTimeInterval(jump * day))
            await pass(library)
            rig.clock.set(now.addingTimeInterval(Double(hour) * 3600))
            await pass(library)
        }
        #expect(setAside(rig, old).count == 1)

        await live(rig, library, from: 1, to: 22)
        #expect(setAside(rig, old).count == 1)
        await live(rig, library, from: 23, to: 31)
        #expect(setAside(rig, old).isEmpty)
    }

    @Test(arguments: [(5.0, false), (3_600, false), (86_400, false), (86_401, true)])
    func onlyAMoveBackOfMoreThanADayStartsTheThirtyDaysAgain(back: TimeInterval, again: Bool) async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let library = opened(rig)
        await pass(library)
        await live(rig, library, from: 1, to: 20)

        let moment = now.addingTimeInterval(20 * day - back)
        rig.clock.set(moment)
        await pass(library)

        #expect(setAsideAt(library) == (again ? moment : now))
        await live(rig, library, from: 21, to: 30)
        #expect(setAside(rig, old).count == (again ? 1 : 0))
        if again {
            await live(rig, library, from: 31, to: 50)
            #expect(setAside(rig, old).isEmpty)
        }
    }

    /// Small steps back add up: more than a day before the folder was set aside starts again too.
    @Test func aClockMoreThanADayBeforeTheFolderWasSetAsideStartsAgain() async throws {
        let rig = try RecoveryRig()
        _ = try orphan(rig)
        let library = opened(rig)
        await pass(library)

        for hours in [-23.0, -46] {
            rig.clock.set(now.addingTimeInterval(hours * 3600))
            await pass(library)
        }

        #expect(setAsideAt(library) == now.addingTimeInterval(-46 * 3600))
    }

    // MARK: The user's own deletions

    @Test func clearLibraryDeletesWhatWasSetAside() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let library = opened(rig)
        await pass(library)
        #expect(setAside(rig, old).count == 1)

        let report = try MeetingsPrivacyActions(library: library, spool: rig.spool, changed: {}).clearLibrary()

        #expect(report.failed == 0)
        #expect(setAside(rig, old).isEmpty)
    }

    @Test func eraseDataDeletesWhatWasSetAside() async throws {
        let rig = try RecoveryRig()
        let old = try orphan(rig)
        let library = opened(rig)
        await pass(library)
        #expect(setAside(rig, old).count == 1)

        try await library.eraseAfterOpens()

        #expect(!FileManager.default.fileExists(atPath: setAsideRoot(rig).path))
    }
}
