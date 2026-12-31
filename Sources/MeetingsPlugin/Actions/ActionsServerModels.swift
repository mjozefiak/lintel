import Foundation
import LintelSpeech

/// The model the user chose at their own server (`plugins.meetings.actionsServerModel`).
struct ActionsServerModel: Equatable, Sendable {
    var name: String
    /// The user was shown that with this model the transcript leaves this Mac, and chose it.
    var mayLeaveMac = false
}

/// One chat model a server lists, and where the server says it runs.
struct ActionsServerOffer: Equatable, Sendable {
    var name: String
    var locality: ModelLocality

    /// The model a job asks: the user's choice while the server lists it, and without a choice the only model there
    /// is when it is a file on this Mac. `nil`: the user has to choose. Another model is never taken in the place of
    /// the chosen one, and one that may take the transcript off this Mac never without the user.
    static func pick(from offers: [ActionsServerOffer], chosen: ActionsServerModel?) -> ActionsServerOffer? {
        let offer: ActionsServerOffer? =
            if let chosen { offers.first { $0.name == chosen.name } } else { offers.count == 1 ? offers.first : nil }
        guard let offer, mayAsk(offer.locality, chosen: chosen) else { return nil }
        return offer
    }

    /// Whether a model that runs there gets a transcript; `chosen` is the user's choice of that model.
    static func mayAsk(_ locality: ModelLocality, chosen: ActionsServerModel?) -> Bool {
        locality == .onThisMac || chosen?.mayLeaveMac == true
    }
}

/// What Settings shows of the models of "My server".
enum ActionsServerListing: Equatable, Sendable {
    /// No address on this Mac is set.
    case noAddress
    /// Nothing answers there.
    case noAnswer
    /// The chat models the server lists, and the one a meeting would be asked with; `use` is `nil` while the user
    /// has to choose.
    case models([ActionsServerOffer], use: String?)
}

/// The choice of the model of "My server", for the screen that draws it. Only the address on this Mac is asked, and
/// the questions carry nothing of a meeting.
struct ActionsServerModelPicker: Sendable {
    let settings: MeetingsSettings
    var transport: any HTTPTransport = LoopbackTransport()
    /// Called after a choice is stored: `ActionsService.writerChanged`, so the meetings that wait run.
    var changed: @Sendable () async -> Void = {}

    func listing() async -> ActionsServerListing {
        guard let url = settings.actionsServerURL else { return .noAddress }
        guard let offers = try? await ActionsServerClient(transport: transport).offers(at: url) else {
            return .noAnswer
        }
        let use = ActionsServerOffer.pick(from: offers, chosen: settings.actionsServerModel)?.name
        return .models(offers, use: use)
    }

    /// Stores the choice. The server is asked again, so what is stored is what it says now. `false`, and nothing
    /// changes, when the model is not listed, when the address changed meanwhile, or when the transcript may leave
    /// this Mac with this model and the user was not shown that.
    @discardableResult
    func choose(_ name: String, shownThatItMayLeaveMac: Bool) async -> Bool {
        guard let url = settings.actionsServerURL,
            let offers = try? await ActionsServerClient(transport: transport).offers(at: url),
            let offer = offers.first(where: { $0.name == name }), settings.actionsServerURL == url
        else { return false }
        let leaves = offer.locality != .onThisMac
        guard !leaves || shownThatItMayLeaveMac else { return false }
        settings.setActionsServerModel(ActionsServerModel(name: name, mayLeaveMac: leaves))
        await changed()
        return true
    }
}
