import SwiftUI

/// The connect sheet of a browser sign-in (prototype `screen=apps&svc=google|linear&ph=…`): what will happen, the
/// wait for the browser, a failed sign-in and, for Google, the sign-in limit of an app Google has not verified.
///
/// The limit sheet drops the prototype's "You can connect Microsoft instead" and its button: Microsoft 365 is
/// Stage 2 (spec "Scope"), so Stage 1 has nothing to offer there.
struct BrowserSignInSheet: View {
    enum Service: Equatable, Sendable {
        case google, linear

        var name: String {
            switch self {
            case .google: "Google"
            case .linear: "Linear"
            }
        }
    }

    enum Phase: Equatable, Sendable {
        case start, waiting, failed
        /// Google only.
        case limit
    }

    let service: Service
    let phase: Phase
    var perform: (ConnectSheetIntent) -> Void = { _ in }

    var body: some View {
        ConnectSheetFrame(title: title, tile: .symbol(service == .google ? "envelope" : "ticket")) {
            content
        } actions: {
            actions
        }
    }

    private var title: String {
        let name = service.name
        return String(localized: "Connect \(name)", comment: "Connect sheet title; the app's name")
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .start:
            ConnectSheetText(text: startText)
        case .waiting:
            let name = service.name
            BrowserSignInWait(
                title: String(localized: "Waiting for \(name)…", comment: "Connect sheet: waiting for the browser")
            ) { perform(.reopenBrowser) }
        case .failed:
            let name = service.name
            ConnectSheetNotice(
                kind: .error,
                title: String(localized: "Couldn’t sign in", comment: "Connect sheet: the sign-in failed"),
                detail: String(
                    localized: "\(name) didn’t confirm the sign-in. Nothing was connected.",
                    comment: "Connect sheet: why the sign-in failed"))
        case .limit:
            ConnectSheetNotice(
                kind: .limit,
                title: String(
                    localized: "Google limits sign-ins for Lintel right now",
                    comment: "Connect sheet: Google's unverified app limit"),
                detail: String(
                    localized:
                        "Lintel is still waiting for Google to verify the app, and its sign-in limit is full. Until then emails open as drafts in your mail app.",
                    comment: "Connect sheet: Google's unverified app limit, explanation"))
        }
    }

    private var startText: String {
        switch service {
        case .google:
            String(
                localized:
                    "After you sign in, Lintel can send the emails you approve and add the events you approve from your Google account. Lintel keeps the sign-in in your keychain.",
                comment: "Connect sheet: what connecting Google allows")
        case .linear:
            String(
                localized:
                    "Lintel opens Linear in your browser. After you sign in, it can create the issues you approve, with exactly the fields you see on the card.",
                comment: "Connect sheet: what connecting Linear allows")
        }
    }

    @ViewBuilder private var actions: some View {
        switch phase {
        case .start:
            ConnectedAppsButton(title: ConnectSheetWords.cancel, shortcut: .cancelAction) { perform(.cancel) }
            ConnectedAppsButton(
                title: String(localized: "Open Browser", comment: "Connect sheet: button that opens the sign-in page"),
                kind: .primary, shortcut: .defaultAction
            ) { perform(.openBrowser) }
        case .waiting:
            ConnectedAppsButton(title: ConnectSheetWords.cancel, shortcut: .cancelAction) { perform(.cancel) }
        case .failed:
            ConnectedAppsButton(title: ConnectSheetWords.close, shortcut: .cancelAction) { perform(.cancel) }
            ConnectedAppsButton(title: ConnectSheetWords.tryAgain, kind: .primary, shortcut: .defaultAction) {
                perform(.tryAgain)
            }
        case .limit:
            ConnectedAppsButton(title: ConnectSheetWords.close, kind: .primary, shortcut: .defaultAction) {
                perform(.cancel)
            }
        }
    }
}

/// The wait for the browser, with the link that opens its page again.
struct BrowserSignInWait: View {
    let title: String
    let reopen: () -> Void

    var body: some View {
        ConnectSheetWait(
            title: title,
            detail: String(
                localized: "Finish signing in in your browser. Lintel continues here.",
                comment: "Connect sheet: under the waiting title")
        ) {
            ConnectedAppsLink(
                title: String(
                    localized: "Open the browser again", comment: "Connect sheet: link that opens the browser again"),
                action: reopen)
        }
    }
}

/// The button words the sheets share.
enum ConnectSheetWords {
    static var cancel: String {
        String(localized: "Cancel", comment: "Button that cancels the model download")
    }
    static var close: String {
        String(localized: "Close", comment: "Connect sheet: button that closes the sheet")
    }
    static var tryAgain: String {
        String(localized: "Try Again", comment: "Button that retries opening the clipboard history")
    }
    static var connect: String {
        String(localized: "Connect", comment: "Connect sheet: button that connects with what was typed")
    }
    static var done: String {
        String(localized: "Done", comment: "Onboarding button on the last step")
    }
}
