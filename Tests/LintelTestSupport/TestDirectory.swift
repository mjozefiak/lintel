import Foundation

/// The one folder of this test process in the temporary directory. What a test makes goes inside it, so that what a
/// test did not remove itself (an object still held when the process ends) goes with the process. It removes only
/// this folder.
public enum TestDirectory {
    public static let root: URL = {
        let url = FileManager.default.temporaryDirectory.appending(
            path: "lintel-tests-\(getpid())", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        atexit { try? FileManager.default.removeItem(at: TestDirectory.root) }
        return url
    }()

    /// A new folder in `root`.
    public static func make(_ name: String) throws -> URL {
        let url = root.appending(path: "\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
