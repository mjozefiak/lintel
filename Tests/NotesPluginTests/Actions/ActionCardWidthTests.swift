#if DEBUG
import AppKit
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// A card never takes more than the width it is given: a menu with a long value once made it wider than its window.
@MainActor
struct ActionCardWidthTests {
    // 331: the layout of wrapped text rounds up by a fraction of a point.
    private func width(of host: ActionCardGalleryHost, in width: CGFloat) -> CGFloat {
        NSHostingController(rootView: host.lintelTextSize(.extraLarge))
            .sizeThatFits(in: CGSize(width: width, height: 10_000)).width
    }

    @Test("at Extra Large in a window of 330 pt, a card with long choices is no wider than the window")
    func aNarrowCardStaysInTheWindow() {
        var item = ActionsFixtures.linear()
        item.fields.append(
            ActionsFixtures.field(
                "label", "Label", "Etykieta", .choice,
                ActionsFixtures.choice("SALES · Sales operations and partner programmes")))
        let host = ActionCardGalleryHost(item: item, context: ActionsFixtures.context("Linear"))
        #expect(width(of: host, in: 330) <= 331)
    }

    @Test("a long sending account does not widen the card either")
    func aLongAccountStaysInTheWindow() {
        var item = ActionsFixtures.mail()
        let google = ConnectorID(rawValue: "google")
        let long = ActionAccount(
            id: "a", connectorID: google, appName: "Google",
            address: "a.very.long.address.of.an.account@example-company.test")
        item.accountChoices = [
            long, ActionAccount(id: "b", connectorID: google, appName: "Google", address: "b@example.test"),
        ]
        var context = ActionsFixtures.mailContext()
        context.account = long
        #expect(width(of: ActionCardGalleryHost(item: item, context: context), in: 330) <= 331)
    }
}
#endif
