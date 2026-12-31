import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The magnifying glass of the explorer's search field puts the cursor in the field (left over from LIN-144 part 1).
/// The click is an event sent to the test's own off-screen panel; nothing on the screen is touched.
@MainActor
@Suite("Notes: the search field's magnifying glass")
struct ExplorerSearchFocusTests {
    /// Says it has the keyboard, which SwiftUI's tap gesture needs, without taking it from anyone.
    private final class KeyPanel: OffScreenPanel {
        override var canBecomeKey: Bool { true }
    }

    private func model() -> NotesWorkspaceModel {
        let (stream, _) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        return NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: SourceBox([ScriptedNoteSource("meetings", items: [])])),
                pasteboard: RecordingPasteboard(), saver: ScriptedSaver(), sourceSetChanges: { stream }))
    }

    /// One half of a click, sent to the panel itself.
    private func send(_ type: NSEvent.EventType, to window: NSWindow, at point: NSPoint) {
        if let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        {
            window.sendEvent(event)
        }
    }

    private func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }

    @Test func aClickOnTheGlassPutsTheCursorInTheField() async {
        let size = NSSize(width: 300, height: 60)
        let panel = KeyPanel(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let content = NSHostingView(
            rootView: ExplorerSearchField(model: model()).frame(width: size.width, height: size.height))
        panel.contentView = content
        panel.showAsKey()
        // AppKit may give a new key window's first field the cursor, so it is taken away once the field is there.
        await pollUntil("the field to be laid out") { textField(in: content) != nil }
        panel.makeFirstResponder(nil)
        #expect(!(panel.firstResponder is NSText), "the field has the cursor before any click")

        // The glass sits 10 pt of outer margin and 12 pt of padding from the left, in the middle of the row.
        let glass = NSPoint(x: 29, y: size.height / 2)
        await pollUntil("the field to take the cursor") {
            if panel.firstResponder is NSText { return true }
            // SwiftUI has a turn after each half of the click; a click that comes before the gesture is installed, or
            // while another window has the keyboard, is simply made again.
            await SharedMouse.hold {
                panel.takeKey()
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    send(type, to: panel, at: glass)
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            return panel.firstResponder is NSText
        }
    }

    /// A view that reports a height of its own, as a field does.
    private struct Tall: NSViewRepresentable {
        final class Box: NSView {
            var height: CGFloat = 0
            override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }
        }

        let height: CGFloat

        func makeNSView(context: Context) -> Box {
            let box = Box()
            box.height = height
            box.setContentHuggingPriority(.required, for: .vertical)
            box.setContentCompressionResistancePriority(.required, for: .vertical)
            return box
        }

        func updateNSView(_ view: Box, context: Context) {}
    }

    private func box(in view: NSView) -> Tall.Box? {
        if let box = view as? Tall.Box { return box }
        return view.subviews.lazy.compactMap { box(in: $0) }.first
    }

    /// Where the top of a view of `height` points stands, from the top of its 40 pt row.
    private func top(ofHeight height: CGFloat) async throws -> (top: CGFloat, height: CGFloat) {
        _ = NSApplication.shared
        let size = NSSize(width: 100, height: 40)
        let content = NSHostingView(
            rootView: Tall(height: height).lineFieldSlot(15.1, field: 15)
                .frame(width: size.width, height: size.height, alignment: .top))
        content.frame = NSRect(origin: .zero, size: size)
        content.layoutSubtreeIfNeeded()
        await pollUntil("the view to be laid out") { (box(in: content)?.frame.height ?? 0) > 0 }
        let found = try #require(box(in: content))
        let frame = found.convert(found.bounds, to: content)
        return (content.isFlipped ? frame.minY : size.height - frame.maxY, frame.height)
    }

    @Test("the words of the field stay in place whatever height the field reports")
    func aTallFieldStartsWhereAOneLineFieldDoes() async throws {
        let usual = try await top(ofHeight: 15)
        let tall = try await top(ofHeight: 29)
        #expect(tall.height == 29, "the view did not take its own height: \(tall.height)")
        #expect(abs(usual.top - tall.top) < 0.5, "usual \(usual.top), tall \(tall.top)")
    }

    @Test("the slot counts with the height AppKit gives a field in the row's font", arguments: TextSize.allCases)
    func theFontGivesTheFieldsHeight(_ textSize: TextSize) {
        _ = NSApplication.shared
        let field = NSTextField(string: "X")
        field.isBordered = false
        field.isBezeled = false
        field.font = textSize.nsFont(.callout)
        #expect(ExplorerSearchField.fieldHeight(textSize) == field.intrinsicContentSize.height)
    }

    /// The keys that are not text do in the search field what they did: ↓ leaves the list where it is, Return does
    /// nothing, Esc ends the search.
    @Test func theKeysOfALongQuery() async throws {
        let long = "orchard release checklist demo build pricing page onboarding follow up with the whole team"
        let (stream, _) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let notes = ["one", "two"].map {
            NoteSummary(
                id: NoteKey(pluginID: "meetings", id: $0), kind: .meeting, title: long,
                startedAt: Date(timeIntervalSince1970: 0))
        }
        let model = NotesWorkspaceModel(
            environment: NotesWorkspaceModel.Environment(
                library: NoteLibrary(box: SourceBox([ScriptedNoteSource("meetings", items: notes)])),
                pasteboard: RecordingPasteboard(), saver: ScriptedSaver(), sourceSetChanges: { stream }))
        model.searchText = long
        await model.runSearch()
        let selected = model.explorer.selection
        let asked = model.listFocusRequests
        let size = NSSize(width: 220, height: 60)
        let panel = KeyPanel(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let content = NSHostingView(
            rootView: ExplorerSearchField(model: model).frame(width: size.width, height: size.height))
        panel.contentView = content
        panel.showAsKey()
        await pollUntil("the field to be laid out") { textField(in: content) != nil }
        let field = try #require(textField(in: content))
        // The cursor is put there as a user does it, with the glass, so SwiftUI knows the field has the focus.
        panel.makeFirstResponder(nil)
        let glass = NSPoint(x: 29, y: size.height / 2)
        await pollUntil("the field to take the cursor") {
            if panel.firstResponder is NSText { return true }
            await SharedMouse.hold {
                panel.takeKey()
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    send(type, to: panel, at: glass)
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            return panel.firstResponder is NSText
        }
        let editor = try #require(field.currentEditor())
        editor.selectedRange = NSRange(location: 0, length: 0)
        func press(_ code: UInt16, _ characters: String) {
            if let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            {
                panel.sendEvent(event)
            }
        }

        press(125, "\u{F701}")
        #expect(editor.selectedRange.location == (long as NSString).length, "↓ goes to the end of the one line")
        #expect(model.explorer.selection == selected)
        #expect(model.listFocusRequests == asked)
        #expect(model.searchText == long)

        press(36, "\r")
        #expect(model.searchText == long)
        #expect(model.explorer.selection == selected)
        #expect(model.listFocusRequests == asked)
        #expect(model.openedID == nil)

        press(53, "\u{1b}")
        await pollUntil("Esc to end the search") { model.searchText.isEmpty && !model.isSearching }
    }
}
