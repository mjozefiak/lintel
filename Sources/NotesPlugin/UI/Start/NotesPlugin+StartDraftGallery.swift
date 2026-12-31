#if DEBUG
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the design gallery scene of "Open as Draft" on Start (LIN-146): a mail that can only be a draft, the
/// same card once its draft opened, one whose draft did not open, and a mail where nobody or only one of two in "To"
/// has an address. 544 pt and 660 pt are the section in a window 600 pt and 880 pt wide.
extension StartGallery {
    static var draft: GalleryScene {
        let small = GalleryPresentation.window(width: 544, height: 700)
        let large = GalleryPresentation.window(width: 660, height: 700)
        func state(
            _ id: String, _ summary: String, _ step: StartGalleryDraft, _ presentation: GalleryPresentation
        ) -> GalleryState {
            GalleryState(id: id, summary: summary, presentation: presentation, variants: GalleryVariant.ciSubset) {
                AnyView(StartGalleryCase(draft: step).view())
            }
        }
        return GalleryScene(
            id: "start.draft", title: "Start: open a mail as a draft",
            states: [
                state(
                    "ready-600", "A mail with an address and no account: “Open as Draft” beside “Review…” below.",
                    .ready, small),
                state("ready-880", "The same in a window 880 pt wide.", .ready, large),
                state("opened-600", "The draft opened: the card stays, with no button and no count.", .opened, small),
                state("opened-880", "The same in a window 880 pt wide.", .opened, large),
                state("error-600", "The draft did not open: the card says so and has “Review…”.", .failed, small),
                state("error-880", "The same in a window 880 pt wide.", .failed, large),
                state(
                    "no-address-600", "Nobody in “To” has an address: the card says so above the button.",
                    .noAddress, small),
                state("no-address-880", "The same in a window 880 pt wide.", .noAddress, large),
                state(
                    "some-address-600", "One of two in “To” has no address: the card names that one.",
                    .someAddress, small),
                state("some-address-880", "The same in a window 880 pt wide.", .someAddress, large),
                state(
                    "no-address-opened-880", "The draft of a mail without an address opened: the sentence stays.",
                    .noAddressOpened, large),
            ])
    }
}

/// Two invented actions of the call and the design review, the first a mail that can only be a draft.
enum StartGalleryDraft {
    case ready
    case opened
    case failed
    case noAddress
    case someAddress
    case noAddressOpened

    @MainActor var items: [ActionItem] {
        func text(_ english: String, _ polish: String) -> String {
            GalleryRenderer.processLanguage == "pl" ? polish : english
        }
        func item(
            _ id: String, _ meeting: String, _ kind: ActionKind, _ connector: String, _ title: String,
            _ fields: [ActionField], _ state: ActionState
        ) -> ActionItem {
            ActionItem(
                key: ActionKey(pluginID: NoteCollection.meetingPlugin, id: id),
                noteKey: NoteKey(pluginID: NoteCollection.meetingPlugin, id: meeting), kind: kind,
                connectorID: ConnectorID(rawValue: connector), title: title, quote: ActionQuote(text: title),
                speaker: ActionSpeaker(name: text("You", "Ty"), role: .`self`), fields: fields,
                layout: .native(kind), viaLine: "", revision: "1", state: state, createdAt: StartGalleryData.now)
        }
        func people(_ id: String, _ label: String, _ people: [ActionPerson]) -> ActionField {
            ActionField(
                id: ActionFieldID(rawValue: id), label: .verbatim(label), type: .people, value: .people(people))
        }
        let sigrid = ActionPerson(name: "Sigrid Berg", address: "sigrid@example.com")
        let to =
            switch self {
            case .ready, .opened, .failed: [sigrid]
            case .noAddress, .noAddressOpened: [ActionPerson(name: sigrid.name)]
            case .someAddress: [sigrid, ActionPerson(name: "Marek Lis")]
            }
        let isOpened = self == .opened || self == .noAddressOpened
        let receipt = ActionReceiptSummary(
            line: LocalizedStringResource("actions.done.draft", defaultValue: "Opened as a draft"),
            completedAt: StartGalleryData.now)
        return [
            item(
                "price-list", "call", .mail, "mail.draft",
                text("Email Sigrid the price list", "Mail do Sigrid z cennikiem"),
                [people("to", text("To", "Do"), to)], isOpened ? .done(receipt) : .ready),
            item(
                "schedule", "design", .task, "jira",
                text("Ticket: new delivery schedule", "Zgłoszenie: nowy harmonogram dostaw"), [], .needsYou),
        ]
    }

    /// What happened to the mail before the picture.
    @MainActor func prepare(_ model: StartModel) {
        guard let mail = items.first else { return }
        switch self {
        case .ready, .noAddress, .someAddress: break
        case .opened, .noAddressOpened: model.previewOpenedDraft(mail)
        case .failed: model.previewFailedDraft(mail)
        }
    }
}
#endif
