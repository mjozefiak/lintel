import LintelKit
import Testing

@testable import NotesPlugin

/// `--qa-setting plugins.notes.qaStartNumbers=week` (`docs/qa.md`): invented numbers, always under the label.
@MainActor
@Suite("Start: sample numbers for QA")
struct StartSampleDataTests {
    @Test func onlyTheSettingBringsInventedNumbersAndTheLabel() async {
        let plain = NotesPlugin(context: makeStartContext())
        #expect(plain.startModel.environment.activitySources().isEmpty)
        #expect(!plain.startHost.showsSampleData)

        let context = makeStartContext()
        context.settings.set("week", for: NotesSettingsKey.qaStartNumbers)
        let sample = NotesPlugin(context: context)
        #expect(sample.startHost.showsSampleData)
        await sample.startModel.load()
        #expect(sample.startModel.numbers.value.flatMap({ $0 })?.bars.count == 30)
    }

    /// Debug builds too: without the setting, or with a value Lintel does not know, there is no invented source, no
    /// label and no row of numbers; wherever there is invented data, the label stands with it.
    @Test(arguments: [nil, "", "1", "yes", "week"])
    func theLabelAndTheInventedDataComeTogether(value: String?) async {
        let context = makeStartContext()
        if let value { context.settings.set(value, for: NotesSettingsKey.qaStartNumbers) }
        let plugin = NotesPlugin(context: context)
        await plugin.startModel.load()
        let invented = !plugin.startModel.environment.activitySources().isEmpty
        #expect(invented == (value == "week"))
        #expect(plugin.startHost.showsSampleData == invented)
        #expect((plugin.startModel.numbers != .ready(nil)) == invented)
    }

    /// The invented actions: the same label, seven that wait, none, or a source that cannot be read; no other value
    /// brings them. They are the source Start reads, never the meetings' own.
    @Test(arguments: [nil, "yes", "waiting", "done", "failed"])
    func theInventedActionsComeWithTheLabel(value: String?) async {
        let context = makeStartContext()
        if let value { context.settings.set(value, for: NotesSettingsKey.qaStartActions) }
        let plugin = NotesPlugin(context: context)
        await plugin.startModel.load()
        let invented = ["waiting", "done", "failed"].contains(value)
        #expect(plugin.startModel.environment.actionSources().isEmpty == !invented)
        #expect(plugin.startHost.showsSampleData == invented)
        switch value {
        case "waiting":
            #expect(plugin.startModel.listedActions.count == 3)
            #expect(plugin.startModel.actions.value.flatMap({ $0 })?.total == 7)
        case "done": #expect(plugin.startModel.isAllReviewed)
        case "failed": #expect(plugin.startModel.actions.isFailed)
        default: #expect(plugin.startModel.actions == .ready(nil))
        }
    }
}
