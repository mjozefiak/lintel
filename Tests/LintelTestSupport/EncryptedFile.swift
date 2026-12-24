import CommonCrypto
import Foundation

// What an encrypted test database still holds. Made-up data and test keys only; the pages stay in memory.

public struct UndecryptablePage: Error {}

/// Every page of an SQLCipher database, free pages included, decrypted with a test key.
public func decryptedPages(of url: URL, key: Data) throws -> Data {
    let file = try Data(contentsOf: url)
    var result = Data()
    for start in stride(from: 0, to: file.count, by: 4_096) {
        let page = Data(file[start..<start + 4_096])
        let body = Data(page[(start == 0 ? 16 : 0)..<4_016])
        let iv = Data(page[4_016..<4_032])
        var plain = Data(count: body.count)
        var moved = 0
        let status = plain.withUnsafeMutableBytes { out in
            body.withUnsafeBytes { input in
                iv.withUnsafeBytes { iv in
                    key.withUnsafeBytes { key in
                        CCCrypt(
                            CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), 0, key.baseAddress, key.count,
                            iv.baseAddress, input.baseAddress, input.count, out.baseAddress, out.count, &moved)
                    }
                }
            }
        }
        guard status == CCCryptorStatus(kCCSuccess), moved == body.count else { throw UndecryptablePage() }
        result.append(plain)
    }
    return result
}

/// The last eight letters of a word as one number.
private func tail(_ word: String) -> UInt64 { word.utf8.suffix(8).reduce(0) { $0 << 8 | UInt64($1) } }

/// Which of the words (made of the letters a to z) are anywhere in the bytes, whatever their case.
public func wordsFound(_ wanted: Set<String>, in bytes: Data) -> Set<String> {
    let tails = Dictionary(wanted.map { (tail($0), $0) }, uniquingKeysWith: { first, _ in first })
    var found: Set<String> = []
    var window: UInt64 = 0
    var letters = 0
    bytes.withUnsafeBytes { buffer in
        for byte in buffer {
            let lower = byte | 0x20
            guard lower >= 0x61 && lower <= 0x7A else {
                letters = 0
                continue
            }
            window = window << 8 | UInt64(lower)
            letters += 1
            if letters >= 8, let word = tails[window] { found.insert(word) }
        }
    }
    return found
}

/// A repeatable stream of choices and words: the same seed makes the same history.
public struct SeededHistory {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public mutating func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
    }

    /// A word of its own, to look for later.
    public mutating func marker() -> String {
        String((0..<14).map { _ in Character(UnicodeScalar(UInt8(97 + next(26)))) })
    }

    /// Common words and one to three markers.
    public mutating func text(upTo length: Int) -> (text: String, markers: [String]) {
        let common = ["plan", "budżet", "Łódź", "żółć", "spotkanie", "harmonogram", "jutro", "klient", "wersja"]
        var parts = (0..<next(length) + 1).map { _ in common[next(common.count)] }
        let markers = (0..<next(3) + 1).map { _ in marker() }
        for word in markers { parts.insert(word, at: next(parts.count + 1)) }
        return (parts.joined(separator: " "), markers)
    }
}
