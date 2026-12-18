import Foundation
import LintelKit

/// Opens a card as a draft in the user's mail app. Nothing is sent: the user sends it there.
///
/// An email goes as a `mailto:` link while it fits, else through the sharing service. An event goes as an email to its
/// guests with an `.ics` file, always through the sharing service, because a link cannot carry a file.
public struct MailDraftConnector: Connector {
    public static let descriptor = ConnectorDescriptor(
        id: ConnectorID(rawValue: "mail.draft"),
        group: .mailAndCalendar,
        kinds: [.mail],
        layout: .native(.mail),
        auth: .none,
        hosts: .none,
        hold: .none,
        copy: ConnectorCopy(
            name: LocalizedStringResource(
                "connectors.mailDraft.name", defaultValue: "Email", comment: "Actions: an email, as a kind of action"),
            help: nil,
            via: LocalizedStringResource(
                "connectors.mailDraft.via",
                defaultValue: "No mail account is connected, so this opens as a draft in your mail app.",
                comment: "Actions: the line of an email card without a connected mail account")))

    private let environment: ConnectorEnvironment

    public init(environment: ConnectorEnvironment) {
        self.environment = environment
    }

    public func status() async -> ConnectionStatus { .connected(nil) }
    public func connect() async throws(ConnectorError) -> ConnectionStatus { .connected(nil) }
    public func disconnect() async {}
    public func targets() async throws(ConnectorError) -> [ConnectorTarget] { [.native(.mail)] }

    public func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec] {
        guard target == .native(.mail) else { return [] }
        return [
            ActionFieldSpec(
                id: .to,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.to", defaultValue: "To", comment: "Actions: who gets the email")),
                type: .people, isRequired: true),
            ActionFieldSpec(
                id: .cc,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.cc", defaultValue: "Cc", comment: "Actions: who gets a copy of the email")),
                type: .people),
            ActionFieldSpec(
                id: .subject,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.subject", defaultValue: "Subject", comment: "Actions: the email's subject")),
                type: .text),
            ActionFieldSpec(
                id: .body,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.body", defaultValue: "Message", comment: "Actions: the email's text")),
                type: .longText),
        ]
    }

    public func choices(_ request: ActionChoiceRequest) async throws(ConnectorError) -> [ActionChoice] { [] }

    public func execute(
        _ draft: ActionDraft, context: ActionExecutionContext
    ) async throws(ConnectorError) -> ConnectorReceipt {
        switch draft.target {
        case .native(.mail): try await openEmail(draft)
        case .native(.event): try await openInvitation(draft)
        default: throw .unsupported
        }
        return ConnectorReceipt(completedAt: environment.now())
    }

    private func openEmail(_ draft: ActionDraft) async throws(ConnectorError) {
        let to = try draft.addresses(.to)
        let cc = try draft.addresses(.cc)
        let message = MailMessage(to: to, cc: cc, subject: draft.text(.subject), body: draft.text(.body))
        if let link = MailtoURL.make(message) {
            guard await environment.mail.open(link) else { throw .unsupported }
        } else {
            // The sharing service cannot set Cc. Nobody is left out silently: the draft is not opened.
            guard message.cc.isEmpty, await environment.mail.compose(message, attachment: nil) else {
                throw .unsupported
            }
        }
    }

    private func openInvitation(_ draft: ActionDraft) async throws(ConnectorError) {
        let event = try draft.calendarEvent()
        let guests = try draft.addresses(.guests)
        let file: URL
        do {
            file = try await environment.invitations.write(IcsBuilder.file(for: event, stamp: environment.now()))
        } catch {
            throw .serverError(httpStatus: nil)
        }
        let message = MailMessage(to: guests, subject: event.title, body: event.details)
        guard await environment.mail.compose(message, attachment: file) else {
            await environment.invitations.discard(file)
            throw .unsupported
        }
    }
}
