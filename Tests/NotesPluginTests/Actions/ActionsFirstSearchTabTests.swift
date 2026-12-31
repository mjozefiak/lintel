import AppKit
import LintelKit
import SwiftUI
import Testing

@testable import NotesPlugin

/// The tab of a meeting nobody searched: `detectionStatus` says `none` and the source offers one click.
@MainActor
@Suite("Notes: a meeting nobody searched", .serialized, .timeLimit(.minutes(1)))
struct ActionsFirstSearchTabTests {
    private func rig(_ first: ActionFirstSearch?) -> ActionsRig {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: ActionDetectionStatus.none)
        rig.source.first = first
        return rig
    }

    /// Which of the tab's two clicks a press went to.
    private final class Pressed {
        var first: [ActionAssistant?] = []
        var retries = 0
    }

    /// What VoiceOver reads of the tab, in a window that is never shown; `press` presses the button of that name.
    private func drawn(
        _ rig: ActionsRig, press: String? = nil, pressed: Pressed = Pressed()
    ) -> (buttons: [String], texts: [String]) {
        _ = NSApplication.shared
        func assistive(_ on: Bool) {
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
                with: "AXEnhancedUserInterface" as NSString)
        }
        assistive(true)
        let size = NSSize(width: 600, height: 900)
        var handlers = rig.model.handlers()
        handlers.findFirstActions = { pressed.first.append($0) }
        handlers.retryDetection = { pressed.retries += 1 }
        let host = NSHostingView(rootView: ActionsTabView(content: rig.model.content, handlers: handlers))
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
            assistive(false)
        }
        let elements = StartElement(object: host).andBelow
        let buttons = elements.filter { $0.role == "AXButton" }
        if let press { buttons.first { $0.names.contains(press) }?.press() }
        return (buttons.flatMap(\.names), elements.filter { $0.role == "AXStaticText" }.flatMap(\.names))
    }

    @Test("the tab is there, the meeting opens on Notes, and going to the tab asks for nothing and writes nothing")
    func theTabIsThereAndChoosingItDoesNothing() async {
        let rig = rig(ActionFirstSearch(assistant: .anthropic))
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }
        #expect(rig.model.offersTab(for: ActionCards.note))
        #expect(!rig.model.isTabSelected)

        await rig.model.selectTab(true)?.value
        rig.model.isOnScreen = true
        await rig.model.reload()

        #expect(rig.model.isTabSelected)
        #expect(rig.source.calls.isEmpty)
        #expect(rig.source.seen.isEmpty)
    }

    @Test(
        "the button is Find Actions whoever looks, and the click names them",
        arguments: [ActionAssistant.anthropic, .server, nil])
    func oneClickNamesWhoWasOffered(assistant: ActionAssistant?) async {
        let rig = rig(ActionFirstSearch(assistant: assistant))
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        let pressed = Pressed()
        let tab = drawn(rig, press: "Find Actions", pressed: pressed)
        #expect(tab.buttons.contains("Find Actions"), "\(tab.buttons)")
        #expect(pressed.first == [assistant] && pressed.retries == 0)

        await rig.model.findFirstActions(with: assistant)?.value
        #expect(rig.source.calls == [.findFirstActions(ActionCards.note, assistant)])
    }

    @Test(
        "the reason stands only when the source gives one",
        arguments: [ActionSearchWait.olderThanChoice, .olderThanAutomaticSearch, nil])
    func theReasonIsTheSources(wait: ActionSearchWait?) async {
        let rig = rig(ActionFirstSearch(assistant: .anthropic))
        rig.source.wait = wait
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        #expect(rig.model.content.searchWait == wait)
        let texts = drawn(rig).texts.joined(separator: " ")
        #expect(texts.contains("older than your choice") == (wait == .olderThanChoice), "\(texts)")
        #expect(texts.contains("before Lintel started looking") == (wait == .olderThanAutomaticSearch), "\(texts)")
    }

    @Test("a search that waits for its turn keeps the tab and draws no button for it")
    func underWayThereIsNoButton() async {
        let rig = rig(ActionFirstSearch(assistant: .anthropic, isUnderWay: true))
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        #expect(rig.model.offersTab(for: ActionCards.note))
        let buttons = drawn(rig).buttons
        #expect(!buttons.contains("Find Actions"), "\(buttons)")
    }

    @Test("an interrupted search reads as before and its click tries again")
    func interruptedIsAsItWas() async {
        let rig = rig(ActionFirstSearch(assistant: .anthropic))
        rig.source.interrupted = true
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        #expect(rig.model.content.firstSearch == nil)
        let pressed = Pressed()
        _ = drawn(rig, press: "Find Actions", pressed: pressed)
        #expect(pressed.retries == 1 && pressed.first.isEmpty)
    }

    @Test("an offer that is taken back takes the tab with it, and nothing offered means no tab")
    func theOfferGoesWithTheTab() async {
        let rig = rig(ActionFirstSearch(assistant: .anthropic))
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }

        rig.source.first = nil
        rig.source.announce()
        await waitUntil { !rig.model.offersTab(for: ActionCards.note) }

        rig.source.first = ActionFirstSearch(assistant: .server)
        rig.source.announce()
        await waitUntil { rig.model.offersTab(for: ActionCards.note) }
    }

    /// The status is read before the offer: a search that starts in between has neither.
    @Test("a search that starts while the note is read does not take the tab away for a moment")
    func aStartDuringTheReadIsReadAgain() async {
        let rig = rig(ActionFirstSearch(assistant: .anthropic))
        let following = await rig.follow(ActionCards.note)
        defer { following.cancel() }
        let gate = Gate()
        gate.hold()
        rig.source.readGate = gate
        let read = Task { await rig.model.reload() }
        await gate.held.wait(atLeast: 1)

        // The search has started: no offer, and the status says so. Nothing has announced it yet.
        rig.source.first = nil
        rig.source.put([], for: ActionCards.note, status: .finding)
        rig.source.readGate = nil
        gate.release()
        await read.value

        #expect(rig.model.status == .finding)
        #expect(rig.model.offersTab(for: ActionCards.note))
    }
}
