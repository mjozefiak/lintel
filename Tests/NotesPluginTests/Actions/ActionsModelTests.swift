import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import NotesPlugin

/// The Actions tab of the previewed meeting (LIN-59), over a scripted source and a test clock.
@MainActor
struct ActionsRig {
    /// The addresses the model asked the system to open.
    final class Opened {
        var urls: [URL] = []
        var copied: [String] = []
    }
    /// Where the model asked to go in Settings: a route, or the plugin's own "open Settings".
    final class Settings {
        var routes: [WorkspaceRoute] = []
        var plain = 0
        var takesRoutes = true
    }
    let settings = Settings()
    private let box = Opened()
    var opened: [URL] { box.urls }
    var copied: [String] { box.copied }
    let source = ScriptedActionSource()
    let clock = TestClock()
    let model: ActionsModel

    init(connectors: any ActionConnectors = NoConnectors()) {
        let source = source
        let clock = clock
        let box = box
        var ports = ActionsModel.Ports(sources: { [source] }, clock: clock, now: clock.date())
        ports.connectors = connectors
        ports.openURL = { box.urls.append($0) }
        ports.copyText = { box.copied.append($0) }
        let settings = settings
        ports.openSettings = { settings.plain += 1 }
        ports.openRoute = { route in
            settings.routes.append(route)
            return settings.takesRoutes
        }
        model = ActionsModel(ports: ports)
    }

    /// Follows the note as the section's task does, and returns once its actions were read.
    func follow(_ note: NoteKey) async -> Task<Void, Never> {
        let task = Task { await model.follow(note) }
        await waitUntil { model.loadedNote == note }
        return task
    }
}

@MainActor
@Suite("Notes: the Actions tab of a meeting", .timeLimit(.minutes(1)))
struct ActionsModelTests {
    @Test("a meeting nobody looked at has no Actions tab")
    func noTabWithoutDetection() async {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: ActionDetectionStatus.none)
        let task = await rig.follow(ActionCards.note)
        #expect(rig.model.previewActions(for: ActionCards.note) == nil)
        task.cancel()
    }

    @Test("without an action source, as while the release gate is closed, a meeting has no Actions tab")
    func noSourceNoTab() async {
        let model = ActionsModel(ports: ActionsModel.Ports())
        await model.follow(ActionCards.note)
        #expect(model.previewActions(for: ActionCards.note) == nil)
    }

    @Test("a meeting with actions has the tab, still opens on Notes, and nothing is marked seen until the tab opens")
    func notesFirst() async throws {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail(), ActionCards.event()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        let tab = try #require(rig.model.previewActions(for: ActionCards.note))
        #expect(!tab.isSelected)
        #expect(rig.source.seen.isEmpty)

        await rig.model.selectTab(true)?.value
        #expect(rig.model.previewActions(for: ActionCards.note)?.isSelected == true)
        #expect(rig.source.seen == [ActionCards.note])
        #expect(rig.model.content.openKey == ActionCards.key("mail"))
        task.cancel()
    }

    @Test("switching the note while its actions are read shows no cards of the other one")
    func switchDuringRead() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail()], for: ActionCards.note)
        rig.source.put([ActionCards.event("b", note: ActionCards.other)], for: ActionCards.other)
        let gate = Gate()
        gate.hold(next: 1)
        rig.source.readGate = gate

        let first = Task { await rig.model.follow(ActionCards.note) }
        await gate.held.wait(atLeast: 1)
        first.cancel()
        let second = await rig.follow(ActionCards.other)
        #expect(rig.model.items.map(\.key) == [ActionCards.key("b")])

        gate.release()
        await first.value
        #expect(rig.model.items.map(\.key) == [ActionCards.key("b")])
        #expect(rig.model.note == ActionCards.other)
        second.cancel()
    }

    @Test("a followed note has one subscription, and it ends with the note")
    func oneSubscription() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        #expect(rig.source.subscribed.count == 1)

        rig.source.put([ActionCards.event()], for: ActionCards.note)
        rig.source.announce()
        await waitUntil { rig.model.items.first?.key == ActionCards.key("event") }
        #expect(rig.source.subscribed.count == 1)

        task.cancel()
        await task.value
        await rig.source.unsubscribed.wait(atLeast: 1)
    }

    @Test("cards that arrive while their tab is on screen are seen at once, so the menu bar dot does not light")
    func seenAsTheyArrive() async {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: .finding)
        let task = await rig.follow(ActionCards.note)
        rig.model.isOnScreen = true
        await rig.model.selectTab(true)?.value
        #expect(rig.source.seen == [ActionCards.note])

        rig.source.put([ActionCards.mail()], for: ActionCards.note)
        rig.source.announce()
        await rig.source.marked.wait(atLeast: 2)

        // A change of the same cards says nothing again; one more card does.
        await rig.model.reload()
        await Task { @MainActor in }.value
        #expect(rig.source.seen.count == 2)
        rig.source.put([ActionCards.mail(), ActionCards.event()], for: ActionCards.note)
        rig.source.announce()
        await rig.source.marked.wait(atLeast: 3)
        task.cancel()
    }

    @Test("cards that arrive while the window is closed are seen when it is back, and none is seen on Notes")
    func notSeenOffScreen() async {
        let rig = ActionsRig()
        rig.source.put([], for: ActionCards.note, status: .finding)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value

        rig.source.put([ActionCards.mail()], for: ActionCards.note)
        await rig.model.reload()
        await Task { @MainActor in }.value
        #expect(rig.source.seen.count == 1)
        rig.model.isOnScreen = true
        await rig.source.marked.wait(atLeast: 2)

        rig.model.selectTab(false)
        rig.source.put([ActionCards.mail(), ActionCards.event()], for: ActionCards.note)
        await rig.model.reload()
        await Task { @MainActor in }.value
        #expect(rig.source.seen.count == 2)
        task.cancel()
    }

    @Test("the tab chosen for one meeting is not chosen for the next")
    func tabResetsWithTheNote() async {
        let rig = ActionsRig()
        rig.source.put([ActionCards.mail()], for: ActionCards.note)
        rig.source.put([ActionCards.event("b", note: ActionCards.other)], for: ActionCards.other)
        let first = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        first.cancel()
        let second = await rig.follow(ActionCards.other)
        #expect(!rig.model.isTabSelected)
        second.cancel()
    }
}
