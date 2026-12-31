import Foundation
import LintelKit
import Synchronization
import Testing

@testable import MeetingsPlugin

/// The app ends between two writes of "the information was on screen": after the next start nothing that ended before
/// the information goes by itself, and nothing is left that could never be stored.
@MainActor
@Suite struct ActionsNoticeCutShortTests {
    /// Keeps the first `writes` changes and loses every later one.
    private final class EndingStore: SettingsStore {
        private let store: any SettingsStore
        private let left: Mutex<Int>

        init(_ store: any SettingsStore, writes: Int) {
            self.store = store
            left = Mutex(writes)
        }

        func value(forKey key: String) -> SettingValue? { store.value(forKey: key) }

        func setValue(_ value: SettingValue?, forKey key: String) {
            let isKept = left.withLock { left in
                defer { left -= 1 }
                return left > 0
            }
            if isKept { store.setValue(value, forKey: key) }
        }
    }

    @Test(arguments: [1, 2])
    func cutShortNothingFromBeforeTheInformationGoes(writes: Int) async throws {
        var settings = FollowRig.earlier
        let since = Date().addingTimeInterval(-100 * 3600)
        settings["plugins.meetings.notesActionsSince"] = .integer(Int(since.timeIntervalSince1970 * 1000))
        let rig = try await FollowRig(settings)
        let id = try await rig.meeting(endedAt: Date().addingTimeInterval(-3600))
        let key = try rig.key(id)

        let cut = EndingStore(rig.harness.settings, writes: writes)
        MeetingsSettings(PluginSettings(pluginID: rig.harness.context.settings.pluginID, store: cut))
            .recordActionsNoticeShown(waited: 0)
        try await rig.restart()
        await rig.plugin.actions.writerChanged()
        await rig.settle()

        #expect(rig.actionRuns == 0)
        #expect(try rig.store.actionsStatus(of: id) == .needsWriter)
        if writes == 1 {
            // Only the moment is stored: the information comes again.
            #expect(await rig.source.searchNotice() == .anthropic)
        } else {
            // The consent is stored too, and the meeting of before waits for its click.
            #expect(await rig.source.searchNotice() == nil)
            #expect(await rig.source.searchWait(for: key) == .olderThanAutomaticSearch)
            #expect(await rig.source.searchOffer(for: key) == .anthropic)
        }
        await rig.stop()
    }
}
