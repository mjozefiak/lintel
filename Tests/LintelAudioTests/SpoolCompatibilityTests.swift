import CryptoKit
import Foundation
import LintelPersistence
import Synchronization
import Testing

@testable import LintelAudio

/// Proves two-way compatibility of the encrypted spool format across the move from `MeetingsPlugin` into
/// `LintelAudio`:
/// 1. Baseline fixtures written by the pre-move `MeetingsPlugin` `SpoolWriter` are readable by `LintelAudio`.
/// 2. Fresh files written by `LintelAudio.SpoolWriter` are readable by a frozen copy of the pre-move reader
///    (`LegacySpoolReader`), comparing recovered samples and end states (not bytes, because each file uses a
///    fresh random salt).
/// 3. Damaged frames, cut ends and symbolic links behave identically and safely.
@Suite struct SpoolCompatibilityTests {
    private static let masterKeyBytes = Data(repeating: 0x2A, count: 32)
    private static let completeMeeting = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private static let interruptedMeeting = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    private static let completeSampleCount = SpoolFormat.samplesPerFrame + 250
    private static let interruptedSampleCount = SpoolFormat.samplesPerFrame

    private static var repoRoot: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func fixtureURL(_ name: String) -> URL {
        repoRoot.appending(path: "Tests/MeetingsPluginTests/Fixtures/spool/\(name).spool")
    }

    private static func inventedSamples(_ count: Int, offset: Int = 0) -> [Int16] {
        (0..<count).map { Int16(truncatingIfNeeded: (($0 + offset) &* 13) &+ 42) }
    }

    private func keys(_ byte: UInt8 = 0x2A) throws -> MasterKeys {
        try #require(MasterKeys(master: Data(repeating: byte, count: 32)))
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "lintel-audio-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func readAll(_ reader: SpoolReader) throws -> [Int16] {
        var all: [Int16] = []
        while let chunk = try reader.nextSamples() { all += chunk }
        return all
    }

    // MARK: Old fixtures -> new LintelAudio reader

    @Test func newReaderReadsCompleteFixtureWrittenByOldCode() throws {
        let url = Self.fixtureURL("complete-mic")
        let reader = try SpoolReader(
            file: url, meeting: Self.completeMeeting, track: .mic, keys: try keys(), requireCleanEnd: true)
        #expect(try readAll(reader) == Self.inventedSamples(Self.completeSampleCount))
        #expect(reader.endState == .complete)
    }

    @Test func newReaderReadsInterruptedFixtureWrittenByOldCode() throws {
        let url = Self.fixtureURL("interrupted-mic")
        let reader = try SpoolReader(
            file: url, meeting: Self.interruptedMeeting, track: .mic, keys: try keys())
        #expect(try readAll(reader) == Self.inventedSamples(Self.interruptedSampleCount))
        #expect(reader.endState == .missingEndMarker)

        let strict = try SpoolReader(
            file: url, meeting: Self.interruptedMeeting, track: .mic, keys: try keys(), requireCleanEnd: true)
        #expect(try strict.nextSamples()?.count == Self.interruptedSampleCount)
        #expect(throws: SpoolError.endedEarly(.missingEndMarker)) { _ = try strict.nextSamples() }
    }

    // MARK: New LintelAudio writer -> frozen copy of old reader

    @Test(arguments: SpoolTrack.allCases)
    func legacyReaderReadsCompleteFileWrittenByLintelAudio(track: SpoolTrack) throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let storage = SpoolStorage(pluginDirectory: temp)
        let master = try keys()
        let meeting = UUID()
        let audio = Self.inventedSamples(SpoolFormat.samplesPerFrame * 2 + 123, offset: track == .mic ? 0 : 7)

        let writer = try SpoolWriter.create(
            in: storage, meeting: meeting, track: track, keys: master, freeSpace: { _ in .max })
        try writer.append(audio)
        try writer.close()

        // Path and track name are frozen.
        let expectedPath = temp.appending(path: "Spool/\(meeting.uuidString.lowercased())/\(track.rawValue).spool")
        #expect(writer.url.standardizedFileURL == expectedPath.standardizedFileURL)

        let newReader = try SpoolReader(
            file: writer.url, meeting: meeting, track: track, keys: master, requireCleanEnd: true)
        let newSamples = try readAll(newReader)
        let legacy = try LegacySpoolReader.readAll(
            file: writer.url, meeting: meeting, trackRawValue: track.rawValue, trackByte: track.headerByte,
            master: master)

        #expect(newSamples == audio)
        #expect(legacy.samples == audio)
        #expect(newReader.endState == .complete)
        #expect(legacy.endState == .complete)
    }

    @Test func legacyReaderReadsInterruptedAndEmptyFilesWrittenByLintelAudio() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let storage = SpoolStorage(pluginDirectory: temp)
        let master = try keys()

        // Interrupted (not closed): 1 complete frame, missing end marker.
        let interruptedID = UUID()
        let audio = Self.inventedSamples(SpoolFormat.samplesPerFrame + 500)
        let interruptedURL: URL
        do {
            let writer = try SpoolWriter.create(
                in: storage, meeting: interruptedID, track: .mic, keys: master, freeSpace: { _ in .max })
            try writer.append(audio)
            interruptedURL = writer.url
        }
        let legacyInterrupted = try LegacySpoolReader.readAll(
            file: interruptedURL, meeting: interruptedID, trackRawValue: "mic", trackByte: 0, master: master)
        #expect(legacyInterrupted.samples == Array(audio.prefix(SpoolFormat.samplesPerFrame)))
        #expect(legacyInterrupted.endState == .missingEndMarker)

        // Empty clean file.
        let emptyID = UUID()
        let emptyWriter = try SpoolWriter.create(
            in: storage, meeting: emptyID, track: .system, keys: master, freeSpace: { _ in .max })
        try emptyWriter.close()
        let legacyEmpty = try LegacySpoolReader.readAll(
            file: emptyWriter.url, meeting: emptyID, trackRawValue: "system", trackByte: 1, master: master)
        #expect(legacyEmpty.samples.isEmpty)
        #expect(legacyEmpty.endState == .complete)
    }

    @Test func identicalAudioUsesFreshSaltAndStillMatchesSamplesAcrossReaders() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let storage = SpoolStorage(pluginDirectory: temp)
        let master = try keys()
        let meeting = UUID()
        let audio = Self.inventedSamples(1000)

        let first = try SpoolWriter.create(
            in: storage, meeting: meeting, track: .mic, keys: master, freeSpace: { _ in .max })
        try first.append(audio)
        try first.close()
        let firstBytes = try Data(contentsOf: first.url)

        try FileManager.default.removeItem(at: first.url)
        let second = try SpoolWriter.create(
            in: storage, meeting: meeting, track: .mic, keys: master, freeSpace: { _ in .max })
        try second.append(audio)
        try second.close()
        let secondBytes = try Data(contentsOf: second.url)

        #expect(firstBytes[SpoolFormat.saltRange] != secondBytes[SpoolFormat.saltRange])
        #expect(firstBytes != secondBytes)

        let legacy = try LegacySpoolReader.readAll(
            file: second.url, meeting: meeting, trackRawValue: "mic", trackByte: 0, master: master)
        #expect(legacy.samples == audio)
        #expect(legacy.endState == .complete)
    }

    // MARK: Damaged frame, cut end, symlink

    @Test func damagedFrameIsRejectedByBothNewAndLegacyReaders() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let copy = temp.appending(path: "damaged.spool")
        var data = try Data(contentsOf: Self.fixtureURL("complete-mic"))
        data[SpoolFormat.headerLength + SpoolFormat.frameHeaderLength + 10] ^= 0x40
        try data.write(to: copy)

        let master = try keys()
        let newReader = try SpoolReader(file: copy, meeting: Self.completeMeeting, track: .mic, keys: master)
        #expect(throws: SpoolError.authenticationFailed(frameIndex: 0)) { _ = try readAll(newReader) }
        #expect(throws: LegacySpoolReader.Failure.authenticationFailed(0)) {
            _ = try LegacySpoolReader.readAll(
                file: copy, meeting: Self.completeMeeting, trackRawValue: "mic", trackByte: 0, master: master)
        }

        // Invalid flag bit -> corruptFrame.
        var badFlags = try Data(contentsOf: Self.fixtureURL("complete-mic"))
        badFlags[SpoolFormat.headerLength + 4] |= 0x02
        try badFlags.write(to: copy)
        let corruptReader = try SpoolReader(file: copy, meeting: Self.completeMeeting, track: .mic, keys: master)
        #expect(throws: SpoolError.corruptFrame(index: 0)) { _ = try readAll(corruptReader) }
        #expect(throws: LegacySpoolReader.Failure.corruptFrame(0)) {
            _ = try LegacySpoolReader.readAll(
                file: copy, meeting: Self.completeMeeting, trackRawValue: "mic", trackByte: 0, master: master)
        }
    }

    @Test func cutEndRecoversCompleteFramesAndReportsTruncatedMidFrame() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let copy = temp.appending(path: "cut.spool")
        let original = try Data(contentsOf: Self.fixtureURL("complete-mic"))
        // Cut inside frame 1 (the final 250-sample frame) so frame 0 survives cleanly.
        try original.dropLast(12).write(to: copy)

        let master = try keys()
        let expected = Self.inventedSamples(SpoolFormat.samplesPerFrame)

        let newReader = try SpoolReader(file: copy, meeting: Self.completeMeeting, track: .mic, keys: master)
        #expect(try readAll(newReader) == expected)
        #expect(newReader.endState == .truncatedMidFrame)

        let strict = try SpoolReader(
            file: copy, meeting: Self.completeMeeting, track: .mic, keys: master, requireCleanEnd: true)
        #expect(try strict.nextSamples() == expected)
        #expect(throws: SpoolError.endedEarly(.truncatedMidFrame)) { _ = try strict.nextSamples() }

        let legacy = try LegacySpoolReader.readAll(
            file: copy, meeting: Self.completeMeeting, trackRawValue: "mic", trackByte: 0, master: master)
        #expect(legacy.samples == expected)
        #expect(legacy.endState == .truncatedMidFrame)
    }

    @Test func symlinksAreRefusedForFilesFoldersAndMaintenance() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let storage = SpoolStorage(pluginDirectory: temp)
        let master = try keys()
        let meeting = UUID()

        // Symlink at spool file path.
        let targetFile = temp.appending(path: "secret.txt")
        try Data("untouched".utf8).write(to: targetFile)
        try storage.prepare(meeting: meeting)
        let fileLink = storage.file(for: meeting, track: .mic)
        try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: targetFile)

        #expect(throws: SpoolError.alreadyExists) {
            _ = try SpoolWriter.create(
                in: storage, meeting: meeting, track: .mic, keys: master, freeSpace: { _ in .max })
        }
        #expect(throws: SpoolError.ioFailure(errno: ELOOP)) {
            _ = try SpoolReader(file: fileLink, meeting: meeting, track: .mic, keys: master)
        }
        #expect(try Data(contentsOf: targetFile) == Data("untouched".utf8))

        // Symlink in place of the recording folder.
        let linkedMeeting = UUID()
        let outsideDir = temp.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outsideDir.appending(path: "file"))
        let dirLink = storage.directory(for: linkedMeeting)
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: outsideDir)

        #expect(throws: SpoolError.ioFailure(errno: ELOOP)) {
            _ = try SpoolWriter.create(
                in: storage, meeting: linkedMeeting, track: .mic, keys: master, freeSpace: { _ in .max })
        }
        #expect(storage.removeSpools(forMeetings: [linkedMeeting.uuidString]).isEmpty)
        #expect(try Data(contentsOf: outsideDir.appending(path: "file")) == Data("keep".utf8))
    }

    @Test func perFrameSyncRunsAfterHeaderEachFullFrameAndFinalFrame() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let storage = SpoolStorage(pluginDirectory: temp)
        let master = try keys()
        let meeting = UUID()
        let syncs = Mutex(0)
        let countingSync: SpoolWriter.SyncFunction = { descriptor in
            syncs.withLock { $0 += 1 }
            return SpoolWriter.systemSync(descriptor)
        }

        let writer = try SpoolWriter.create(
            in: storage, meeting: meeting, track: .mic, keys: master, freeSpace: { _ in .max }, sync: countingSync)
        #expect(syncs.withLock { $0 } == 1)

        try writer.append(Self.inventedSamples(SpoolFormat.samplesPerFrame * 2 + 100))
        #expect(syncs.withLock { $0 } == 3)

        try writer.close()
        #expect(syncs.withLock { $0 } == 4)

        // A failing frame sync poisons the writer so later writes and close fail.
        let failAtSecondSync = Mutex(0)
        let failingSync: SpoolWriter.SyncFunction = { descriptor in
            let count = failAtSecondSync.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 2 {
                errno = EIO
                return false
            }
            return SpoolWriter.systemSync(descriptor)
        }
        let broken = try SpoolWriter.create(
            in: storage, meeting: UUID(), track: .mic, keys: master, freeSpace: { _ in .max }, sync: failingSync)
        #expect(throws: SpoolError.ioFailure(errno: EIO)) {
            try broken.append(Self.inventedSamples(SpoolFormat.samplesPerFrame))
        }
        #expect(throws: SpoolError.writerFailed) { try broken.append([1]) }
        #expect(throws: SpoolError.writerFailed) { try broken.close() }
    }

    @Test func aDeferredRunOfFramesIsSyncedOnceAtItsEnd() throws {
        let temp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: temp) }
        let storage = SpoolStorage(pluginDirectory: temp)
        let master = try keys()
        let meeting = UUID()
        let syncs = Mutex(0)
        let failing = Mutex(false)
        let sync: SpoolWriter.SyncFunction = { descriptor in
            syncs.withLock { $0 += 1 }
            if failing.withLock({ $0 }) {
                errno = EIO
                return false
            }
            return SpoolWriter.systemSync(descriptor)
        }
        let frame = SpoolFormat.samplesPerFrame
        let writer = try SpoolWriter.create(
            in: storage, meeting: meeting, track: .mic, keys: master, freeSpace: { _ in .max }, sync: sync)
        try writer.append(Self.inventedSamples(frame))
        #expect(syncs.withLock { $0 } == 2)

        writer.deferSync()
        try writer.append(Self.inventedSamples(frame * 5))
        #expect(syncs.withLock { $0 } == 2)
        try writer.syncDeferred()
        #expect(syncs.withLock { $0 } == 3)
        // Back to one sync a frame.
        try writer.append(Self.inventedSamples(frame))
        #expect(syncs.withLock { $0 } == 4)

        writer.deferSync()
        try writer.append(Self.inventedSamples(frame))
        failing.withLock { $0 = true }
        #expect(throws: SpoolError.ioFailure(errno: EIO)) { try writer.syncDeferred() }
        #expect(throws: SpoolError.writerFailed) { try writer.append([1]) }
    }
}

/// Frozen copy of the pre-move `MeetingsPlugin` `SpoolReader` + `SpoolFormat` logic (commit `29f62cb9`).
/// Uses zero `LintelAudio` types so any accidental format, path, or key-derivation drift fails the test.
private enum LegacySpoolReader {
    enum EndState: Equatable {
        case complete
        case missingEndMarker
        case truncatedMidFrame
    }

    enum Failure: Error, Equatable {
        case ioFailure(Int32)
        case notASpoolFile
        case unsupportedVersion(UInt16)
        case headerMismatch
        case corruptFrame(UInt64)
        case authenticationFailed(UInt64)
        case trailingData
    }

    private static let magic = Data("PNCSPOOL".utf8)
    private static let version: UInt16 = 1
    private static let headerLength = 44
    private static let uuidRange = 12..<28
    private static let saltRange = 28..<44
    private static let frameHeaderLength = 5
    private static let tagLength = 16
    private static let maxFrameBytes = 2 * 16_000 * MemoryLayout<Int16>.size
    private static let finalFlag: UInt8 = 1

    static func readAll(
        file url: URL, meeting: UUID, trackRawValue: String, trackByte: UInt8, master: MasterKeys
    ) throws -> (samples: [Int16], endState: EndState) {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { throw Failure.ioFailure(errno) }
        defer { Darwin.close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Failure.ioFailure(errno) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.notASpoolFile }
        _ = fcntl(descriptor, F_SETFL, 0)

        let header = try read(headerLength, from: descriptor)
        guard header.count == headerLength, header.prefix(8) == magic else { throw Failure.notASpoolFile }
        let fileVersion = UInt16(header[8]) << 8 | UInt16(header[9])
        guard fileVersion == version else { throw Failure.unsupportedVersion(fileVersion) }
        let uuidBytes = withUnsafeBytes(of: meeting.uuid) { Data($0) }
        guard header[10] == trackByte, header[uuidRange] == uuidBytes else { throw Failure.headerMismatch }

        let salt = Data(header[saltRange])
        let hex = salt.map { String(format: "%02x", $0) }.joined()
        let key = master.derived(info: "spool/\(meeting.uuidString.lowercased())/\(trackRawValue)/\(hex)")

        var samples: [Int16] = []
        var frame: UInt64 = 0
        while true {
            let head = try read(frameHeaderLength, from: descriptor)
            if head.isEmpty { return (samples, .missingEndMarker) }
            guard head.count == frameHeaderLength else { return (samples, .truncatedMidFrame) }

            let length = head.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let flags = head[4]
            guard length <= UInt32(maxFrameBytes), length % 2 == 0, flags & ~finalFlag == 0 else {
                throw Failure.corruptFrame(frame)
            }

            let body = try read(Int(length) + tagLength, from: descriptor)
            guard body.count == Int(length) + tagLength else { return (samples, .truncatedMidFrame) }

            let plain: Data
            do {
                var nonceBytes = Data(count: 4)
                withUnsafeBytes(of: frame.bigEndian) { nonceBytes.append(contentsOf: $0) }
                let box = try AES.GCM.SealedBox(
                    nonce: AES.GCM.Nonce(data: nonceBytes),
                    ciphertext: body.prefix(Int(length)),
                    tag: body.suffix(tagLength))
                var aad = header
                withUnsafeBytes(of: frame.bigEndian) { aad.append(contentsOf: $0) }
                withUnsafeBytes(of: length.bigEndian) { aad.append(contentsOf: $0) }
                aad.append(flags)
                plain = try AES.GCM.open(box, using: key, authenticating: aad)
            } catch {
                throw Failure.authenticationFailed(frame)
            }

            samples.append(
                contentsOf: plain.withUnsafeBytes { raw in
                    (0..<plain.count / 2).map {
                        Int16(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self))
                    }
                })
            frame += 1

            if flags & finalFlag != 0 {
                guard try read(1, from: descriptor).isEmpty else { throw Failure.trailingData }
                return (samples, .complete)
            }
        }
    }

    private static func read(_ count: Int, from descriptor: Int32) throws -> Data {
        var data = Data(count: count)
        var total = 0
        try data.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            while total < count {
                let got = Darwin.read(descriptor, base + total, count - total)
                if got < 0 {
                    if errno == EINTR { continue }
                    throw Failure.ioFailure(errno)
                }
                if got == 0 { break }
                total += got
            }
        }
        return data.prefix(total)
    }
}
