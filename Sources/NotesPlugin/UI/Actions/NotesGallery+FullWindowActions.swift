#if DEBUG
import Foundation
import LintelKit
import LintelUI
import SwiftUI

/// DEBUG only: the meeting's full window with its Actions tab: the whole section with its bar, header, switch and
/// cards, over an invented client call, at 880 and 600 pt. Nothing opens a store, the Keychain, a model, the network
/// or a file, and no button does anything.
@MainActor enum NotesFullWindowActionsGallery {
    /// What the meeting has and what is open in it.
    private enum Shape: String, CaseIterable {
        case collapsed, open, done, details
        case none = "no-actions"
        case notSearched = "not-searched"

        var hasCards: Bool { self != .none && self != .notSearched }

        var summary: String {
            switch self {
            case .collapsed: "The Actions tab with every card collapsed."
            case .open: "The Actions tab with one card open."
            case .done: "The Actions tab after everything was done."
            case .details: "The Actions tab with the Details panel open."
            case .none: "A meeting without actions: the switch has three segments and the bar all its buttons."
            case .notSearched: "An older meeting nobody searched: why, Find Actions and the way to Action Settings."
            }
        }
    }

    private static let variants = [
        GalleryVariant(appearance: .light, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .dark, textSize: .medium, language: "en"),
        GalleryVariant(appearance: .light, textSize: .extraLarge, language: "pl"),
    ]

    static var scene: GalleryScene {
        GalleryScene(
            id: "notes.full-window-actions", title: "Notes → a meeting's full window, Actions",
            states: Shape.allCases.flatMap { shape in [state(shape, width: 880), state(shape, width: 600)] })
    }

    private static func state(_ shape: Shape, width: CGFloat) -> GalleryState {
        GalleryState(
            id: "\(shape.rawValue)-\(Int(width))", summary: shape.summary,
            presentation: .window(width: width, height: 640), variants: variants
        ) {
            AnyView(Host(model: model(shape), shape: shape))
        }
    }

    private static func model(_ shape: Shape) -> NotesWorkspaceModel {
        var source = ActionsGalleryNoteSource.nordlys()
        source.transcript = ActionsFixtures.text(
            "Great. I’ll send you a short recap today.", "Świetnie. Wyślę Ci dziś krótkie podsumowanie.")
        let notes = source
        let items = shape.hasCards ? cards(done: shape == .done) : []
        var actions = NotesQAStartActions(items: items)
        actions.detection = shape.hasCards ? .ready(count: items.count) : .none
        if shape == .notSearched {
            actions.first = ActionFirstSearch(assistant: .anthropic)
            actions.wait = .olderThanAutomaticSearch
        }
        let detected = actions
        var environment = NotesWorkspaceModel.Environment(
            library: .gallery(sources: { [notes] }, overlays: NoOverlays(), detacher: NoOverlays()),
            pasteboard: GalleryPasteboard(), now: { ActionsFixtures.now }, calendar: ActionsFixtures.calendar,
            locale: ActionsFixtures.format.locale)
        // As in `galleryModel`: a late read is waited for, not given up on.
        environment.contentBudget = .seconds(3600)
        environment.actionSources = { [detected] }
        environment.connectors = Connected()
        let model = NotesWorkspaceModel(environment: environment)
        model.animationsDisabled = true
        return model
    }

    private static func cards(done: Bool) -> [ActionItem] {
        func state(_ english: String, _ polish: String) -> ActionState {
            done ? ActionsFixtures.receipt(english, polish) : .ready
        }
        let ingrid = ActionPerson(name: "Ingrid Halvorsen", address: "ingrid@example.com")
        let title = ActionsFixtures.text("Email Ingrid a recap", "Mail do Ingrid z podsumowaniem")
        let mail = ActionsFixtures.item(
            "recap", kind: .mail, connector: "google", title: title,
            quote: ActionsFixtures.text(
                "Great. I’ll send you a short recap today.", "Świetnie. Wyślę Ci dziś krótkie podsumowanie."),
            speaker: ActionsFixtures.you,
            fields: [
                ActionsFixtures.field("to", "To", "Do", .people, .people([ingrid]), required: true),
                ActionsFixtures.field(
                    "subject", "Subject", "Temat", .text,
                    .text(
                        ActionsFixtures.text(
                            "Recap: we start on 12 January", "Podsumowanie: startujemy 12 stycznia")),
                    required: true),
                ActionsFixtures.field(
                    "body", "Message", "Treść", .longText,
                    .longText(
                        ActionsFixtures.text(
                            "Hi Ingrid,\n\nThanks for today. We start on 12 January.\n\nBest,\nAnna",
                            "Cześć Ingrid,\n\ndziękuję za rozmowę. Startujemy 12 stycznia.\n\nPozdrawiam\nAnna")),
                    required: true),
            ],
            via: ActionsFixtures.connectorVia("google"), state: state("Sent at 11:52", "Wysłano o 11:52"))
        let event = ActionsFixtures.eventMine(state: state("Added to the calendar", "Dodano do kalendarza"))
        let ticket = ActionsFixtures.item(
            "levels", kind: .task, connector: "jira",
            title: ActionsFixtures.text("Ticket: write up the service levels", "Zgłoszenie: spisać poziomy usług"),
            quote: ActionsFixtures.text(
                "Marek will write up the service levels by Wednesday.", "Marek spisze poziomy usług do środy."),
            speaker: ActionsFixtures.you,
            fields: [
                ActionsFixtures.field(
                    "project", "Project", "Projekt", .choice, ActionsFixtures.choice("OPS · Delivery")),
                ActionsFixtures.field(
                    "assignee", "Assignee", "Przypisane do", .choice, ActionsFixtures.choice("Marek Lis")),
            ],
            via: ActionsFixtures.connectorVia("jira"), state: state("Created OPS-42", "Utworzono OPS-42"))
        return [mail, event, ticket]
    }

    /// Every app of the cards is connected, so no card asks to connect one.
    private struct Connected: ActionConnectors {
        private let account = ActionAccount(
            id: "sample", connectorID: ConnectorID(rawValue: "google"), appName: "Gmail",
            address: "anna@example.com")

        func status(of connector: ConnectorID) async -> ConnectionStatusSummary {
            ConnectionStatusSummary(
                state: .connected, appName: NotesQAStartActions.appName(connector),
                account: connector == account.connectorID ? account : nil)
        }
        func preferredMailAccount() async -> ActionAccount? { account }
        func targets() async -> [ActionTarget] { [] }
        func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] { [] }
        func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] { [] }
        func hold(for draft: ActionDraft, automation: String?) async -> Duration? { nil }
        func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
            .failed(.notConnected)
        }
        func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
        func openDraft(_ draft: ActionDraft) async -> ActionExecution { .failed(.notConnected) }
        func automations() async -> [ActionAutomation] { [] }
        func sendToAutomation(
            _ draft: ActionDraft, context: ActionAutomationContext, automation: String
        ) async -> ActionExecution {
            .failed(.notConnected)
        }
        func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
            .drop(.notConnected)
        }
        func revert(kind: ActionKind, connector: ConnectorID, remoteID: String) async throws(ActionFailure) {
            throw .notConnected
        }
    }

    /// Opens the meeting in the full window, shows Actions where it has them and leaves the cards as `shape` says.
    private struct Host: View {
        let model: NotesWorkspaceModel
        let shape: Shape
        @State private var isDone = false

        var body: some View {
            NotesSectionView(model: model)
                .background(LintelBrand.windowBackground)
                .galleryWaits(for: model, done: isDone)
                .task {
                    defer { isDone = true }
                    let key = ActionsFixtures.nordlys
                    await model.galleryList()
                    model.open(.live(key))
                    await model.galleryContent(.live(key))
                    model.setInspectorVisible(shape == .details)
                    // The section follows the note to its actions; the read is its own.
                    while model.actions.loadedNote != key, !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    guard shape != .none, let document = model.currentDocument else { return }
                    model.showFullWindowActions(document)
                    if shape == .collapsed, let open = model.actions.openKey { model.actions.toggle(open) }
                }
        }
    }
}
#endif
