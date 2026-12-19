import Foundation
import Testing

@testable import FilesPlugin

/// What the page says for the claim `files` ("Filenames only", LIN-117): the index holds the names of files and folders
/// and nothing of what is inside a file. A word that exists only in the CONTENT of three files is not in the index in
/// memory (`FileIndex`, `NameStore`), not in the snapshot the controller writes to disk (`IndexSnapshot`, read raw and
/// decompressed, since the file is compressed), and a search for it finds nothing, while a search for a file's name
/// finds the file. A real temporary folder and a real indexing pass (`IndexController`, a scan and a saved snapshot);
/// no network. The words are invented.
@MainActor
@Suite("Filenames only", .timeLimit(.minutes(2)))
struct FilenamesOnlyPrivacyTests {
    private static let needle = "zxqvkorrel-7391"
    private static let needleParts = ["zxqvkorrel", "7391", "korrel"]

    let directory: TemporaryDirectory
    var root: String { directory.sub("root") }
    var storage: URL { directory.url.appending(path: "storage", directoryHint: .isDirectory) }

    init() throws {
        directory = try TemporaryDirectory()
        try directory.make(["storage/"])
        let files = [
            "root/reports/quarterly-report.txt": "Opening line\nThe codeword is \(Self.needle) and nothing else.\n",
            "root/reports/budget.md": "# Budget\n\n- \(Self.needle.uppercased())\n- \(Self.needle)\n",
            "root/code/main.swift": "// \(Self.needle)\nprint(\"hello\")\n",
        ]
        for (relative, text) in files {
            let target = directory.url.appending(path: relative)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: target)
        }
    }

    private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        return haystack.withUnsafeBufferPointer { buffer in
            (0...(buffer.count - needle.count)).contains { start in
                needle.indices.allSatisfy { buffer[start + $0] == needle[$0] }
            }
        }
    }

    /// Every spelling of the word that a content reader could leave behind: as it is, in capitals, in UTF-16.
    private static var spellings: [[UInt8]] {
        [needle, needle.uppercased()].flatMap { word in
            [Array(word.utf8), word.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }]
        }
    }

    @Test func aWordOnlyInsideFilesIsNotInTheIndexOrTheSnapshot() async throws {
        let run = ControllerRun(root: root, storage: storage)
        #expect(await run.ready())

        // In memory: the names are there (the control), the content is not.
        let files = ["quarterly-report.txt", "budget.md", "main.swift"]
        let store = run.index.snapshot
        let names = (0..<store.nodeCount).filter { store.isLive(Int32($0)) }.map { store.name(Int32($0)) }
        #expect(names.contains("quarterly-report.txt"))
        #expect(names.contains("budget.md"))
        #expect(names.contains("main.swift"))
        #expect(Self.contains(store.namePool, Array("quarterly-report.txt".utf8)), "the pool holds the names")
        for spelling in Self.spellings {
            #expect(!Self.contains(store.namePool, spelling))
            #expect(!Self.contains(store.foldPool, spelling))
        }
        #expect(names.filter { files.contains($0) }.count == 3)

        // Search: the name finds the file, the word of its content finds none of the files. (The search is fuzzy and
        // the root's name is the long path of the temporary folder, which can hold a few letters of a short word by
        // chance, so the root is not counted: the claim is about the files.)
        let byName = try await FileSearch.search(query("quarterly"), in: store, limit: 10)
        #expect(byName.map(\.name).contains("quarterly-report.txt"))
        #expect(byName.contains { $0.path == directory.sub("root/reports/quarterly-report.txt") })
        for word in [Self.needle] + Self.needleParts {
            let hits = try await FileSearch.search(query(word), in: store, limit: 50)
            #expect(hits.filter { files.contains($0.name) }.isEmpty, "\(word)")
        }

        // On disk: stop (the controller saves the complete snapshot), then read everything it wrote.
        await run.stop()
        let snapshotURL = IndexSnapshot.url(in: storage)
        let raw = try Data(contentsOf: snapshotURL)
        // The payload after the magic and the version is LZFSE: the raw bytes prove nothing about it, the inflated ones do.
        let body = raw.dropFirst(IndexSnapshot.magic.count + 4)
        let payload = try (Data(body) as NSData).decompressed(using: .lzfse) as Data
        #expect(Self.contains(Array(payload), Array("quarterly-report.txt".utf8)), "the names are in the payload")
        for spelling in Self.spellings {
            #expect(!Self.contains(Array(raw), spelling))
            #expect(!Self.contains(Array(payload), spelling))
        }
        // And what the app would load from it.
        let loaded = try IndexSnapshot.load(from: storage)
        for spelling in Self.spellings {
            #expect(!Self.contains(loaded.store.namePool, spelling))
            #expect(!Self.contains(loaded.store.foldPool, spelling))
        }
        let again = try await FileSearch.search(query("quarterly"), in: loaded.store, limit: 10)
        #expect(again.map(\.name).contains("quarterly-report.txt"))
        let byWord = try await FileSearch.search(query(Self.needle), in: loaded.store, limit: 50)
        #expect(byWord.filter { files.contains($0.name) }.isEmpty)
    }
}
