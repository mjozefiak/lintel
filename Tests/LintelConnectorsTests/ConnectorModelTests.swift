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

    @Test func onlyAnEventWithGuestsWaits() {
        let guest = ActionPerson(name: "Ingrid")
        let calendar = CalendarOnThisMacConnector.descriptor.hold
        #expect(calendar.duration(for: eventDraft()) == nil)
        #expect(calendar.duration(for: eventDraft(guests: [guest])) == .seconds(6))
        #expect(MailDraftConnector.descriptor.hold.duration(for: mailDraft()) == nil)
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
