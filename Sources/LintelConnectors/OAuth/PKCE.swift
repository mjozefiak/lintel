import CryptoKit
import Foundation

/// The proof key of one sign-in (RFC 7636, S256 only).
struct PKCE: Sendable, Redacted {
    let verifier: String

    /// `nil` for a verifier RFC 7636 does not allow: 43 to 128 unreserved characters.
    init?(verifier: String) {
        guard (43...128).contains(verifier.utf8.count), verifier.utf8.allSatisfy(Self.isUnreserved) else { return nil }
        self.verifier = verifier
    }

    /// From 32 random octets, as RFC 7636 section 4.1 recommends.
    init?(random: RandomBytes) {
        self.init(verifier: Data(random(32)).base64URL)
    }

    var challenge: String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
    }

    static func isUnreserved(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
            UInt8(ascii: "~"):
            true
        default: false
        }
    }
}

/// Gives that many random octets.
public typealias RandomBytes = @Sendable (Int) -> [UInt8]

/// The system's cryptographic generator.
public let systemRandomBytes: RandomBytes = { count in
    var generator = SystemRandomNumberGenerator()
    return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
}

extension Data {
    /// Base64url without padding (RFC 7636, appendix A).
    var base64URL: String {
        base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }
}

extension String {
    /// Compares every byte whatever differs, so the time tells nothing about a secret.
    func equalsInConstantTime(_ other: String) -> Bool {
        let (left, right) = (Array(utf8), Array(other.utf8))
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
