import AppKit
import Foundation
import LintelKit

/// A `PasteboardClient` over a private `NSPasteboard(name:)`, so tests never read or write the real
/// clipboard. Mirrors the app's system client.
@MainActor final class NamedPasteboard: PasteboardClient {
    let pasteboard: NSPasteboard
    var access: PasteboardAccess = .alwaysAllow

    init() {
        pasteboard = NSPasteboard(name: NSPasteboard.Name("com.lintelapp.tests.dictation.\(UUID().uuidString)"))
    }

    func release() {
        pasteboard.releaseGlobally()
    }

    var changeCount: Int { pasteboard.changeCount }
    func string() -> String? { pasteboard.string(forType: .string) }

    func setString(_ string: String) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
        return remember(options: [])
    }

    /// The last write made through this client, as the app's client remembers it.
    private var own: (changeCount: Int, options: PasteboardWriteOptions)?

    private func remember(options: PasteboardWriteOptions) -> Int {
        own = (pasteboard.changeCount, options)
        return pasteboard.changeCount
    }

    func ownWriteOptions() -> PasteboardWriteOptions? {
        own.flatMap { $0.changeCount == pasteboard.changeCount ? $0.options : nil }
    }

    func types() -> [String] { pasteboard.types?.map(\.rawValue) ?? [] }
    func itemTypes() -> [[String]] { pasteboard.pasteboardItems?.map { $0.types.map(\.rawValue) } ?? [] }

    /// Types whose data was requested by the last read.
    private(set) var requestedTypes: [String] = []

    func readContents(maxBytes: Int, including includes: (String) -> Bool) -> PasteboardContents? {
        let changeCount = pasteboard.changeCount
        requestedTypes = []
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return nil }
        var total = 0
        var copied: [PasteboardItem] = []
        for item in items {
            var representations: [PasteboardRepresentation] = []
            for type in item.types where includes(type.rawValue) {
                requestedTypes.append(type.rawValue)
                guard let data = item.data(forType: type) else { continue }
                total += data.count
                if total > maxBytes {
                    return PasteboardContents(changeCount: changeCount, items: [], exceedsLimit: true)
                }
                representations.append(PasteboardRepresentation(type: type.rawValue, data: data))
            }
            copied.append(PasteboardItem(representations: representations))
        }
        return PasteboardContents(changeCount: changeCount, items: copied)
    }

    func write(_ items: [PasteboardItem]) -> Int {
        write(items, options: [])
    }

    func write(_ items: [PasteboardItem], options: PasteboardWriteOptions) -> Int {
        pasteboard.clearContents()
        pasteboard.writeObjects(
            items.map { item in
                let object = NSPasteboardItem()
                for representation in item.representations {
                    object.setData(representation.data, forType: NSPasteboard.PasteboardType(representation.type))
                }
                return object
            })
        return remember(options: options)
    }

    var accessBehavior: PasteboardAccess { access }

    /// Writes raw types, for example a marker type next to a string.
    func writeTypes(_ values: [String: Data]) {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        for (type, data) in values {
            item.setData(data, forType: NSPasteboard.PasteboardType(type))
        }
        pasteboard.writeObjects([item])
    }
}

/// Wraps a pasteboard and replaces its contents in the middle of a read, like another app copying
/// again while Lintel reads.
@MainActor final class ChangingPasteboard: PasteboardClient {
    let base: NamedPasteboard
    var replacement: String?

    init(base: NamedPasteboard) {
        self.base = base
    }

    var changeCount: Int { base.changeCount }
    func string() -> String? { base.string() }
    func setString(_ string: String) -> Int { base.setString(string) }
    func types() -> [String] { base.types() }
    func itemTypes() -> [[String]] { base.itemTypes() }

    func readContents(maxBytes: Int, including includes: (String) -> Bool) -> PasteboardContents? {
        let contents = base.readContents(maxBytes: maxBytes, including: includes)
        if let replacement {
            self.replacement = nil
            base.setString(replacement)
        }
        return contents
    }
}

/// A workspace whose frontmost app is fixed by the test.
@MainActor final class FakeWorkspace: WorkspaceClient {
    var frontmost: RunningApplication? = RunningApplication(
        processIdentifier: 501, bundleIdentifier: "com.example.editor", name: "Editor")
    var running: Set<pid_t> = [501]
    var opened: [URL] = []
    private(set) var isUserAway = false
    private var awayHandlers: [Int: @MainActor @Sendable (Bool) -> Void] = [:]
    private var nextAwayHandler = 0

    nonisolated init() {}

    func observeUserAway(_ handler: @escaping @MainActor @Sendable (Bool) -> Void) -> UserAwayObservation {
        nextAwayHandler += 1
        let id = nextAwayHandler
        awayHandlers[id] = handler
        return UserAwayObservation { [weak self] in _ = self?.awayHandlers.removeValue(forKey: id) }
    }

    /// The system says the user went away (`true`: sleep, lock, another user) or came back; it may say so twice.
    func setAway(_ away: Bool) {
        isUserAway = away
        for handler in awayHandlers.values { handler(away) }
    }

    var frontmostApplicationPID: pid_t? { frontmost?.processIdentifier }
    func open(_ url: URL) async throws { opened.append(url) }
    func revealInFinder(_ urls: [URL]) {}
    var frontmostApplication: RunningApplication? { frontmost }

    func runningApplication(processIdentifier: pid_t) -> RunningApplication? {
        running.contains(processIdentifier) ? RunningApplication(processIdentifier: processIdentifier) : nil
    }
}
