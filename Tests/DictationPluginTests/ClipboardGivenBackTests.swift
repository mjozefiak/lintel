import Foundation
import LintelKit
import Testing
import os

@testable import DictationPlugin

private let transient = PasteboardRepresentation.transientMarkerType
private let concealed = PasteboardRepresentation.concealedMarkerType

/// Dictating gives back what was on the clipboard, also when Lintel itself put it there.
@MainActor
@Suite struct ClipboardGivenBackTests {
    /// What the user copied in another app: written past the client, so it is nobody's own write.
    private func userCopies(_ text: String, on rig: TextPasterTests.Rig, marker: String? = nil) {
        var values = ["public.utf8-plain-text": Data(text.utf8)]
        if let marker { values[marker] = Data() }
        rig.pasteboard.writeTypes(values)
    }

    /// Waits for a bounded time for `count` restores to be waiting; records it when a paste scheduled none.
    private func waiting(_ count: Int, on clock: GateClock) async {
        let end = ContinuousClock.now + .seconds(10)
        while clock.sleeping < count, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(clock.sleeping == count, "a paste scheduled no restore")
    }

    private func gated(_ rig: TextPasterTests.Rig, _ clock: GateClock) -> TextPaster {
        TextPaster(
            pasteboard: rig.pasteboard, events: rig.events, workspace: rig.workspace, permissions: rig.permissions,
            clock: clock, restoresClipboard: { true }, ownBundleID: "com.lintelapp.Lintel", modifiersHeld: { false },
            logger: Logger(subsystem: "com.lintelapp.tests", category: "dictation"))
    }

    @Test func aSecondDictationGivesBackWhatTheFirstGaveBack() async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        userCopies("X", on: rig)
        let paster = rig.paster()
        await paster.paste("a")
        await paster.pendingRestore?.value
        await paster.paste("b")
        await paster.pendingRestore?.value
        #expect(rig.pasteboard.string() == "X")
        // The same markers as after one dictation: the transient one, once.
        #expect(rig.pasteboard.types().filter { $0 == transient }.count == 1)
    }

    @Test func aSecondDictationBeforeTheFirstRestoreGivesTheOldClipboardBack() async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        userCopies("X", on: rig)
        let clock = GateClock()
        let paster = gated(rig, clock)
        await paster.paste("a")
        let first = paster.pendingRestore
        await waiting(1, on: clock)
        await paster.paste("b")
        await waiting(2, on: clock)
        clock.wakeOldest()
        await first?.value
        #expect(rig.pasteboard.string() == "b")
        clock.wakeOldest()
        await paster.pendingRestore?.value
        #expect(rig.pasteboard.string() == "X")
    }

    @Test func threeDictationsInARow() async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        userCopies("X", on: rig)
        let clock = GateClock()
        let paster = gated(rig, clock)
        var restores: [Task<Void, Never>] = []
        for (count, text) in ["a", "b", "c"].enumerated() {
            await paster.paste(text)
            if let restore = paster.pendingRestore { restores.append(restore) }
            await waiting(count + 1, on: clock)
        }
        for restore in restores {
            clock.wakeOldest()
            await restore.value
        }
        #expect(restores.count == 3)
        #expect(rig.pasteboard.string() == "X")
    }

    @Test func whatIsCopiedBetweenTwoDictationsStays() async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        userCopies("X", on: rig)
        let clock = GateClock()
        let paster = gated(rig, clock)
        await paster.paste("a")
        let first = paster.pendingRestore
        await waiting(1, on: clock)
        userCopies("Y", on: rig)
        await paster.paste("b")
        await waiting(2, on: clock)
        clock.wakeOldest()
        await first?.value
        clock.wakeOldest()
        await paster.pendingRestore?.value
        #expect(rig.pasteboard.string() == "Y")
    }

    @Test func aMarkedCopyMadeAfterADictationIsStillNotRead() async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        userCopies("X", on: rig)
        let paster = rig.paster()
        await paster.paste("a")
        await paster.pendingRestore?.value
        userCopies("hunter2", on: rig, marker: transient)
        let read = rig.pasteboard.requestedTypes
        await paster.paste("b")
        #expect(rig.pasteboard.requestedTypes == read, "a marked copy of another app was read")
        await paster.pendingRestore?.value
        #expect(rig.pasteboard.string() == "b")
    }

    @Test func aTextThatWasOnlyCopiedComesBackAfterTheNextDictation() async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        let paster = rig.paster()
        rig.permissions.states[.accessibility] = .denied
        await paster.paste("only copied")
        rig.permissions.states[.accessibility] = .granted
        await paster.paste("b")
        await paster.pendingRestore?.value
        #expect(rig.pasteboard.string() == "only copied")
    }

    @Test func whatLintelCopiedItselfComesBackWithItsMarkersAndStaysOnThisMac() async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        // "Copy Markdown" of a note.
        rig.pasteboard.write(
            [
                PasteboardItem(representations: [
                    PasteboardRepresentation(type: PasteboardRepresentation.plainTextType, data: Data("note".utf8)),
                    PasteboardRepresentation(type: transient, data: Data()),
                    PasteboardRepresentation(type: concealed, data: Data()),
                ])
            ], options: [.currentHostOnly])
        let paster = rig.paster()
        await paster.paste("a")
        await paster.pendingRestore?.value
        #expect(rig.pasteboard.string() == "note")
        #expect(rig.pasteboard.types().contains(concealed))
        #expect(rig.pasteboard.types().filter { $0 == transient }.count == 1)
        #expect(rig.pasteboard.ownWriteOptions() == [.currentHostOnly])
    }

    @Test func theDictatedTextStaysOnThisMac() async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        let paster = rig.paster()
        #expect(await paster.paste("pasted") == .pasted)
        #expect(rig.pasteboard.ownWriteOptions() == [.currentHostOnly])
    }

    /// Each reason a text is only copied: it stays on the clipboard, so this matters most there.
    @Test(arguments: [
        TextPaster.CopyReason.noAccessibility, .secureEventInput, .targetGone, .ownApp,
    ])
    func aTextThatIsOnlyCopiedStaysOnThisMac(reason: TextPaster.CopyReason) async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        switch reason {
        case .noAccessibility: rig.permissions.states[.accessibility] = .denied
        case .secureEventInput: rig.events.error = .secureEventInput
        case .targetGone: rig.workspace.frontmost = nil
        case .ownApp:
            rig.workspace.frontmost = RunningApplication(
                processIdentifier: 99, bundleIdentifier: "com.lintelapp.Lintel", name: "Lintel")
        }
        #expect(await rig.paster().paste("copied") == .copied(reason))
        #expect(rig.pasteboard.ownWriteOptions() == [.currentHostOnly])
    }

    @Test func whatTheUserCopiedComesBackWithNoRestriction() async {
        let rig = TextPasterTests.Rig()
        defer { rig.pasteboard.release() }
        userCopies("X", on: rig)
        let paster = rig.paster()
        await paster.paste("a")
        await paster.pendingRestore?.value
        #expect(rig.pasteboard.ownWriteOptions() == [])
    }
}
