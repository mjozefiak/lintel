import Foundation
import LintelKit
import LintelSpeech
import Testing

@testable import LintelApp

/// The row of the actions model in Settings → Models: when it is there, what uses it and what the question before its
/// removal says.
@MainActor
@Suite struct ActionsModelRowTests {
    private static let id = LLMModelCatalog.actionsModel.id
    private static let actions = CatalogModel(
        id: id, title: "Actions model", kind: .llm, bytes: 500, residentBytes: 1, onDemand: true)
    private static let notes = CatalogModel(id: "notes", title: "Notes model", kind: .llm, bytes: 300)

    private static func meetings(
        chosen: Bool, inUse: @escaping @Sendable () async -> Bool = { false }
    ) -> ModelsPaneModel.PluginUsages {
        ModelsPaneModel.PluginUsages(
            pluginID: "meetings", pluginName: "Meetings", isEnabled: true,
            usages: [
                ModelUsage(
                    packageID: id, kind: .llm, role: "Meeting actions", isRequired: false, isSelected: chosen,
                    isInUse: inUse)
            ])
    }

    private func inventory(_ state: InventoryState) -> FakeInventory {
        let inventory = FakeInventory([Self.notes, Self.actions])
        inventory.states[Self.id] = state
        return inventory
    }

    @Test func theRowIsHiddenUntilAFeatureNamesTheModelOrItIsOnDisk() async {
        let model = ModelsPaneModel(inventory: inventory(.missing), usages: { [] })
        await model.refresh()
        #expect(model.rows.map(\.id) == ["notes"])
    }

    @Test(arguments: [InventoryState.installed, .partial(bytes: 100)])
    func aModelOnDiskHasARowWithNoFeatureNamingIt(state: InventoryState) async {
        let model = ModelsPaneModel(inventory: inventory(state), usages: { [] })
        await model.refresh()
        #expect(model.rows.map(\.id) == ["notes", Self.id])
    }

    @Test func aFeatureThatNamesItBringsTheRowAndTheChipFollowsTheChoice() async {
        let chosen = ModelsPaneModel(inventory: inventory(.missing), usages: { [Self.meetings(chosen: true)] })
        await chosen.refresh()
        #expect(chosen.rows.first { $0.id == Self.id }?.usedBy.map(\.label) == ["Meetings"])
        #expect(chosen.neededIDs.isEmpty, "never a needed model")

        let other = ModelsPaneModel(inventory: inventory(.missing), usages: { [Self.meetings(chosen: false)] })
        await other.refresh()
        #expect(other.rows.first { $0.id == Self.id }?.usedBy.isEmpty == true)
    }

    @Test func aModelInUseIsNotRemoved() async {
        let inventory = inventory(.installed)
        let model = ModelsPaneModel(
            inventory: inventory, usages: { [Self.meetings(chosen: true, inUse: { true })] })
        await model.refresh()
        await model.remove(Self.id)
        let row = model.rows.first { $0.id == Self.id }
        #expect(row?.isInstalled == true)
        #expect(row?.errorMessage == ModelsPaneModel.inUseMessage)
        #expect(!inventory.log.contains { $0.hasPrefix("delete:") })
    }

    @Test func theQuestionSaysThereWillBeNoNewActionsWhileTheModelFindsThem() async {
        let model = ModelsPaneModel(inventory: inventory(.installed), usages: { [Self.meetings(chosen: true)] })
        await model.refresh()
        model.requestRemoval(Self.id)
        #expect(String(localized: model.removalConfirmation.prompt) == "Remove Actions model?")
        #expect(
            String(localized: model.removalConfirmation.detail)
                == "Without this model, Lintel won’t find new actions. You can download it again in Settings → Meetings."
        )
    }

    @Test func theQuestionSaysItDoesNotComeBackByItselfWhileAnotherWriterIsChosen() async {
        let model = ModelsPaneModel(inventory: inventory(.installed), usages: { [Self.meetings(chosen: false)] })
        await model.refresh()
        model.requestRemoval(Self.id)
        #expect(
            String(localized: model.removalConfirmation.detail)
                == "The model won’t download again by itself. You can download it again in Settings → Meetings.")
    }

    /// The choice can change between the pane's appearing and the click on Remove.
    @Test func theQuestionReadsTheChoiceAtTheClick() async {
        let chosen = Box(false)
        let model = ModelsPaneModel(
            inventory: inventory(.installed), usages: { [Self.meetings(chosen: chosen.value)] })
        await model.refresh()
        chosen.value = true
        model.requestRemoval(Self.id)
        #expect(String(localized: model.removalConfirmation.detail).hasPrefix("Without this model"))
    }

    @Test func anotherModelKeepsItsOwnQuestion() async {
        let model = ModelsPaneModel(inventory: inventory(.installed), usages: { [Self.meetings(chosen: true)] })
        await model.refresh()
        model.requestRemoval(Self.notes.id)
        #expect(
            String(localized: model.removalConfirmation.detail)
                == "This model is shared with other Lintel features. It will be downloaded again the next time one of them needs it."
        )
    }

    @Test func thePolishWords() throws {
        var url = URL(filePath: #filePath).deletingLastPathComponent()
        while url.path != "/", !FileManager.default.fileExists(atPath: url.appending(path: "Package.swift").path) {
            url = url.deletingLastPathComponent()
        }
        let data = try Data(contentsOf: url.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try JSONDecoder().decode(StringCatalogTests.Catalog.self, from: data)
        func polish(_ key: String) -> String? { catalog.strings[key]?.localizations?["pl"]?.stringUnit?.value }
        #expect(polish("Meeting actions") == "Akcje ze spotkań")
        #expect(
            polish(
                "Without this model, Lintel won’t find new actions. You can download it again in Settings → Meetings.")
                == "Bez tego modelu Lintel nie znajdzie nowych akcji. Pobierzesz go ponownie w Ustawieniach → Spotkania."
        )
        #expect(
            polish("The model won’t download again by itself. You can download it again in Settings → Meetings.")
                == "Model nie pobierze się sam. Pobierzesz go ponownie w Ustawieniach → Spotkania.")
        #expect(
            polish("The model is ready, but %@ still finds the actions. To change that, click “%@”.")
                == "Model jest gotowy, ale akcji nadal szuka %1$@. Żeby to zmienić, kliknij „%2$@”.")
        #expect(polish("Use This Mac") == "Użyj tego Maca", "the name the sentence quotes")
    }
}
