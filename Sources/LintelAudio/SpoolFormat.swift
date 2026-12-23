import CryptoKit
import Foundation
import LintelPersistence

/// Which side of the recording a spool file holds. The raw value is the name in `<track>.spool` and in the
/// sub-key `info`.
public enum SpoolTrack: String, Sendable, CaseIterable {
    case mic
    case system

    public var headerByte: UInt8 {
        switch self {
        case .mic: 0
        case .system: 1
        }
    }
}

public enum SpoolError: Error, Equatable, Sendable {
    /// The file already exists. A spool file is created exclusively and never reopened for writing, because
    /// writing again would repeat a (key, nonce) pair.
    case alreadyExists
    case insufficientDiskSpace(available: Int64, required: Int64)
    case writerClosed
    /// An earlier write failed; the file ends in a partial frame and takes no more audio.
    case writerFailed
    case ioFailure(errno: Int32)
    case notASpoolFile
    case unsupportedVersion(UInt16)
    /// The header names another meeting or track than the one asked for.
    case headerMismatch
    /// A frame whose length or flags cannot be valid.
    case corruptFrame(index: UInt64)
    /// The frame is complete on disk but fails authentication: flipped byte, reordered or duplicated frame,
    /// changed header or a wrong key.
    case authenticationFailed(frameIndex: UInt64)
    case trailingData
    /// The stream did not end with its final frame (`requireCleanEnd`, or a reader opened to require it).
    case endedEarly(AudioEndState)
}

/// Spool file layout (spec: Architecture, SpoolWriter / SpoolReader).
///
/// ```
/// header  = "PNCSPOOL" | version u16 | track u8 | reserved u8 | meeting uuid (16 B) | salt (16 B)   (44 bytes)
/// frame   = length u32 | flags u8 | ciphertext (length bytes) | GCM tag (16 B)
/// ```
/// All integers are big-endian. The samples are 16 kHz mono Int16, little-endian. A frame holds 2 s
/// (32 000 samples, 64 000 bytes); the last one has the "end" flag and the rest of the audio. Nonce =
/// 4 zero bytes | frame counter u64 (from 0). AAD = header | counter u64 | length u32 | flags u8. The key is
/// per file: it is derived from the meeting, the track and a random per-file salt (stored in the header), so
/// a (key, nonce) pair is never reused, not even when a file with the same meeting and track is created again
/// (and a file is never reopened for writing).
public enum SpoolFormat {
    public static let spoolInfo = "spool"
    public static let magic = Data("PNCSPOOL".utf8)
    public static let version: UInt16 = 1
    public static let sampleRate = 16_000
    public static let samplesPerFrame = 2 * sampleRate
    public static let maxFrameBytes = samplesPerFrame * MemoryLayout<Int16>.size
    public static let headerLength = 44
    public static let uuidRange = 12..<28
    public static let saltRange = 28..<44
    public static let saltLength = 16
    public static let frameHeaderLength = 5
    public static let tagLength = 16
    public static let finalFlag: UInt8 = 1

    /// Free space needed to start a recording: 1.5 GiB (about 700 MB of spool for 3 h plus headroom).
    public static let minimumFreeBytes: Int64 = 1_610_612_736

    public static func uuidBytes(_ meeting: UUID) -> Data {
        withUnsafeBytes(of: meeting.uuid) { Data($0) }
    }

    /// A fresh random salt for one spool file (system CSPRNG).
    public static func randomSalt() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<saltLength).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    public static func header(meeting: UUID, track: SpoolTrack, salt: Data) -> Data {
        var data = magic
        data.append(contentsOf: [UInt8(version >> 8), UInt8(version & 0xFF), track.headerByte, 0])
        data.append(uuidBytes(meeting))
        data.append(salt)
        return data
    }

    public static func nonce(frame: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: frame.bigEndian) { bytes.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: bytes)
    }

    public static func authenticatedData(header: Data, frame: UInt64, length: UInt32, flags: UInt8) -> Data {
        var data = header
        withUnsafeBytes(of: frame.bigEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: length.bigEndian) { data.append(contentsOf: $0) }
        data.append(flags)
        return data
    }
}

extension MasterKeys {
    /// The key of one spool file: `derived(info: "spool/<uuid>/<track>/<salt hex>")`. The salt is the file's
    /// own (in its header), so recreating a track of the same recording gets a different key.
    public func spoolKey(meeting: UUID, track: SpoolTrack, salt: Data) -> SymmetricKey {
        let hex = salt.map { String(format: "%02x", $0) }.joined()
        return derived(info: "\(SpoolFormat.spoolInfo)/\(SpoolStorage.name(of: meeting))/\(track.rawValue)/\(hex)")
    }
}
