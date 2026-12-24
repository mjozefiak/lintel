import AppKit
import Foundation
import LintelKit
import Testing

@testable import LintelApp

/// The system pasteboard client against a private named pasteboard; the real clipboard is never read
/// or written.
@Suite @MainActor struct PasteboardClientTests {
    let name = NSPasteboard.Name("com.lintelapp.tests.\(UUID().uuidString)")

    @Test func writesWithOptionsThroughTheExistential() throws {
        let client: any PasteboardClient = SystemPasteboardClient(name: name)
        defer { NSPasteboard(name: name).releaseGlobally() }
        let item = PasteboardItem(representations: [
            PasteboardRepresentation(type: "public.utf8-plain-text", data: Data("fake note".utf8))
        ])
        let after = client.write([item], options: .currentHostOnly)
        #expect(client.changeCount == after)
        #expect(client.string() == "fake note")
    }

    @Test func itsOwnWriteIsKnownByTheChangeCountAloneAndSharedByItsCopies() {
        let client = SystemPasteboardClient(name: name)
        let copy = client
        defer { NSPasteboard(name: name).releaseGlobally() }
        let item = PasteboardItem(representations: [
            PasteboardRepresentation(type: "public.utf8-plain-text", data: Data("fake".utf8)),
            PasteboardRepresentation(type: PasteboardRepresentation.transientMarkerType, data: Data()),
        ])
        #expect(client.ownWriteOptions() == nil)
        _ = client.write([item], options: .currentHostOnly)
        // Every plugin holds a copy of the client.
        #expect(copy.ownWriteOptions() == [.currentHostOnly])
        copy.setString("fake again")
        #expect(client.ownWriteOptions() == [])
        // Another app writes, the same marker and all.
        let other = NSPasteboard(name: name)
        other.clearContents()
        other.setString("fake of another app", forType: .string)
        other.setData(Data(), forType: .init(PasteboardRepresentation.transientMarkerType))
        #expect(client.ownWriteOptions() == nil)
    }

    /// Each plugin's context has a client of its own: what Notes or Meetings copied is Lintel's own for Dictation too.
    @Test func whatOnePluginCopiedIsKnownAsOwnInTheContextOfAnother() throws {
        let env = try TestEnvironment()
        defer { env.tearDown() }
        let copying = env.environment.makeContext(for: AlphaPlugin.manifest)
        // As in QA mode, where the environment is copied before it is used.
        let copied = env.environment
        let pasting = copied.makeContext(for: StuckPlugin.manifest)
        #expect(pasting.pasteboard.ownWriteOptions() == nil)

        let item = PasteboardItem(representations: [
            PasteboardRepresentation(type: PasteboardRepresentation.plainTextType, data: Data("fake note".utf8)),
            PasteboardRepresentation(type: PasteboardRepresentation.transientMarkerType, data: Data()),
            PasteboardRepresentation(type: PasteboardRepresentation.concealedMarkerType, data: Data()),
        ])
        copying.pasteboard.write([item], options: .currentHostOnly)

        #expect(pasting.pasteboard.ownWriteOptions() == [.currentHostOnly])
    }

    /// The number a write returns and remembers comes from taking the pasteboard; it must be the one the write ends with.
    @Test func everyKindOfWriteReturnsTheNumberThePasteboardHasAfterwards() {
        let client = SystemPasteboardClient(name: name)
        defer { NSPasteboard(name: name).releaseGlobally() }
        let item = PasteboardItem(representations: [
            PasteboardRepresentation(type: PasteboardRepresentation.plainTextType, data: Data("fake".utf8))
        ])
        #expect(client.setString("fake") == client.changeCount)
        #expect(client.write([item, item], options: []) == client.changeCount)
        #expect(client.ownWriteOptions() == [])
        #expect(client.write([item], options: .currentHostOnly) == client.changeCount)
        #expect(client.ownWriteOptions() == [.currentHostOnly])
    }

    @Test func writeWithEmptyOptionsReplacesThePreviousItem() {
        let client = SystemPasteboardClient(name: name)
        defer { NSPasteboard(name: name).releaseGlobally() }
        client.setString("fake old")
        let item = PasteboardItem(representations: [
            PasteboardRepresentation(type: "public.utf8-plain-text", data: Data("fake new".utf8))
        ])
        _ = client.write([item], options: [])
        #expect(client.string() == "fake new")
        #expect(client.itemTypes().count == 1)
    }

    @Test func writesAndReadsEveryItemAndRepresentation() throws {
        let client = SystemPasteboardClient(name: name)
        defer { NSPasteboard(name: name).releaseGlobally() }
        let before = client.changeCount
        let items = [
            PasteboardItem(representations: [
                PasteboardRepresentation(type: "public.utf8-plain-text", data: Data("fake one".utf8)),
                PasteboardRepresentation(type: "public.html", data: Data("<b>fake one</b>".utf8)),
            ]),
            PasteboardItem(representations: [
                PasteboardRepresentation(type: "public.file-url", data: Data("file:///tmp/fake.txt".utf8))
            ]),
        ]
        let after = client.write(items)
        #expect(after != before)
        #expect(client.changeCount == after)
        #expect(
            client.itemTypes().map(Set.init) == [
                ["public.utf8-plain-text", "public.html"], ["public.file-url"],
            ])
        #expect(Set(client.types()).isSuperset(of: ["public.utf8-plain-text", "public.html", "public.file-url"]))

        let contents = try #require(client.readContents(maxBytes: 1 << 20))
        #expect(contents.changeCount == after)
        #expect(contents.items.count == 2)
        #expect(contents.items[0].data(for: "public.html") == Data("<b>fake one</b>".utf8))
        #expect(contents.items[1].data(for: "public.file-url") == Data("file:///tmp/fake.txt".utf8))
        #expect(!contents.exceedsLimit)
    }

    @Test func stopsAtTheByteLimit() throws {
        let client = SystemPasteboardClient(name: name)
        defer { NSPasteboard(name: name).releaseGlobally() }
        client.setString(String(repeating: "x", count: 100))
        let contents = try #require(client.readContents(maxBytes: 10))
        #expect(contents.exceedsLimit)
        #expect(contents.items.isEmpty)
    }

    @Test func readsOnlyTheIncludedTypes() throws {
        let client = SystemPasteboardClient(name: name)
        defer { NSPasteboard(name: name).releaseGlobally() }
        client.write([
            PasteboardItem(representations: [
                PasteboardRepresentation(type: "public.utf8-plain-text", data: Data("fake".utf8)),
                PasteboardRepresentation(type: "public.html", data: Data(repeating: 60, count: 64)),
            ])
        ])
        // The excluded HTML would exceed the 10-byte limit if it were read.
        let contents = try #require(client.readContents(maxBytes: 10) { $0 != "public.html" })
        #expect(!contents.exceedsLimit)
        #expect(contents.items.first?.types == ["public.utf8-plain-text"])
    }

    @Test func anEmptyPasteboardReadsAsNil() {
        let client = SystemPasteboardClient(name: name)
        defer { NSPasteboard(name: name).releaseGlobally() }
        NSPasteboard(name: name).clearContents()
        #expect(client.readContents(maxBytes: 100) == nil)
    }

    @Test func mapsAccessBehaviourAndHonoursTheQAOverride() {
        #expect(SystemPasteboardClient.access(.alwaysAllow) == .alwaysAllow)
        #expect(SystemPasteboardClient.access(.alwaysDeny) == .alwaysDeny)
        #expect(SystemPasteboardClient.access(.ask) == .ask)
        #expect(SystemPasteboardClient.access(.default) == .systemDefault)
        #expect(SystemPasteboardClient(name: name, accessOverride: .ask).accessBehavior == .ask)
    }
}
