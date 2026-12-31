#if DEBUG
import AppKit
import LintelUI
import SwiftUI
import Testing

@testable import WindowsPlugin

/// The editor's sidebar in its smallest window (LIN-144): nothing leaves the margins or is cut, the footer and its
/// messages stay whole, and a focused field is on screen. Each case is drawn twice, at 880×580 and in a window tall
/// enough for everything, and the parts of the two pictures have to be the same. Texts follow the language of the
/// process.
@MainActor
@Suite(.serialized)
struct GridEditorSidebarLayoutTests {
    enum Trouble: String, CaseIterable {
        case none, nameError, saveError, pluginOff, saveErrorAndPluginOff, nameErrorAndPluginOff
    }

    @Test(arguments: [TextSize.large, .extraLarge], Trouble.allCases)
    func nothingIsCutInTheSmallestWindow(size: TextSize, trouble: Trouble) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lintel-sidebar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await Self.model(trouble, folder: folder)
        let (short, tall, shortPicture, tallPicture) = try await Self.pair(model: model, size: size)
        defer {
            short.close()
            tall.close()
        }

        #expect(shortPicture.marginProblems() == [])
        // A line at the foot of the column, exactly when the column goes on below it.
        let foot = try #require(short.columnFoot())
        #expect(shortPicture.hasLine(endingAt: foot) == short.columnScrolls(), "\(trouble)")
        #expect(!tallPicture.hasLine(endingAt: try #require(tall.columnFoot())))

        // The footer with its messages: the same block at the bottom of both windows.
        let pinned = tallPicture.bottomBlockHeight()
        #expect(pinned > 0)
        #expect(
            SidebarPicture.alike(
                shortPicture.rows(from: shortPicture.height - pinned, count: pinned),
                tallPicture.rows(from: tallPicture.height - pinned, count: pinned)), "footer or message is cut")

        // Above the zone list: the same from the top. Under it: the fields and the buttons, once scrolled to.
        let shortList = try #require(short.listRows())
        let tallList = try #require(tall.listRows())
        #expect(shortList.lowerBound == tallList.lowerBound)
        #expect(
            SidebarPicture.alike(
                shortPicture.rows(from: 0, count: shortList.lowerBound),
                tallPicture.rows(from: 0, count: shortList.lowerBound)), "something above the zone list is cut")
        let below = tallPicture.blockHeight(from: tallList.upperBound)
        short.scrollToEnd()
        let scrolled = try await short.draw()
        let scrolledList = try #require(short.listRows())
        #expect(
            SidebarPicture.alike(
                scrolled.rows(from: scrolledList.upperBound, count: below),
                tallPicture.rows(from: tallList.upperBound, count: below)), "something under the zone list is cut")
    }

    /// Keyboard focus moving to a field that was scrolled away brings it back: the column is at its end, where the
    /// name is above the fold, and then each field is focused in turn.
    @Test func aFocusedFieldIsOnScreen() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lintel-sidebar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await Self.model(.saveErrorAndPluginOff, folder: folder)
        let short = SidebarWindow(model: model, size: .extraLarge, height: 580)
        defer { short.close() }
        _ = try await short.draw()
        let fields = short.textFields()
        try #require(fields.count == 5)
        short.scrollToEnd()
        _ = try await short.draw()
        // Otherwise the case would prove nothing.
        #expect(!Self.isOnScreen(fields[0]), "the name is not scrolled away")
        for field in fields + fields.reversed() {
            #expect(short.window.makeFirstResponder(field))
            _ = try await short.draw()
            #expect(Self.isOnScreen(field), "a focused field is off screen")
        }
    }

    /// A scroll bar that takes room (a mouse, or "Show scroll bars: Always") makes the column narrower: the four
    /// numbers stay in one row, so no label has broken a word ("szerokość" did).
    @Test(arguments: [TextSize.large, .extraLarge])
    func theNumbersStayInOneRowBesideAScrollBar(size: TextSize) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lintel-sidebar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try await Self.model(.saveErrorAndPluginOff, folder: folder)
        let short = SidebarWindow(model: model, size: size, height: 580, hidesScrollBars: false)
        defer { short.close() }
        _ = try await short.draw()
        short.useScrollBarThatTakesRoom()
        _ = try await short.draw()
        let numbers = short.textFields().dropFirst()
        #expect(numbers.count == 4)
        let centres = numbers.map { $0.convert($0.bounds, to: nil).midY }
        #expect((centres.max() ?? 0) - (centres.min() ?? 0) <= 2)
    }

    /// The whole height of the field is inside every view that clips it.
    private static func isOnScreen(_ field: NSTextField) -> Bool {
        field.visibleRect.intersection(field.bounds).height >= field.bounds.height - 0.5
    }

    /// The smallest window and a tall one over the same model, both drawn. SwiftUI now and then gives a system text
    /// field three points more or less than in the window beside it (the view without the scroll view did too); such
    /// a pair says nothing about the layout, so it is made again.
    private static func pair(model: GridEditorModel, size: TextSize) async throws -> (
        SidebarWindow, SidebarWindow, SidebarPicture, SidebarPicture
    ) {
        for attempt in 1... {
            let short = SidebarWindow(model: model, size: size, height: 580)
            let tall = SidebarWindow(model: model, size: size, height: 1200)
            let shortPicture = try await short.draw()
            let tallPicture = try await tall.draw()
            if short.textFields().map(\.frame.height) == tall.textFields().map(\.frame.height) || attempt == 10 {
                return (short, tall, shortPicture, tallPicture)
            }
            short.close()
            tall.close()
        }
        preconditionFailure("unreachable")
    }

    /// A dirty two-column layout with its first zone focused, then the trouble.
    private static func model(_ trouble: Trouble, folder: URL) async throws -> GridEditorModel {
        var layout = LayoutsModel.newDraft()
        layout.name = "Writing desk"
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A library from a newer version is read-only, which gives the longest of the save errors.
        try Data(#"{"version": 99, "layouts": []}"#.utf8).write(to: folder.appending(path: LayoutRepository.fileName))
        let repository = LayoutRepository(directory: folder)
        await repository.load()
        let model = GridEditorModel(
            layout: layout, isNew: true, repository: repository, displays: { [] }, preview: NoOverlay())
        model.divide(zone: 1, axis: .vertical)
        model.focus(.zone(1))
        switch trouble {
        case .none: break
        case .nameError: model.setName("")
        case .saveError: await model.save()
        case .pluginOff: model.pluginSwitchedOff()
        case .saveErrorAndPluginOff:
            await model.save()
            model.pluginSwitchedOff()
        case .nameErrorAndPluginOff:
            model.setName("")
            model.pluginSwitchedOff()
        }
        // The question a switched-off plugin asks is a sheet of its own, not a part of the sidebar.
        model.confirmingDiscard = false
        if trouble == .saveError || trouble == .saveErrorAndPluginOff { #expect(model.saveError == .readOnly) }
        return model
    }
}

private final class NoOverlay: ZoneOverlayPresenting {
    func show(_ displays: [DragDisplay]) {}
    func highlight(_ zone: DragZone?) {}
    func hide() {}
}

/// The editor in an invisible window, 880 points wide.
@MainActor
private final class SidebarWindow {
    let window: NSWindow
    private let host: NSView

    /// Scroll bars are hidden by default: whether they are drawn, and take room, is a setting of the Mac.
    init(model: GridEditorModel, size: TextSize, height: CGFloat, hidesScrollBars: Bool = true) {
        let view = GridEditorView(model: model)
            .lintelTextSize(size)
            .frame(width: 880, height: height)
            .scrollIndicators(hidesScrollBars ? .never : .automatic)
            .transaction { $0.disablesAnimations = true }
        let hosting = NSHostingView(rootView: view)
        hosting.appearance = NSAppearance(named: .aqua)
        window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 880, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = hosting.appearance
        window.contentView = hosting
        window.setContentSize(NSSize(width: 880, height: height))
        host = hosting
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    /// The sidebar once two pictures in a row are the same.
    func draw() async throws -> SidebarPicture {
        var previous: SidebarPicture?
        var same = 0
        for _ in 0..<120 where same < 2 {
            try await Task.sleep(for: .milliseconds(15))
            Self.spinRunLoop()
            host.layoutSubtreeIfNeeded()
            let picture = try SidebarPicture(of: host)
            same = picture == previous ? same + 1 : 0
            previous = picture
        }
        #expect(same >= 2, "the picture did not settle")
        return try #require(previous)
    }

    private static func spinRunLoop() {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
    }

    private func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
        (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    private var listScrollView: NSScrollView? {
        views(NSTableView.self, in: host).first?.enclosingScrollView
    }

    /// The pixel rows the zone list covers.
    func listRows() -> Range<Int>? {
        guard let list = listScrollView else { return nil }
        let frame = list.convert(list.bounds, to: host)
        let scale = SidebarPicture.scale
        return Int((frame.minY * scale).rounded())..<Int((frame.maxY * scale).rounded())
    }

    private var columnScrollView: NSScrollView? { listScrollView?.superview?.enclosingScrollView }

    /// The pixel row just under the column's place.
    func columnFoot() -> Int? {
        guard let column = columnScrollView else { return nil }
        return Int((column.convert(column.bounds, to: host).maxY * SidebarPicture.scale).rounded())
    }

    func columnScrolls() -> Bool {
        guard let column = columnScrollView, let document = column.documentView else { return false }
        return document.frame.height > column.contentView.bounds.height + 0.5
    }

    func useScrollBarThatTakesRoom() {
        columnScrollView?.hasVerticalScroller = true
        columnScrollView?.scrollerStyle = .legacy
    }

    /// Scrolls whatever the zone list sits in (not the list itself) to its end.
    func scrollToEnd() {
        guard let outer = columnScrollView, let document = outer.documentView else { return }
        let clip = outer.contentView
        let end = max(document.frame.height - clip.bounds.height, 0)
        clip.scroll(to: NSPoint(x: 0, y: document.isFlipped ? end : 0))
        outer.reflectScrolledClipView(clip)
    }

    /// The sidebar's editable fields, top to bottom (the name, then x, y, width and height).
    func textFields() -> [NSTextField] {
        views(NSTextField.self, in: host)
            .filter { $0.isEditable && $0.convert($0.bounds, to: host).minX < 310 }
            .sorted {
                let a = $0.convert($0.bounds, to: host)
                let b = $1.convert($1.bounds, to: host)
                return (a.minY.rounded(), a.minX) < (b.minY.rounded(), b.minX)
            }
    }
}

/// The pixel rows of the sidebar (310 points at 2×), top to bottom.
private struct SidebarPicture: Equatable {
    static let scale: CGFloat = 2
    private static let width = 620
    /// The sidebar's padding, in pixels.
    private static let margin = 40
    /// How far the ring of a field with the keyboard or a problem reaches past the field (`LintelFieldFrame`, 2 points).
    private static let ring = 4
    /// A run of empty rows longer than this separates a block from the rest (the gaps inside a block are smaller).
    private static let gap = 48

    private var lines: [[UInt32]]
    private let background: UInt32

    var height: Int { lines.count }

    @MainActor init(of host: NSView) throws {
        let size = host.bounds.size
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * Self.scale),
                pixelsHigh: Int(size.height * Self.scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        let data = try #require(bitmap.bitmapData)
        let stride = bitmap.bytesPerRow
        lines = (0..<bitmap.pixelsHigh).map { y in
            data.advanced(by: y * stride).withMemoryRebound(to: UInt32.self, capacity: Self.width) {
                Array(UnsafeBufferPointer(start: $0, count: Self.width))
            }
        }
        background = lines[2][2]
    }

    func rows(from start: Int, count: Int) -> [[UInt32]] {
        guard start >= 0, count >= 0, start + count <= lines.count else { return [] }
        return Array(lines[start..<start + count])
    }

    /// Two blocks that differ by no more than the rounding of a half point (two levels of a channel); a letter cut,
    /// moved or replaced by an ellipsis differs by far more.
    static func alike(_ a: [[UInt32]], _ b: [[UInt32]]) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        return zip(a, b).allSatisfy { first, second in
            zip(first, second).allSatisfy { one, other in
                stride(from: 0, to: 32, by: 8).allSatisfy {
                    abs(Int((one >> $0) & 0xff) - Int((other >> $0) & 0xff)) <= 2
                }
            }
        }
    }

    private func isEmpty(_ y: Int) -> Bool { lines[y].allSatisfy { $0 == background } }

    /// What is drawn inside the 20 point padding, the ring around a field aside.
    func marginProblems() -> [String] {
        var problems: [String] = []
        if (0..<Self.margin).contains(where: { !isEmpty($0) }) { problems.append("top") }
        if (height - Self.margin..<height).contains(where: { !isEmpty($0) }) { problems.append("bottom") }
        let (left, right) = (Self.margin - Self.ring, Self.width - Self.margin + Self.ring)
        if lines.contains(where: { $0[..<left].contains { $0 != background } }) { problems.append("left") }
        if lines.contains(where: { $0[right...].contains { $0 != background } }) { problems.append("right") }
        return problems
    }

    /// A hairline across the column (inside its 20 point padding) in the last point above `row`.
    func hasLine(endingAt row: Int) -> Bool {
        (row - Int(Self.scale)..<row).allSatisfy { y in
            lines.indices.contains(y)
                && lines[y][Self.margin..<Self.width - Self.margin].allSatisfy { $0 != background }
        }
    }

    /// From the bottom edge up to the first long empty run above what is drawn there.
    func bottomBlockHeight() -> Int {
        var empty = 0
        var top: Int?
        for y in stride(from: height - 1, through: 0, by: -1) {
            if isEmpty(y) {
                empty += 1
                if let top, empty > Self.gap { return height - top }
            } else {
                empty = 0
                top = y
            }
        }
        return 0
    }

    /// From `start` down to the last drawn row before a long empty run.
    func blockHeight(from start: Int) -> Int {
        var empty = 0
        var end = start
        for y in start..<height {
            if isEmpty(y) {
                empty += 1
                if empty > Self.gap { break }
            } else {
                empty = 0
                end = y + 1
            }
        }
        return end - start
    }
}
#endif
