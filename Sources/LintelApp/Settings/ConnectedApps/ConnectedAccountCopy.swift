import LintelConnectors
import LintelUI

/// The words of one app with an account, for its rows in "Connected apps" and its windows. They are values, so a later
/// app (Jira in the cloud, with projects) uses the same views with its own. A whole sentence per value: a name does not
/// decline into a sentence.
struct ConnectedAccountCopy: Sendable {
    let name: String
    let symbol: String
    let help: String
    let connectTitle: String
    let waitingTitle: String
    /// The consent window: what happens, what Lintel uses the account for, and what the app's consent covers.
    let consentOpening: String
    let consentLead: String
    let consentUses: [String]
    let consentWider: String
    /// The sign-in that the app did not confirm, and every failure without a sentence of its own.
    let refused: String
    /// The row of the picked target ("Team"), with and without one.
    let targetLabel: String
    let targetHelp: String
    let noTargetHelp: String
    /// The window of the list of targets.
    let chooseTitle: String
    let chooseSentence: String
    let noTargets: String
    let targetsFailed: String
    let disconnect: DestructiveConfirmation

    static var linear: ConnectedAccountCopy {
        let descriptor = LinearConnector.descriptor
        let name = String(localized: descriptor.copy.name)
        return ConnectedAccountCopy(
            name: name,
            symbol: "ticket",
            help: descriptor.copy.help.map { String(localized: $0) } ?? "",
            connectTitle: String(localized: "Connect \(name)", comment: "Connect sheet title; the app's name"),
            waitingTitle: String(localized: "Waiting for \(name)…", comment: "Connect sheet: waiting for the browser"),
            consentOpening: String(
                localized: "Linear opens in your browser. Sign in there and give your consent.",
                comment: "Connect window: the first sentence, before the sign-in to Linear"),
            consentLead: String(
                localized: "Lintel uses this account only to:",
                comment: "Connect window: the sentence over the list of what Lintel does with the account"),
            consentUses: [
                String(
                    localized: "create an issue you approve",
                    comment: "Connect window: one use of the account, after “only to:”"),
                String(
                    localized: "undo an issue it created, if nobody changed it",
                    comment: "Connect window: one use of the account, after “only to:”"),
                String(
                    localized: "read your email address, your Linear workspace name and the list of teams",
                    comment: "Connect window: one use of the account, after “only to:”"),
            ],
            consentWider: String(
                localized:
                    "The consent in Linear is wider: it covers reading the whole account and issues in every team. Lintel writes only to the team you pick next, and assigns nobody.",
                comment: "Connect window: what Linear's own consent covers and what Lintel does with it"),
            refused: String(
                localized: "\(name) didn’t confirm the sign-in. Nothing was connected.",
                comment: "Connect sheet: why the sign-in failed"),
            targetLabel: String(
                localized: "connectors.field.team", defaultValue: "Team", comment: "Actions: the team of an issue"),
            targetHelp: String(
                localized: "Issues go only here.", comment: "Connected apps: under the picked team"),
            noTargetHelp: String(
                localized: "Choose a team to create issues.",
                comment: "Connected apps: under the team row while no team is picked"),
            chooseTitle: String(localized: "Choose a team", comment: "Title of the window with the list of teams"),
            chooseSentence: String(
                localized: "The issues you approve go here. You can change it in Settings.",
                comment: "Window with the list of teams: what picking one means"),
            noTargets: String(
                localized: "This account has no team yet. Create one in Linear and try again.",
                comment: "Window with the list of teams: the account has none"),
            targetsFailed: String(
                localized: "Couldn’t load your teams", comment: "Connected apps: the list of teams could not be read"),
            disconnect: ConnectedAppsConfirmations.disconnectLinear)
    }
}

/// The sentences that every account app shares.
enum ConnectedAccountWords {
    static var offline: String {
        String(
            localized: "No internet connection. Connect and try again.",
            comment: "Sign-in failed: this Mac is offline")
    }
    static var unfinished: String {
        String(
            localized: "Signing in wasn’t finished. Start again.",
            comment: "Sign-in failed: nobody came back from the browser")
    }
    static func portInUse(_ port: UInt16) -> String {
        // As text: a number would get a thousands separator.
        let port = String(port)
        return String(
            localized: "Another program blocks the sign-in (port \(port)). Close it and try again.",
            comment: "Sign-in failed: the port the sign-in comes back to is taken; the port's number")
    }
    static func signInNotSaved(accountMayRemain: Bool) -> String {
        let sentence = String(
            localized: "The sign-in couldn’t be saved in the Keychain. Try again.",
            comment: "Sign-in failed: the app confirmed it and the Keychain did not take it")
        guard accountMayRemain else { return sentence }
        let left = String(
            localized: "The account name may still be in the Keychain.",
            comment: "Sign-in failed: after the Keychain sentence, when the account's name stayed")
        return "\(sentence) \(left)"
    }
    static var signInFailed: String {
        String(localized: "Couldn’t sign in", comment: "Connect sheet: the sign-in failed")
    }
    static var disconnectFailed: String {
        String(localized: "Couldn’t disconnect", comment: "Connected apps: the account could not be disconnected")
    }
    static var notSaved: String {
        String(localized: "The change could not be saved.", comment: "A change that could not be stored")
    }
    static var signedOutHelp: String {
        String(
            localized: "Your cards are waiting. Nothing goes out until you sign in.",
            comment: "Connected apps: under an app whose sign-in expired")
    }
    static var expired: String {
        String(localized: "Sign-in expired", comment: "Connected apps: the sign-in expired (status)")
    }
    static var signInAgain: String {
        String(localized: "Sign In Again", comment: "Connected apps: button after an expired sign-in")
    }
    static var connected: String {
        String(localized: "Connected", comment: "Connected apps: status of a connected app")
    }
    static var notConnected: String {
        String(localized: "Not connected", comment: "Connected apps: status of an app that is not connected")
    }
    static var connect: String {
        String(localized: "Connect…", comment: "Connected apps: button that opens the connect sheet")
    }
    static var disconnect: String {
        String(localized: "Disconnect", comment: "Connected apps: button that disconnects an account")
    }
    static var choose: String {
        String(localized: "Choose…", comment: "Connected apps: the team button while no team is picked")
    }
    static var later: String {
        String(localized: "Later", comment: "Window with the list of teams: close it without picking")
    }
    static var next: String {
        String(localized: "Next", comment: "Window with the list of teams: pick the marked one")
    }
    static var openBrowser: String {
        String(localized: "Open Browser", comment: "Connect sheet: button that opens the sign-in page")
    }
}
