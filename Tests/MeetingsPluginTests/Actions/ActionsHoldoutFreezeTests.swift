import CryptoKit
import Foundation
import Testing

/// The third holdout was frozen before any rule was changed under its results (LIN-54). A changed set measures nothing
/// comparable: a new set gets a new folder.
@Suite struct ActionsHoldoutFreezeTests {
    /// Every file of the folder by name, hidden ones of the system left out: the name, a zero byte, the bytes, a zero
    /// byte.
    /// `scripts/actions-eval/test_holdout3.py` holds the same value.
    @Test func theThirdHoldoutIsUnchanged() throws {
        let folder = ActionsEval.directory("holdout3")
        var hash = SHA256()
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        for name in names.filter({ !$0.hasPrefix(".") }).sorted() {
            hash.update(data: Data(name.utf8) + [0])
            hash.update(data: try Data(contentsOf: folder.appending(path: name)) + [0])
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        #expect(digest == "e111a0863f5b620e7f87abef68a277a62953fb6cd778ef5f9ddddebb940d17e2")
    }

    /// The grader reads every meeting of the set, so the owner's run cannot fail on the set itself.
    @Test func theGraderReadsTheThirdHoldout() throws {
        let meetings = try ActionsEval.meetings(in: "holdout3")
        #expect(meetings.count == 26)
        #expect(meetings.flatMap(\.actions).count == 65)
        #expect(meetings.flatMap(\.traps).count == 59)
        #expect(meetings.flatMap(\.actions).filter { !$0.kinds.isEmpty }.count == 59)
    }
}
