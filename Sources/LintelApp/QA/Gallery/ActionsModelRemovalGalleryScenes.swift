#if DEBUG
import LintelSpeech
import LintelUI
import SwiftUI

/// DEBUG only: the question before the actions model is removed in Settings → Models, in the real `ConfirmSheet` with
/// the words of `ModelsPaneModel`. No file is looked at and nothing is removed.
@MainActor enum ActionsModelRemovalGallery {
    static let sceneID = "settings.models.remove-actions-model"

    static var scene: GalleryScene {
        GalleryScene(
            id: sceneID, title: "Settings → Models → removing the actions model",
            states: [
                state("chosen", "The model finds the actions: without it Lintel finds no new ones.", isChosen: true),
                state(
                    "other", "Another writer finds the actions: the model does not come back by itself.",
                    isChosen: false),
            ])
    }

    private static func state(_ id: String, _ summary: String, isChosen: Bool) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .sheet(width: 380)) {
            let confirmation = ModelsPaneModel.actionsModelRemovalConfirmation(
                title: LLMModelCatalog.actionsModel.package.title, isChosen: isChosen)
            return AnyView(
                ConfirmSheet(
                    prompt: confirmation.prompt, detail: confirmation.detail,
                    confirmTitle: confirmation.confirmTitle, onConfirm: {}, onCancel: {}))
        }
    }
}
#endif
