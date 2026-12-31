import AppKit
import LintelKit
import SwiftUI
import Testing

@testable import LintelUI
@testable import NotesPlugin

/// Hum on Start: 84 pt beside today's date, 112 pt over the first day, and only waiting, because Start knows nothing
/// of actions yet. The window is never ordered in.
@MainActor
@Suite("Start: Hum")
struct StartHumTests {
    /// Start over `sources` in a window that is never ordered in.
    private func hosted(_ sources: [any NoteSource], allowed: Bool) async -> (NSHostingView<some View>, NSWindow) {
        let library = NoteLibrary(box: SourceBox(sources))
        let workspace = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: library, pasteboard: RecordingPasteboard(), saver: ScriptedSaver(),
                sourceSetChanges: { AsyncStream { $0.finish() } }))
        let model = StartModel(
            environment: StartModel.Environment(
                library: library, now: { StartFixtures.now }, calendar: StartFixtures.calendar,
                locale: Locale(identifier: "en_US")))
        await model.load()
        let view = StartView(
            model: model, workspace: workspace, recording: StartRecording(recorder: { nil }), host: StartHost())
        let hosting = NSHostingView(rootView: view.environment(\.lintelHumAllowed, allowed))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        return (hosting, window)
    }

    private func hums(_ sources: [any NoteSource], allowed: Bool = true) async -> [HumLayerView] {
        let (hosting, window) = await hosted(sources, allowed: allowed)
        defer { window.contentView = nil }
        return layers(in: hosting)
    }

    private func picture(of view: NSView) throws -> NSBitmapImageRep {
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private func layers(in view: NSView) -> [HumLayerView] {
        view.subviews.flatMap { ($0 as? HumLayerView).map { [$0] } ?? layers(in: $0) }
    }

    @Test func anOrdinaryDayHasASmallWaitingHum() async {
        let meetings = ScriptedNoteSource("meetings", items: [StartFixtures.meeting("a", secondsAgo: 3_600)])
        let found = await hums([meetings])
        #expect(found.map(\.drawing?.pose) == [.idle])
        #expect(found.map(\.drawing?.size) == [84])
    }

    @Test func theFirstDayHasALargeOne() async {
        let found = await hums([ScriptedNoteSource("meetings", items: [])])
        #expect(found.map(\.drawing?.pose) == [.idle])
        #expect(found.map(\.drawing?.size) == [112])
    }

    @Test func whereHumIsNotAllowedStartDrawsNone() async {
        #expect(await hums([ScriptedNoteSource("meetings", items: [])], allowed: false).isEmpty)
    }

    /// While a pill has Hum, Hum's place on Start stays: nothing outside it moves, on an ordinary day or the first.
    @Test(arguments: [true, false])
    func nothingOnStartMovesWhenHumLeaves(firstDay: Bool) async throws {
        let meetings = ScriptedNoteSource(
            "meetings", items: firstDay ? [] : [StartFixtures.meeting("a", secondsAgo: 3_600)])
        let (with, first) = await hosted([meetings], allowed: true)
        let (without, second) = await hosted([meetings], allowed: false)
        defer {
            first.contentView = nil
            second.contentView = nil
        }
        let hum = try #require(layers(in: with).first)
        let place = hum.convert(hum.bounds, to: with).insetBy(dx: -1, dy: -1)
        let shown = try picture(of: with)
        let hidden = try picture(of: without)
        #expect(shown.pixelsWide == hidden.pixelsWide && shown.pixelsHigh == hidden.pixelsHigh)
        let scale = CGFloat(shown.pixelsWide) / with.bounds.width
        var moved = 0
        var colors: Set<String> = []
        for y in 0..<shown.pixelsHigh {
            for x in 0..<shown.pixelsWide {
                let color = shown.colorAt(x: x, y: y)
                colors.insert(color?.description ?? "")
                let point = CGPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)
                if color != hidden.colorAt(x: x, y: y), !place.contains(point) { moved += 1 }
            }
        }
        #expect(colors.count > 1, "the picture shows something")
        #expect(moved == 0)
    }
}
