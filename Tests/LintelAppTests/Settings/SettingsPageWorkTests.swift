import LintelKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelApp

/// One plugin's `onShow`: it ends when the test says, or when it is cancelled.
@MainActor
private final class FakeWork {
    let started = CountLatch()
    private(set) var ended = 0
    private(set) var cancelled = 0
    private var gate = Latch()

    var onShow: @MainActor @Sendable () async -> Void {
        { await self.run() }
    }

    func finish() {
        gate.open()
        gate = Latch()
    }

    private func run() async {
        let gate = gate
        started.increment()
        await gate.wait()
        if Task.isCancelled { cancelled += 1 }
        ended += 1
    }
}

@MainActor
@Suite struct SettingsPageWorkTests {
    private let one = FakeWork()
    private let two = FakeWork()
    private let work = SettingsPageWork()

    private func section(_ id: String, _ page: SettingsPageID, _ fake: FakeWork) -> SettingsSection {
        SettingsSection(id: id, page: page, group: .dictate, order: 0, rows: [], onShow: fake.onShow) {
            AnyView(EmptyView())
        }
    }

    /// Plugin "one" has two sections on the first page and one on the second; "two" only on the first.
    private var pages: SettingsPages {
        SettingsPages(plugins: [
            .init(
                id: "one",
                sections: [
                    section("one.first", .dictation, one), section("one.second", .dictation, one),
                    section("one.third", .models, one),
                ]),
            .init(id: "two", sections: [section("two.first", .dictation, two)]),
        ])
    }

    private func show(_ page: SettingsPageID, inactive: Set<String> = []) {
        work.show(pages.shownPage(page)) { !inactive.contains($0) }
    }

    @Test func aPageRunsEachActivePluginOnce() async {
        #expect(pages.shownPage(.dictation).work.map(\.plugin) == ["one", "two"])
        show(.dictation)
        show(.dictation)
        await one.started.wait(atLeast: 1)
        await two.started.wait(atLeast: 1)
        one.finish()
        two.finish()
        await work.settled()
        // Shown again while it stays open: nothing runs again.
        show(.dictation)
        await work.settled()
        #expect(one.started.count == 1)
        #expect(two.started.count == 1)
        #expect(one.cancelled == 0)
    }

    @Test func aPluginThatIsNotActiveRunsNothingUntilItIs() async {
        show(.dictation, inactive: ["two"])
        await one.started.wait(atLeast: 1)
        one.finish()
        await work.settled()
        #expect(two.started.count == 0)
        show(.dictation)
        await two.started.wait(atLeast: 1)
        two.finish()
        await work.settled()
        #expect(one.started.count == 1)
        #expect(two.started.count == 1)
    }

    @Test func switchingQuicklyKeepsTheRunOfAPluginOnBothPages() async {
        show(.dictation)
        await one.started.wait(atLeast: 1)
        await two.started.wait(atLeast: 1)
        show(.models)
        show(.dictation)
        show(.models)
        one.finish()
        await work.settled()
        #expect(one.started.count == 1)
        #expect(one.cancelled == 0)
        // "two" is not on the last page: it was cancelled, and its next run waited for that.
        #expect(two.cancelled == two.started.count)
    }

    @Test func aPageOpenedAgainRunsAgain() async {
        show(.dictation)
        await one.started.wait(atLeast: 1)
        one.finish()
        two.finish()
        await work.settled()
        show(.models)
        await one.started.wait(atLeast: 2)
        one.finish()
        await work.settled()
        #expect(one.started.count == 2)
    }

    @Test func closingCancelsAndTheNextOpeningStartsOver() async {
        show(.models)
        await one.started.wait(atLeast: 1)
        work.close()
        await work.settled()
        #expect(one.cancelled == 1)
        #expect(one.ended == 1)
        show(.models)
        await one.started.wait(atLeast: 2)
        one.finish()
        await work.settled()
        #expect(one.cancelled == 1)
        #expect(one.ended == 2)
    }
}
