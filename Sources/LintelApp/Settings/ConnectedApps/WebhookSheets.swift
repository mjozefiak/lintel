import LintelUI
import SwiftUI

/// "Add a Webhook" and "Edit Webhook" (prototype `svc=webhook|webhookEdit`): the name, the https address, an optional
/// secret, what leaves the Mac, and the test.
struct WebhookSheet: View {
    enum Mode: Equatable, Sendable {
        case add
        /// The address is kept in the Keychain and never shown in full.
        case edit(maskedAddress: String)
    }

    enum Phase: Equatable, Sendable {
        case start, insecure, testing, tested, failed
    }

    let mode: Mode
    let phase: Phase
    var perform: (ConnectSheetIntent) -> Void = { _ in }

    @State private var name: String
    @State private var address: String
    @State private var secret = ""

    init(
        mode: Mode, phase: Phase, name: String = "", address: String = "",
        perform: @escaping (ConnectSheetIntent) -> Void = { _ in }
    ) {
        self.mode = mode
        self.phase = phase
        self.perform = perform
        _name = State(initialValue: name)
        _address = State(initialValue: address)
    }

    private var isEdit: Bool {
        if case .edit = mode { return true }
        return false
    }

    var body: some View {
        ConnectSheetFrame(title: title, width: ConnectSheetLayout.wideWidth, spreadsActions: isEdit) {
            ConnectSheetField(
                label: String(localized: "Name", comment: "Layout editor: the field that names the layout"),
                placeholder: "Sales Zap", text: $name)
            addressRow
            if !isEdit {
                ConnectSheetField(
                    label: String(localized: "Secret (optional)", comment: "Webhook sheet: the optional secret field"),
                    placeholder: "", isSecure: true,
                    hint: String(
                        localized:
                            "Lintel signs each request with it, so your automation can check the sender. The secret itself is never sent.",
                        comment: "Webhook sheet: under the secret field"),
                    text: $secret)
            }
            ConnectSheetLine(
                symbol: "lock.shield",
                text: String(
                    localized:
                        "When you send a card here, Lintel sends the fields on the card, the meeting’s title and date, and the quote and who said it. Never the transcript or the notes. Lintel can’t see what your automation does with it.",
                    comment: "Webhook sheet: what leaves the Mac"))
            result
        } actions: {
            if isEdit {
                ConnectedAppsButton(
                    title: String(localized: "Remove…", comment: "Webhook sheet: button that removes the webhook")
                ) { perform(.removeWebhook) }
                Spacer(minLength: 0)
            } else {
                ConnectedAppsButton(title: ConnectSheetWords.cancel, shortcut: .cancelAction) { perform(.cancel) }
            }
            ConnectedAppsButton(
                title: String(
                    localized: "Test (webhook)", defaultValue: "Test", comment: "Webhook sheet: sends a test request")
            ) { perform(.testWebhook(name: name, address: address, secret: secret)) }
            .disabled(phase == .testing)
            if isEdit {
                ConnectedAppsButton(title: ConnectSheetWords.done, kind: .primary, shortcut: .defaultAction) {
                    perform(.done)
                }
            } else {
                ConnectedAppsButton(
                    title: String(localized: "Add", comment: "Button that adds an item to a list"), kind: .primary,
                    shortcut: .defaultAction
                ) { perform(.addWebhook(name: name, address: address, secret: secret)) }
                .disabled(phase == .testing)
            }
        }
    }

    private var title: String {
        isEdit
            ? String(localized: "Edit Webhook", comment: "Webhook sheet title when editing")
            : String(localized: "Add a Webhook", comment: "Webhook sheet title when adding")
    }

    @ViewBuilder private var addressRow: some View {
        let label = String(localized: "Address", comment: "Dictation settings label of the formatting server address")
        if case .edit(let masked) = mode {
            KeptAddressRow(label: label, address: masked)
        } else {
            ConnectSheetField(
                label: label, placeholder: "https://…", isRefused: phase == .insecure, text: $address)
        }
    }

    @ViewBuilder private var result: some View {
        switch phase {
        case .start:
            EmptyView()
        case .insecure:
            ConnectSheetNotice(
                kind: .error,
                title: String(
                    localized: "Webhook addresses must start with https://",
                    comment: "Webhook sheet: a plain http address"),
                detail: String(
                    localized: "Lintel sends nothing over plain http.", comment: "Webhook sheet: why http is refused"))
        case .testing:
            ConnectSheetWait(title: String(localized: "Sending a test…", comment: "Webhook sheet: the test is running"))
        case .tested:
            ConnectSheetLine(
                symbol: "checkmark.circle.fill", isSuccess: true,
                text: String(
                    localized: "Test sent. The address answered. Nothing from your meetings was included.",
                    comment: "Webhook sheet: the test worked"))
        case .failed:
            ConnectSheetNotice(
                kind: .error,
                title: String(localized: "The address didn’t answer", comment: "Webhook sheet: the test failed"),
                detail: String(
                    localized: "Check the address and try the test again.",
                    comment: "Webhook sheet: what to do after a failed test"))
        }
    }
}

/// The saved address of a webhook: masked, with a lock and where it is kept.
private struct KeptAddressRow: View {
    let label: String
    let address: String

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: label)
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.secondaryText)
                .frame(width: ConnectSheetLayout.labelWidth * textSize.scale, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").accessibilityHidden(true)
                    Text(verbatim: address)
                }
                .font(textSize.font(.body))
                Text("Kept in your keychain", comment: "Webhook sheet: the address is in the Keychain")
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Missing an app?" (I18): a problem report with the subject "Missing app:" filled in.
struct MissingAppSheet: View {
    var perform: (ConnectSheetIntent) -> Void = { _ in }

    var body: some View {
        ConnectSheetFrame(
            title: String(localized: "Missing an app?", comment: "Sheet title: asking for another app")
        ) {
            ConnectSheetText(
                text: String(
                    localized:
                        "Lintel opens a problem report with the subject “Missing app:” filled in. Tell us which app you need there. Lintel adds nothing about you or your meetings.",
                    comment: "Missing app sheet: what opens and what is added"))
        } actions: {
            ConnectedAppsButton(title: ConnectSheetWords.cancel, shortcut: .cancelAction) { perform(.cancel) }
            ConnectedAppsButton(
                title: String(localized: "Open Report", comment: "Missing app sheet: opens the problem report"),
                kind: .primary, shortcut: .defaultAction
            ) { perform(.openReport) }
        }
    }
}

/// The confirmations on the shared `ConfirmSheet`: Cancel is the default. Google and Jira are the prototype's
/// (`svc=disconnect|remove`); Linear, Zapier and a webhook are a proposal for the owner in the same words.
enum ConnectedAppsConfirmations {
    static func disconnectGoogle(address: String) -> DestructiveConfirmation {
        // A word joiner (no width) before "@": the sheet's text would otherwise become a link that opens Mail.
        let address = address.replacingOccurrences(of: "@", with: "\u{2060}@")
        return DestructiveConfirmation(
            prompt: LocalizedStringResource("Disconnect Google?", comment: "Confirmation: disconnect Google"),
            detail: LocalizedStringResource(
                "Lintel stops sending from \(address). Actions that need it wait and ask you to sign in again. Nothing already sent is changed.",
                comment: "Confirmation detail: what disconnecting Google changes; the address"),
            confirmTitle: LocalizedStringResource(
                "Disconnect", comment: "Connected apps: button that disconnects an account"))
    }

    static var removeJira: DestructiveConfirmation {
        DestructiveConfirmation(
            prompt: LocalizedStringResource("Remove Jira?", comment: "Confirmation: remove the Jira token"),
            detail: LocalizedStringResource(
                "Lintel deletes the token from your keychain. Tickets Lintel already created stay in Jira. Waiting tickets say “Jira isn’t connected”.",
                comment: "Confirmation detail: what removing Jira changes"),
            confirmTitle: LocalizedStringResource("Remove", comment: "Button that removes the selected ignored app"))
    }

    static var disconnectLinear: DestructiveConfirmation {
        DestructiveConfirmation(
            prompt: LocalizedStringResource("Disconnect Linear?", comment: "Confirmation: disconnect Linear"),
            detail: LocalizedStringResource(
                "Lintel deletes the Linear sign-in from your keychain. Issues Lintel already created stay in Linear. Waiting ones ask you to connect again.",
                comment: "Confirmation detail: what disconnecting Linear changes"),
            confirmTitle: LocalizedStringResource(
                "Disconnect", comment: "Connected apps: button that disconnects an account"))
    }

    static var disconnectZapier: DestructiveConfirmation {
        DestructiveConfirmation(
            prompt: LocalizedStringResource("Disconnect Zapier?", comment: "Confirmation: disconnect Zapier"),
            detail: LocalizedStringResource(
                "Lintel deletes the connection token from your keychain and stops offering Zapier actions. Nothing changes in your Zapier account, and what already ran stays done.",
                comment: "Confirmation detail: what disconnecting Zapier changes"),
            confirmTitle: LocalizedStringResource(
                "Disconnect", comment: "Connected apps: button that disconnects an account"))
    }

    static func removeWebhook(name: String) -> DestructiveConfirmation {
        DestructiveConfirmation(
            prompt: LocalizedStringResource("Remove “\(name)”?", comment: "Confirmation: remove a webhook; its name"),
            detail: LocalizedStringResource(
                "Lintel deletes the webhook’s address and secret from your keychain. You can’t send cards there any more. What was already sent isn’t changed.",
                comment: "Confirmation detail: what removing a webhook changes"),
            confirmTitle: LocalizedStringResource("Remove", comment: "Button that removes the selected ignored app"))
    }
}
