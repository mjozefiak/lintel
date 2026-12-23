import Foundation

/// What Settings → Connected apps draws (spec `2026-12-09-post-meeting-actions`, "Connected apps", Stage 1; prototype
/// iteration 5 `screen=apps` and iteration 6's Reminders row). A plain value: the shell will fill it from the
/// connectors, the design gallery from fictional data. Nothing in the running app shows the page yet.
///
/// Stage 2 and later apps (Microsoft 365, Asana, Zapier suggestions, Make, Slack, HubSpot, Salesforce, Jira Data
/// Center) are not here: the spec's stage wins over the prototype.
struct ConnectedAppsState: Equatable, Sendable {
    /// A signed-in or token account. `detail` is the address or the site.
    enum Account: Equatable, Sendable {
        case notConnected
        case connected(String)
        case signInExpired(String)
    }

    /// Access macOS gives to Calendar or Reminders on this Mac.
    enum MacAccess: Equatable, Sendable {
        case notAsked
        case allowed
        case off
    }

    /// The managed Zapier connector: the tools it offers. `tools` are the vendor's own titles, `total` is what the
    /// server lists, `offered` at most 40.
    struct Zapier: Equatable, Sendable {
        var tools: [String]
        var offered: Int
        var total: Int
    }

    struct Webhook: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        /// Never the whole address: the path can carry a secret.
        var maskedAddress: String
    }

    var google: Account
    var calendar: MacAccess
    var reminders: MacAccess
    var jira: Account
    var linear: Account
    var zapier: Zapier?
    var webhooks: [Webhook] = []
    /// Who finds the actions, as the footer names it ("This Mac").
    var writer: String
}

/// The apps that have a row on the page.
enum ConnectedApp: String, CaseIterable, Sendable {
    case google, calendar, reminders, jira, linear, zapier

    var name: String {
        switch self {
        case .google: "Google"
        case .calendar:
            String(localized: "Calendar on this Mac", comment: "Connected apps: the Apple Calendar row")
        case .reminders:
            String(localized: "Reminders on this Mac", comment: "Connected apps: the Apple Reminders row")
        case .jira: "Jira"
        case .linear: "Linear"
        case .zapier: "Zapier"
        }
    }
}

/// What a button on the page asks for; the shell carries it out.
enum ConnectedAppsIntent: Equatable, Sendable {
    case connect(ConnectedApp)
    case disconnect(ConnectedApp)
    case signInAgain(ConnectedApp)
    case manage(ConnectedApp)
    case openSystemSettings(ConnectedApp)
    case addWebhook
    case editWebhook(String)
    case missingApp
}
