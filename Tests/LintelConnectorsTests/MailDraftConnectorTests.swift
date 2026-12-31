import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import LintelConnectors

@MainActor
@Suite struct MailDraftConnectorTests {
    private let mail = FakeMailComposer()

    // MARK: mailto

    @Test func theLinkCarriesEveryFieldEncoded() throws {
        let message = MailMessage(
            to: ["ingrid@nordlys.example", "a+b@x.example"], cc: ["marek@brightline.example"],
            subject: "Start: 50% & więcej?", body: "Cześć,\n\nżółw = 1 + 1")
        let link = try #require(MailtoURL.make(message))
        #expect(
            link.absoluteString
                == "mailto:ingrid@nordlys.example,a%2Bb@x.example?cc=marek@brightline.example"
                + "&subject=Start%3A%2050%25%20%26%20wi%C4%99cej%3F"
                + "&body=Cze%C5%9B%C4%87%2C%0D%0A%0D%0A%C5%BC%C3%B3%C5%82w%20%3D%201%20%2B%201")
    }

    @Test func aValueCannotAddAHeaderOrARecipient() throws {
        let message = MailMessage(
            to: ["a@x.example?bcc=b@x.example", "c@x.example,d@x.example"],
            subject: "Hi\r\nBcc: e@x.example", body: "&bcc=f@x.example")
        let link = try #require(MailtoURL.make(message)).absoluteString
        #expect(link.components(separatedBy: "?").count == 2)
        #expect(link.components(separatedBy: "&").count == 2)
        #expect(link.components(separatedBy: ",").count == 2)
        #expect(message.subject == "Hi Bcc: e@x.example")
    }

    @Test func emptyFieldsAreLeftOutOfTheLink() {
        #expect(MailtoURL.make(MailMessage(to: [], subject: "", body: ""))?.absoluteString == "mailto:")
    }

    // MARK: The switch at 2000 characters

    /// The length that counts is the encoded one: `ż` is six characters of the link.
    @Test(arguments: [("a", 1), ("ż", 6)])
    func aLinkOf2000CharactersIsALinkAndALongerOneGoesToTheSharingService(unit: String, width: Int) async throws {
        let empty = try #require(MailtoURL.make(MailMessage(to: ["a@x.example"], subject: "", body: "b")))
        let room = 2000 - (empty.absoluteString.count - 1)
        let fill = String(repeating: unit, count: room / width) + String(repeating: "a", count: room % width)
        let connector = MailDraftConnector(environment: environment(mail: mail))
        let to = [ActionPerson(name: "A", address: "a@x.example")]

        _ = try await connector.execute(mailDraft(to: to, subject: "", body: fill))
        guard case .link(let link) = mail.calls.first else {
            Issue.record("2000 characters still fit in a link")
            return
        }
        #expect(link.absoluteString.count == 2000)

        _ = try await connector.execute(mailDraft(to: to, subject: "", body: fill + "a"))
        #expect(
            mail.calls.last
                == .message(MailMessage(to: ["a@x.example"], subject: "", body: fill + "a"), attachment: nil))
    }

    @Test func aLongEmailWithCcIsNotOpenedWithoutIt() async {
        let connector = MailDraftConnector(environment: environment(mail: mail))
        let draft = mailDraft(
            cc: [ActionPerson(name: "Marek", address: "marek@brightline.example")],
            body: String(repeating: "a", count: 3000))
        let found = await failure(of: draft, in: connector)
        #expect(found == .unsupported)
        #expect(mail.calls.isEmpty)
    }

    // MARK: Emails

    @Test func aPersonWithoutAnAddressIsLeftToTheUser() async throws {
        let connector = MailDraftConnector(environment: environment(mail: mail))
        let receipt = try await connector.execute(
            mailDraft(to: [ActionPerson(name: "Ingrid"), ActionPerson(name: "Ola", address: " ")], body: ""))
        #expect(mail.calls == [.link(try #require(URL(string: "mailto:?subject=Recap")))])
        #expect(receipt == ActionReceipt(completedAt: completion))
    }

    @Test func noMailAppIsAnErrorNotADoneAction() async {
        mail.opens = false
        let connector = MailDraftConnector(environment: environment(mail: mail))
        for draft in [mailDraft(), mailDraft(body: String(repeating: "a", count: 3000))] {
            let found = await failure(of: draft, in: connector)
            #expect(found == .unsupported)
        }
        #expect(mail.calls.count == 2)
    }

    @Test func onlyAnEmailAndAnEventBecomeADraft() async {
        let connector = MailDraftConnector(environment: environment(mail: mail))
        for target in [ActionDraft.Target.native(.task), .tool(name: "send", schemaFingerprint: "f")] {
            var draft = mailDraft()
            draft.target = target
            let found = await failure(of: draft, in: connector)
            #expect(found == .unsupported)
        }
        #expect(mail.calls.isEmpty)
    }

    // MARK: Addresses

    /// Each breaks one rule; most of them have their single `@`, so no other rule refuses them.
    nonisolated static let refused = [
        "a@x.example\r\nBcc:", "a@x.example,evil", "a@x.example;evil", "a@x.example evil",
        "a@x.example\u{A0}evil", "a@x.example\u{0}", "<a@x.example", "a@x.example>", "\"a\"@x.example",
        "a@x.example,\u{301}", "a@x.example,evil@y.example", "b@x.example\r\nBcc: z@y.example", "ingrid", "@x.example",
        "a@", "a@@x.example", "a@x.example@evil.example",
        // Characters that draw nothing or turn the text around (Unicode category Cf).
        "a@x\u{200B}.example", "a\u{2060}@x.example", "a@x.\u{202E}example", "a@x.exa\u{200D}mple",
    ]

    /// The bad address stands next to a good one: the draft is refused, never opened without it.
    private func people(with address: String) -> [ActionPerson] {
        [ActionPerson(name: "Ola", address: "ola@x.example"), ActionPerson(name: "A", address: address)]
    }

    @Test(arguments: refused)
    func anEmailWithARefusedAddressIsNotOpened(address: String) async {
        let connector = MailDraftConnector(environment: environment(mail: mail))
        // A short text would go as a link, a long one through the sharing service.
        for body in ["Hi", String(repeating: "a", count: 3000)] {
            let to = await failure(of: mailDraft(to: people(with: address), body: body), in: connector)
            #expect(to == .needsField(.to))
            let cc = await failure(of: mailDraft(cc: people(with: address), body: body), in: connector)
            #expect(cc == .needsField(.cc))
        }
        #expect(mail.calls.isEmpty)
    }

    @Test(arguments: refused)
    func anInvitationWithARefusedAddressIsNotOpenedOrWritten(address: String) async {
        let folder = TemporaryFolder()
        let connector = MailDraftConnector(environment: environment(mail: mail, invitations: folder.url))
        let found = await failure(of: eventDraft(guests: people(with: address)), in: connector)
        #expect(found == .needsField(.guests))
        #expect(mail.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
    }

    @Test func aPlusAddressAndAPolishDomainPass() async throws {
        let folder = TemporaryFolder()
        let connector = MailDraftConnector(environment: environment(mail: mail, invitations: folder.url))
        let addresses = ["a+b@x.example", "jan@żółć.example"]
        let people = addresses.map { ActionPerson(name: "A", address: " \($0)\n") }

        _ = try await connector.execute(mailDraft(to: people, body: ""))
        // RFC 6068 allows percent-encoded UTF-8 in the domain.
        let link = "mailto:a%2Bb@x.example,jan@%C5%BC%C3%B3%C5%82%C4%87.example?subject=Recap"
        #expect(mail.calls == [.link(try #require(URL(string: link)))])
        let plain = MailMessage(to: addresses, subject: "Recap", body: "")
        #expect(mail.calls.first == .link(try #require(MailtoURL.make(plain))))

        _ = try await connector.execute(eventDraft(guests: people))
        guard case .message(let message, _) = mail.calls.last else {
            Issue.record("the invitation goes through the sharing service")
            return
        }
        #expect(message.to == addresses)
    }

    // MARK: Invitations

    /// The text is short enough for a link, which cannot carry the file.
    @Test func anInvitationGoesThroughTheSharingServiceWithAnIcsFile() async throws {
        let folder = TemporaryFolder()
        let connector = MailDraftConnector(environment: environment(mail: mail, invitations: folder.url))
        let guests = [ActionPerson(name: "Ingrid", address: "ingrid@nordlys.example"), ActionPerson(name: "Marek")]
        _ = try await connector.execute(eventDraft(guests: guests))

        guard case .message(let message, let attachment) = mail.calls.first, mail.calls.count == 1 else {
            Issue.record("expected one message, got \(mail.calls.count) calls")
            return
        }
        #expect(message == MailMessage(to: ["ingrid@nordlys.example"], subject: "Kick-off", body: "Plan"))
        let file = try #require(attachment)
        #expect(file.pathExtension == "ics")
        let event = CalendarEvent(title: "Kick-off", start: start, end: start + 3600, details: "Plan")
        let contents = try Data(contentsOf: file)
        #expect(contents == IcsBuilder.file(for: event, stamp: completion))
        #expect(!String(decoding: contents, as: UTF8.self).contains("nordlys"), "the file names no guest")
    }

    @Test func aRefusedInvitationLeavesNoFile() async throws {
        mail.opens = false
        let folder = TemporaryFolder()
        let connector = MailDraftConnector(environment: environment(mail: mail, invitations: folder.url))
        let found = await failure(of: eventDraft(), in: connector)
        #expect(found == .unsupported)
        #expect(mail.calls.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).isEmpty)
    }

    @Test func anInvitationNeedsATime() async {
        let connector = MailDraftConnector(environment: environment(mail: mail))
        let found = await failure(of: eventDraft(when: .empty), in: connector)
        #expect(found == .needsField(.when))
        #expect(mail.calls.isEmpty)
    }

    @Test func aFileThatCannotBeWrittenOpensNothing() async {
        let connector = MailDraftConnector(
            environment: environment(mail: mail, invitations: URL(filePath: "/dev/null/lintel")))
        let found = await failure(of: eventDraft(), in: connector)
        #expect(found == .serverError(httpStatus: nil))
        #expect(mail.calls.isEmpty)
    }
}
