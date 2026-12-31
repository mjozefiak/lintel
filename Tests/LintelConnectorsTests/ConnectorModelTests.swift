import Foundation
import LintelKit
import Testing

@testable import LintelConnectors

@Suite struct ConnectorModelTests {
    @Test func theRegistryFindsEveryConnectorByItsOwnID() {
        let registry = ConnectorRegistry(environment: environment())
        let ids = ConnectorRegistry.all.map { $0.descriptor.id }
        // Stored with every action: an existing value never changes.
        #expect(ids.map(\.rawValue) == ["mail.draft", "calendar.mac"])
        #expect(registry.connectors.map { type(of: $0).descriptor.id } == ids)
        #expect(registry[ConnectorID(rawValue: "mail.draft")] is MailDraftConnector)
        #expect(registry[ConnectorID(rawValue: "calendar.mac")] is CalendarOnThisMacConnector)
        #expect(registry[ConnectorID(rawValue: "jira")] == nil)
    }

    @Test func theFirstConnectorsCallNoHost() {
        for type in ConnectorRegistry.all { #expect(type.descriptor.hosts == .none) }
    }

    /// Every calendar event waits, with guests or without (owner decision 2026-12-23); an email draft never does.
    @Test func aCalendarEventWaitsAndADraftDoesNot() {
        #expect(CalendarOnThisMacConnector.descriptor.hold.duration == .seconds(6))
        #expect(MailDraftConnector.descriptor.hold.duration == nil)
    }

    @Test func onlyAnAppThatCannotInviteDraftsTheInvitationAndOnlyForAGuestWithAnAddress() {
        let guests = [ActionPerson(name: "Ingrid", address: "ingrid@example.com")]
        let unaddressed = [ActionPerson(name: "Ola"), ActionPerson(name: "Jan", address: " ")]
        let calendar = CalendarOnThisMacConnector.descriptor
        #expect(calendar.needsInvitationDraft(eventDraft(guests: guests)))
        #expect(calendar.needsInvitationDraft(eventDraft(guests: unaddressed + guests)))
        #expect(!calendar.needsInvitationDraft(eventDraft()))
        #expect(!calendar.needsInvitationDraft(eventDraft(guests: unaddressed)))
        #expect(!MailDraftConnector.descriptor.needsInvitationDraft(eventDraft(guests: guests)))
        #expect(!MailDraftConnector.descriptor.needsInvitationDraft(mailDraft()))
    }

    /// Removal is offered only by an app that says it can: these two add and never remove.
    @Test func theFirstConnectorsRemoveNothing() async {
        for connector in ConnectorRegistry(environment: environment()).connectors {
            await #expect(throws: ConnectorError.unsupported) {
                try await connector.revert(remoteID: "r", kind: .event)
            }
        }
    }

    @Test func theCardsHaveTheFieldsOfThePrototype() {
        let registry = ConnectorRegistry(environment: environment())
        func fields(_ id: String, _ kind: ActionKind) -> [ActionFieldSpec] {
            registry[ConnectorID(rawValue: id)]?.fieldSpecs(for: .native(kind)) ?? []
        }
        #expect(fields("mail.draft", .mail).map(\.id.rawValue) == ["to", "cc", "subject", "body"])
        #expect(fields("mail.draft", .mail).filter(\.isRequired).map(\.id) == [.to])
        let event = fields("calendar.mac", .event)
        #expect(event.map(\.id.rawValue) == ["title", "when", "guests", "description", "calendar"])
        #expect(event.filter(\.isRequired).map(\.id) == [.when])
        #expect(event.filter { !$0.isEditable }.map(\.id) == [.calendar])
        #expect(fields("mail.draft", .event).isEmpty)
        #expect(fields("calendar.mac", .mail).isEmpty)
    }

    @Test func everyErrorKeepsItsMeaningOnTheCardAndLogsACodeWithoutItsContent() {
        let field = ActionFieldID(rawValue: "component")
        let expected: [(ConnectorError, ActionFailure)] = [
            (.offline, .offline), (.notConnected, .notConnected), (.signInExpired, .signInExpired),
            (.forbidden, .forbidden), (.notFound, .notFound), (.rateLimited, .rateLimited), (.timeout, .timeout),
            (.needsField(field), .needsField(field)), (.rejected(httpStatus: 400), .rejected),
            (.serverError(httpStatus: 503), .serverError), (.schemaChanged, .schemaChanged),
            (.unsupportedField("Secret"), .unsupportedField("Secret")), (.unknownOutcome, .unknownOutcome),
            (.unsupported, .unsupported),
        ]
        for (error, failure) in expected {
            #expect(error.failure == failure)
            #expect(error.code == String(describing: error).prefix { $0 != "(" })
        }
        #expect(Set(expected.map(\.0.code)).count == expected.count)
    }
}
