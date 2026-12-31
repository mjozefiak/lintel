import Foundation

/// An app's name in the forms a sentence needs. Polish declines the names listed here; any other app follows the
/// word "aplikacja", so no name has to be declined. English has the plain name, or "in" before it.
struct ActionAppName: Sendable, Equatable {
    let name: String

    /// What the app is opened, checked or connected as.
    var object: String {
        switch name {
        case "Jira": ActionStrings.appJiraObject
        case "Zapier": ActionStrings.appZapierObject
        case "Google": name
        default: ActionStrings.appOtherObject(name)
        }
    }

    /// Whose sign-in, or whose assistant.
    var of: String {
        switch name {
        case "Jira": ActionStrings.appJiraOf
        case "Zapier": ActionStrings.appZapierOf
        case "Google": name
        default: ActionStrings.appOtherOf(name)
        }
    }

    /// Where something is done: "in Jira".
    var within: String {
        switch name {
        case "Jira": ActionStrings.appJiraWithin
        case "Zapier": ActionStrings.appZapierWithin
        case "Google": ActionStrings.appGoogleWithin
        default: ActionStrings.appOtherWithin(name)
        }
    }

    var schemaChangedTitle: String {
        switch name {
        case "Jira": ActionStrings.errorSchemaChangedJira
        case "Zapier": ActionStrings.errorSchemaChangedZapier
        default: ActionStrings.errorSchemaChanged(name)
        }
    }
}
