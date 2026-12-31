import CommonCrypto
import Foundation
import GRDB
import LintelNotes
import LintelPersistence
import Testing

@testable import VoiceNotesPlugin

/// No word of a removed note stays anywhere in the database: it is looked for in the bytes of every page of the
/// real encrypted file, decrypted here (free pages and unused space included), and in what the tables return.
/// A word that a new recognition replaced leaves the search index (the earlier sentences of a note are kept with
/// it on purpose, and go when it is removed). All text is invented.
@Suite(.ownThread) struct VoiceNotesSearchIndexTests {
    /// SplitMix64: the same seed makes the same history.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// The index stores a word without the start it shares with the word before it, so a word is looked for by its
    /// last `tail` letters. Words are 16 random letters: two of them share far less than the other 7.
    private static let tail = 9
    private static let letters = Array("abcdefghijklmnoprstuwz".utf8)

    private static func words(_ count: Int, _ random: inout Seeded) -> [String] {
        (0..<count).map { _ in
            String(decoding: (0..<16).map { _ in letters.randomElement(using: &random)! }, as: UTF8.self)
        }
    }

    /// The words of `words` whose tail is somewhere in `bytes`.
    private static func found(_ words: Set<String>, in bytes: Data) -> Set<String> {
        var wanted: [UInt64: String] = [:]
        for word in words { wanted[word.utf8.suffix(tail).reduce(0) { $0 << 5 | UInt64($1 & 31) }] = word }
        var result: Set<String> = []
        var window: UInt64 = 0
        var run = 0
        for byte in bytes {
            guard byte >= 0x61, byte <= 0x7A else {
                run = 0
                continue
            }
            window = (window << 5 | UInt64(byte & 31)) & (1 << (5 * UInt64(tail)) - 1)
            run += 1
            if run >= tail, let word = wanted[window] { result.insert(word) }
        }
        return result
    }

    /// A store over its own folder, with a key the test knows.
    private final class Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "lintel-voice-index-\(UUID().uuidString)", directoryHint: .isDirectory)
        let rawKey = Data((1...32).map { UInt8($0) })
        private(set) var store: VoiceNotesStore

        init() throws {
            let key = try #require(DatabaseKey(rawBytes: rawKey))
            store = try VoiceNotesStore.open(in: directory, key: key)
        }

        deinit {
            try? store.close()
            try? FileManager.default.removeItem(at: directory)
        }

        func reopen() throws {
            try store.close()
            store = try VoiceNotesStore.open(in: directory, key: try #require(DatabaseKey(rawBytes: rawKey)))
        }

        func record(_ words: [String]) throws -> UUID {
            let uuid = UUID()
            try store.beginRecording(uuid, createdAt: Date(timeIntervalSince1970: 1_800_000_000), autoArrange: false)
            try store.endRecording(uuid, durationMs: 1_000, reason: .stopped)
            try recognise(uuid, words)
            return uuid
        }

        func recognise(_ uuid: UUID, _ words: [String]) throws {
            // A full stop every few words makes sentences, as recognised speech has them.
            let text = words.enumerated().map { $0.offset % 12 == 11 ? $0.element + "." : $0.element }
            let sentences = SpokenText.sentences(from: [
                SpokenSegment(text: text.joined(separator: " "), startMs: 0, endMs: 1_000)
            ])
            #expect(try store.saveTranscript(sentences, of: uuid, language: "pl", speechModel: nil))
        }

        /// Every page of the file, decrypted: SQLCipher 4 with a raw key is AES-256-CBC with the IV at the start of
        /// the 80 bytes reserved at the end of each page; the first 16 bytes of the file are the salt.
        func pages() throws -> Data {
            let file = try Data(contentsOf: directory.appending(path: VoiceNotesStore.fileName))
            let pageSize = 4_096
            let reserved = 80
            var plain = Data(capacity: file.count)
            try #require(!file.isEmpty && file.count % pageSize == 0)
            for start in stride(from: 0, to: file.count, by: pageSize) {
                let page = [UInt8](file[start..<start + pageSize])
                let skip = start == 0 ? 16 : 0
                let cipher = Array(page[skip..<pageSize - reserved])
                let iv = Array(page[pageSize - reserved..<pageSize - reserved + 16])
                var out = [UInt8](repeating: 0, count: cipher.count)
                var moved = 0
                let status = CCCrypt(
                    CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, [UInt8](rawKey), rawKey.count, iv,
                    cipher, cipher.count, &out, out.count, &moved)
                try #require(status == kCCSuccess && moved == cipher.count)
                // The header after the salt: page size 4096 and 80 reserved bytes. It proves the key and layout.
                if start == 0 { try #require(out[0] == 0x10 && out[1] == 0 && out[4] == UInt8(reserved)) }
                plain.append(contentsOf: out)
            }
            return plain
        }

        /// What the tables of the search index return, whole values even when a value spans pages.
        func index() throws -> Data {
            try values([
                "SELECT block FROM voice_fts_data", "SELECT CAST(term AS BLOB) FROM voice_fts_idx",
                "SELECT CAST(c0 || ' ' || c1 || ' ' || c2 AS BLOB) FROM voice_fts_content",
            ])
        }

        /// The index and the sentences.
        func everyValue() throws -> Data {
            try index() + values(["SELECT CAST(text || ' ' || words_json AS BLOB) FROM voice_sentence"])
        }

        private func values(_ queries: [String]) throws -> Data {
            try store.read { db in
                var all = Data()
                for sql in queries {
                    for part in try Data.fetchAll(db, sql: sql) {
                        all.append(part)
                        all.append(0)
                    }
                }
                return all
            }
        }

        /// The words of `gone` that are still anywhere. No journal or log file may be left to hold them either.
        func traces(of gone: Set<String>) throws -> Set<String> {
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(files == [VoiceNotesStore.fileName], "no journal, WAL or shared-memory file")
            return VoiceNotesSearchIndexTests.found(gone, in: try pages())
                .union(VoiceNotesSearchIndexTests.found(gone, in: try everyValue()))
        }

        /// The words of `replaced` that the search index still holds.
        func indexed(_ replaced: Set<String>) throws -> Set<String> {
            VoiceNotesSearchIndexTests.found(replaced, in: try index())
        }
    }

    // MARK: Ordinary use

    @Test(arguments: [100, 300])
    func deletingNotesInAnOrdinaryOrderLeavesNoWord(_ size: Int) throws {
        var random = Seeded(state: 77)
        let fixture = try Fixture()
        let first = try fixture.record(Self.words(size, &random))
        let words = Self.words(size, &random)
        let second = try fixture.record(words)
        let third = try fixture.record(Self.words(size, &random))
        #expect(try fixture.traces(of: Set(words)) == Set(words), "the probe sees live words")

        try fixture.store.remove([third], at: Date())
        try fixture.store.remove([first], at: Date())
        _ = try fixture.record(Self.words(60, &random))
        try fixture.store.remove([second], at: Date())

        #expect(try fixture.traces(of: Set(words)).count == 0)
    }

    @Test func recognisingAgainAndThenDeletingLeavesNoWord() throws {
        var random = Seeded(state: 78)
        let fixture = try Fixture()
        let old = Self.words(20, &random)
        let other = Self.words(20, &random)
        let longer = Self.words(400, &random)
        let first = try fixture.record(old)
        let second = try fixture.record(other)

        try fixture.recognise(first, longer)
        #expect(try fixture.indexed(Set(old)).count == 0, "replaced")
        try fixture.store.remove([first], at: Date())
        #expect(try fixture.traces(of: Set(old + longer)).count == 0, "both recognitions")
        try fixture.store.remove([second], at: Date())
        #expect(try fixture.traces(of: Set(other + old + longer)).count == 0)
    }

    @Test func renamingLeavesNoWordOfTheOldTitle() throws {
        var random = Seeded(state: 79)
        let fixture = try Fixture()
        let uuid = try fixture.record(Self.words(200, &random))
        let old = Self.words(3, &random)
        #expect(try fixture.store.renameTitle(uuid, to: old.joined(separator: " ")))
        #expect(try fixture.indexed(Set(old)) == Set(old), "the probe sees the title")

        #expect(try fixture.store.renameTitle(uuid, to: Self.words(1, &random)[0]))

        #expect(try fixture.traces(of: Set(old)).count == 0)
    }

    // MARK: Random histories

    private struct History {
        /// The current words of the notes that exist, and the words of all their recognitions.
        var live: [UUID: [String]] = [:]
        var every: [UUID: Set<String>] = [:]
        /// Words of removed notes, which must be nowhere, and replaced words, which must not be in the index.
        var gone: Set<String> = []
        var replaced: Set<String> = []
    }

    /// Saves, new recognitions, single and bulk removals and reopenings in a random order. `purges` false leaves the
    /// rewrite of the index out of removals and new recognitions: the control. Returns the first step after which a
    /// removed word was found.
    private func run(seed: UInt64, steps: Int, purges: Bool, fixture: Fixture) throws -> (History, Int?) {
        var random = Seeded(state: seed)
        var history = History()
        var order: [UUID] = []
        func length() -> Int {
            switch Int.random(in: 0..<10, using: &random) {
            case 0: Int.random(in: 250..<500, using: &random)
            case 1...4: Int.random(in: 60..<200, using: &random)
            default: Int.random(in: 3..<40, using: &random)
            }
        }
        for step in 0..<steps {
            let choice = Int.random(in: 0..<20, using: &random)
            var deleted = false
            if order.count < 2 || choice < 8 {
                let words = Self.words(length(), &random)
                let uuid = try fixture.record(words)
                order.append(uuid)
                history.live[uuid] = words
                history.every[uuid] = Set(words)
            } else if choice < 11 {
                let uuid = order.randomElement(using: &random)!
                let words = Self.words(length(), &random)
                history.replaced.formUnion(history.live[uuid]!)
                history.live[uuid] = words
                history.every[uuid]!.formUnion(words)
                if purges {
                    try fixture.recognise(uuid, words)
                } else {
                    // Only the search row: it is all the control looks at.
                    try fixture.store.write { db in
                        let id = try Int64.fetchOne(
                            db, sql: "SELECT id FROM voice_note WHERE uuid = ?",
                            arguments: [VoiceNotesStore.name(uuid)])
                        try db.execute(sql: "DELETE FROM voice_fts WHERE rowid = ?", arguments: [id])
                        try db.execute(
                            sql: "INSERT INTO voice_fts (rowid, title, words, version) VALUES (?, '', ?, '')",
                            arguments: [id, words.joined(separator: " ")])
                    }
                }
                deleted = true
            } else if choice < 18 {
                let count = choice < 16 ? 1 : min(order.count, Int.random(in: 2..<6, using: &random))
                var batch: [UUID] = []
                for _ in 0..<count {
                    batch.append(order.remove(at: Int.random(in: 0..<order.count, using: &random)))
                }
                for uuid in batch {
                    history.live[uuid] = nil
                    history.gone.formUnion(history.every.removeValue(forKey: uuid)!)
                }
                if purges {
                    #expect(try fixture.store.remove(batch, at: Date()).count == batch.count)
                } else {
                    try fixture.store.write { db in
                        for uuid in batch {
                            try db.execute(
                                sql: "DELETE FROM voice_note WHERE uuid = ?", arguments: [VoiceNotesStore.name(uuid)])
                        }
                    }
                }
                deleted = true
            } else {
                try fixture.reopen()
            }
            if deleted, purges {
                let anywhere = try fixture.traces(of: history.gone)
                let inIndex = try fixture.indexed(history.replaced.union(history.gone))
                if !anywhere.isEmpty || !inIndex.isEmpty { return (history, step) }
            }
        }
        return (history, nil)
    }

    @Test(arguments: [1, 2, 3, 4, 5, 6, 7, 8] as [UInt64])
    func randomHistoriesLeaveNoRemovedWord(_ seed: UInt64) throws {
        let fixture = try Fixture()
        let (history, leaked) = try run(seed: seed, steps: 50, purges: true, fixture: fixture)
        #expect(leaked == nil, "seed \(seed): a removed word is left after step \(leaked ?? -1)")
        guard leaked == nil else { return }

        try fixture.reopen()
        #expect(history.gone.count > 100, "seed \(seed): the history removed something")
        #expect(try fixture.traces(of: history.gone).count == 0, "seed \(seed): at the end")
        #expect(try fixture.indexed(history.replaced).count == 0, "seed \(seed): replaced words, at the end")
        let live = Set(history.live.values.joined())
        #expect(try fixture.indexed(live) == live, "seed \(seed): the probe sees the words in the index")
        #expect(try fixture.traces(of: live) == live, "seed \(seed): the probe sees the words that are there")
        #expect(
            Self.found(live, in: try fixture.pages()).count > live.count * 9 / 10,
            "seed \(seed): in the raw pages too")
        for words in history.live.values {
            #expect(try fixture.store.notes(match: VoiceFullText.match(words[0]), limit: 5).total == 1)
        }
    }

    /// The control: without the rewrite the same search does find removed words.
    @Test(arguments: [1, 2, 3] as [UInt64])
    func withoutTheRewriteTheSameSearchFindsRemovedWords(_ seed: UInt64) throws {
        let fixture = try Fixture()
        let (history, _) = try run(seed: seed, steps: 50, purges: false, fixture: fixture)
        #expect(Self.found(history.gone, in: try fixture.pages()).count > 0, "seed \(seed)")
    }
}
