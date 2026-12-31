import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// Gmail and Google Calendar over a server in memory: nothing is ever sent. Every address, mail and event here is
/// invented.
@Suite struct GoogleConnectorTests {
    static let id = GoogleConnector.descriptor.id
    static let account = "ola@example.com"
    static let other = "bob@example.net"
    static let sent = #"{"id":"mail123","threadId":"thread123"}"#
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    private let keychain = FakeKeychain()
    private let server = FakeConnectorServer()
    private var environment: ConnectorEnvironment { environment(admitted: [Self.id]) }

    private func environment(
        admitted: Set<ConnectorID>, browser: @escaping BrowserOpener = { _ in false }
    ) -> ConnectorEnvironment {
        ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            now: { completion }, network: server.network(keychain: keychain, admitted: admitted, browser: browser))
    }

    /// A connected account with itself picked, over a server that answers as Google does when all is well.
    private func connected(
        picked: Bool = true, scopes: [String] = GoogleConnector.scopes,
        reply: @escaping @Sendable (ConnectorRequest) -> FakeConnectorServer.Reply = Self.google
    ) throws -> GoogleConnector {
        let environment = environment
        try environment.tokens.save(
            StoredTokens(access: "access-1", refresh: "refresh-1", scopes: scopes, account: Self.account),
            for: Self.id)
        try environment.trialSettings.save(fields: ["clientID": "client-1", "clientSecret": "s3cret"], for: Self.id)
        if picked {
            try environment.trialSettings.pick(
                [.recipient: Self.account, .calendar: "primary"], title: "Ola", for: Self.id)
        }
        server.answers(reply)
        return GoogleConnector(environment: environment)
    }

    static let google: @Sendable (ConnectorRequest) -> FakeConnectorServer.Reply = { request in
        if request.url.host() == "gmail.googleapis.com" { return .json(sent) }
        switch request.method {
        case "POST": return .json(event(posted(request)["id"] as? String ?? ""))
        case "DELETE": return .status(204)
        default: return .json(event(request.url.lastPathComponent))
        }
    }

    static let madeAt = "2026-12-24T10:00:00.000Z"
    static let anHourAfter = "2026-12-24T11:00:00.000Z"
    static let etag = #""3181161784712000""#

    static let soonAfter = "2026-12-24T10:00:09.000Z"

    /// What `meeting()` holds, the way Google writes it: an offset of the calendar's zone, whatever was sent.
    static func content(
        summary: String = #""Przegląd wydania""#, description: String = #""Ustalić termin.""#,
        start: String = #"{"dateTime":"2027-01-15T09:00:00+01:00","timeZone":"Europe/Warsaw"}"#,
        end: String = #"{"dateTime":"2027-01-15T09:30:00+01:00","timeZone":"Europe/Warsaw"}"#
    ) -> String {
        #""summary":\#(summary),"description":\#(description),"start":\#(start),"end":\#(end),"#
    }

    /// Without arguments, the event as Google made it of `meeting()`.
    static func event(
        _ id: String, status: String = "confirmed", guests: [String] = [], updated: String = madeAt,
        extra: String = "", content: String = content()
    ) -> String {
        let attendees = guests.map { #"{"email":"\#($0)"}"# }.joined(separator: ",")
        return #"{"id":"\#(id)","status":"\#(status)","attendees":[\#(attendees)],"#
            + #""created":"\#(madeAt)","updated":"\#(updated)","etag":"\"3181161784712000\"",\#(extra)\#(content)"#
            + #""htmlLink":"https://www.google.com/calendar/event?eid=abc"}"#
    }

    static func posted(_ request: ConnectorRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]) ?? [:]
    }

    static func person(_ address: String?) -> ActionPerson { ActionPerson(name: "Ola", address: address) }

    static func mail(
        to: [String?] = [account], cc: [String] = [], subject: String = "Żółta kartka: podsumowanie",
        body: String = "Cześć,\nzałączam ustalenia ze spotkania.", account: String? = account
    ) -> ActionDraft {
        ActionDraft(
            kind: .mail, connectorID: id, target: .native(.mail),
            values: [
                .init(id: .to, value: .people(to.map(person))),
                .init(id: .cc, value: .people(cc.map(person))),
                .init(id: .subject, value: .text(subject)), .init(id: .body, value: .longText(body)),
            ],
            account: account.map { ActionAccount(id: "sub-1", connectorID: id, appName: "Google", address: $0) })
    }

    static func meeting(
        guests: [String?] = [], title: String = "Przegląd wydania", details: String = "Ustalić termin.",
        calendar: String = "primary", owner: String = account, minutes: Int = 30
    ) -> ActionDraft {
        ActionDraft(
            kind: .event, connectorID: id, target: .native(.event),
            values: [
                .init(id: .title, value: .text(title)),
                .init(
                    id: .when,
                    value: .timeRange(
                        ActionTimeRange(start: start, end: start.addingTimeInterval(Double(minutes) * 60)))),
                .init(id: .guests, value: .people(guests.map(person))),
                .init(id: .details, value: .longText(details)),
                .init(id: .calendar, value: .choice(ActionChoice(id: owner, title: "Ola", value: .text(calendar)))),
            ])
    }

    /// The message of a send request, taken apart.
    private func message(_ request: ConnectorRequest) throws -> (headers: [String: String], body: String) {
        let body = Self.posted(request)
        #expect(Set(body.keys) == ["raw"])
        let raw = try #require(body["raw"] as? String)
        return try GoogleMessageTests.parse(try #require(GoogleMessageTests.decodeBase64URL(raw)))
    }

    private static func addresses(in text: String) -> [String] {
        text.matches(of: /[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+/).map { String($0.output) }
    }

    private var creations: [ConnectorRequest] {
        server.requests.filter { $0.method == "POST" && $0.url.host() == "www.googleapis.com" }
    }

    // MARK: Mail

    @Test func oneClickSendsOneMailWithExactlyTheCardsContent() async throws {
        let google = try connected()
        let receipt = try await google.execute(Self.mail(cc: [Self.account]))
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.url.absoluteString == "https://gmail.googleapis.com/gmail/v1/users/me/messages/send")
        #expect(request.method == "POST" && request.effect == .write)
        #expect(request.headers["Authorization"] == "Bearer access-1")
        let sent = try message(request)
        #expect(sent.headers["From"] == Self.account && sent.headers["To"] == Self.account)
        #expect(sent.headers["Cc"] == Self.account && sent.headers["Bcc"] == nil)
        #expect(sent.headers["Subject"] == "Żółta kartka: podsumowanie")
        #expect(sent.body == "Cześć,\r\nzałączam ustalenia ze spotkania.")
        // Every address in what goes out is the one the permit was given for.
        let everything = sent.headers.values.joined(separator: " ") + " " + sent.body
        #expect(Self.addresses(in: everything).count == 3)
        #expect(Self.addresses(in: everything).allSatisfy { $0 == Self.account })
        // No link to undo by: a sent mail stays sent.
        #expect(receipt.remoteID == nil && receipt.completedAt == completion)
        #expect(receipt.link?.absoluteString == "https://mail.google.com/mail/?authuser=ola@example.com#all/mail123")
    }

    /// The trial writes to the one picked address: any other, anywhere in the mail, sends nothing at all.
    @Test(
        arguments: [
            ([other], []), ([account, other], []), ([account], [other]), (["OLA@example.com"], []),
        ] as [([String], [String])])
    func anotherRecipientSendsNothing(_ to: [String], _ cc: [String]) async throws {
        let google = try connected()
        #expect(await failure(of: Self.mail(to: to, cc: cc), in: google) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    @Test func nothingPickedForTheTrialSendsNothing() async throws {
        let google = try connected(picked: false)
        #expect(await failure(of: Self.mail(), in: google) == .rejected(httpStatus: nil))
        #expect(await failure(of: Self.meeting(), in: google) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
        #expect(try await google.targets().isEmpty)
    }

    /// A person without an address is not left out without a word.
    @Test func aRecipientWithoutAnAddressSendsNothing() async throws {
        let google = try connected()
        #expect(await failure(of: Self.mail(to: []), in: google) == .needsField(.to))
        #expect(await failure(of: Self.mail(to: [nil]), in: google) == .needsField(.to))
        #expect(await failure(of: Self.mail(to: [Self.account, nil]), in: google) == .needsField(.to))
        #expect(await failure(of: Self.mail(to: ["a@b.com, x@y.com"]), in: google) == .needsField(.to))
        #expect(await failure(of: Self.meeting(guests: [nil]), in: google) == .needsField(.guests))
        #expect(server.requests.isEmpty)
    }

    @Test func aCardOfAnotherAccountSendsNothing() async throws {
        let google = try connected()
        #expect(await failure(of: Self.mail(account: Self.other), in: google) == .notConnected)
        #expect(await failure(of: Self.meeting(owner: Self.other), in: google) == .notConnected)
        #expect(server.requests.isEmpty)
    }

    /// One click, one request, whatever comes back: Gmail has nothing that would make a second send harmless.
    @Test(arguments: [
        (FakeConnectorServer.Reply.dropped, ConnectorError.unknownOutcome),
        (.json("not json"), .unknownOutcome), (.status(500), .unknownOutcome), (.status(503), .unknownOutcome),
        (.offline, .offline), (.status(429), .rateLimited), (.status(403), .forbidden),
        (.json(#"{"error":{"errors":[{"reason":"userRateLimitExceeded"}]}}"#, status: 403), .rateLimited),
        (.json(#"{"error":{"errors":[{"reason":"insufficientPermissions"}]}}"#, status: 403), .forbidden),
        (.status(400), .rejected(httpStatus: 400)), (.status(201), .unknownOutcome), (.status(202), .unknownOutcome),
        (.status(408), .unknownOutcome),
    ])
    func aFailedSendIsSentOnce(_ reply: FakeConnectorServer.Reply, _ expected: ConnectorError) async throws {
        let google = try connected { _ in reply }
        #expect(await failure(of: Self.mail(), in: google) == expected)
        #expect(server.requests.count == 1)
    }

    /// A 401 is refreshed once, with the typed secret, and the mail goes once more: the first try was refused.
    @Test func anExpiredTokenIsRefreshedWithTheClientSecret() async throws {
        let google = try connected { request in
            if request.url.path() == "/token" {
                return .json(#"{"access_token":"access-2","token_type":"Bearer","expires_in":3599}"#)
            }
            return request.headers["Authorization"] == "Bearer access-2" ? .json(Self.sent) : .status(401)
        }
        _ = try await google.execute(Self.mail())
        #expect(
            server.requests.map { $0.url.host() } == [
                "gmail.googleapis.com", "oauth2.googleapis.com", "gmail.googleapis.com",
            ])
        let refresh = FakeConnectorServer.body(server.requests[1])
        #expect(refresh.contains("client_secret=s3cret") && refresh.contains("refresh_token=refresh-1"))
    }

    @Test func aRefusedSignInAsksForANewOne() async throws {
        let google = try connected { request in
            request.url.path() == "/token" ? .json(#"{"error":"invalid_grant"}"#, status: 400) : .status(401)
        }
        #expect(await failure(of: Self.mail(), in: google) == .signInExpired)
        #expect(await google.status() == .expired)
        #expect(server.requests.count == 2)
    }

    // MARK: Events

    @Test func oneClickAddsOneEventWithExactlyTheCardsFields() async throws {
        let google = try connected()
        let receipt = try await google.execute(Self.meeting())
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1 && request.method == "POST" && request.effect == .write)
        #expect(
            request.url.absoluteString
                == "https://www.googleapis.com/calendar/v3/calendars/primary/events?sendUpdates=none")
        let body = Self.posted(request)
        #expect(Set(body.keys) == ["id", "summary", "description", "start", "end"])
        #expect(body["summary"] as? String == "Przegląd wydania")
        #expect(body["description"] as? String == "Ustalić termin.")
        let id = try #require(body["id"] as? String)
        #expect(id.wholeMatch(of: /[0-9a-f]{32}/) != nil)
        let zone = TimeZone.current
        for (key, date) in [("start", Self.start), ("end", Self.start.addingTimeInterval(1800))] {
            let moment = try #require(body[key] as? [String: String])
            #expect(moment["timeZone"] == zone.identifier)
            let text = try #require(moment["dateTime"])
            #expect(try Date(text, strategy: .iso8601) == date, "\(text)")
        }
        #expect(receipt.remoteID == id)
        #expect(receipt.link?.absoluteString == "https://www.google.com/calendar/event?eid=abc")
        // The guests, and a hash of what was sent: no word of the meeting is kept.
        let details = try #require(environment.ledger.find(id, for: Self.id)?.details)
        #expect(Set(details.keys) == ["guests", "made"] && details["guests"] == "0")
        #expect(details["made"]?.allSatisfy(\.isHexDigit) == true)
    }

    @Test func aMomentHasItsOffset() {
        let warsaw = TimeZone(identifier: "Europe/Warsaw")!
        let moment = GoogleAPI.moment(Date(timeIntervalSince1970: 1_799_658_000), in: warsaw)
        #expect(moment.dateTime == "2027-01-11T10:00:00+01:00")
        #expect(moment.timeZone == "Europe/Warsaw")
    }

    /// Guests are told only because the card names them, and Lintel does not offer to delete what others have.
    @Test func anEventWithGuestsInvitesThemAndHasNoUndo() async throws {
        let google = try connected()
        let receipt = try await google.execute(Self.meeting(guests: [Self.account]))
        let request = try #require(server.requests.first)
        #expect(request.url.query() == "sendUpdates=all")
        let body = Self.posted(request)
        #expect(body["attendees"] as? [[String: String]] == [["email": Self.account]])
        let text = FakeConnectorServer.body(request)
        #expect(Self.addresses(in: text) == [Self.account])
        #expect(receipt.remoteID == nil && receipt.link != nil)
    }

    @Test func aDescriptionWithATagIsShownAsWritten() {
        #expect(GoogleAPI.description("a < b & <b>x</b>") == "a &lt; b &amp; &lt;b&gt;x&lt;/b&gt;")
        #expect(GoogleAPI.description("Tom & Ola") == "Tom & Ola")
    }

    @Test(
        arguments: [
            ([other], "primary"), ([account, other], "primary"), ([], "ola@example.com"), ([], "PRIMARY"), ([], ""),
        ] as [([String], String)])
    func anotherGuestOrCalendarSendsNothing(_ guests: [String], _ calendar: String) async throws {
        let google = try connected()
        let draft = Self.meeting(guests: guests, calendar: calendar)
        #expect(await failure(of: draft, in: google) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    @Test func anEventThatEndsBeforeItStartsSendsNothing() async throws {
        let google = try connected()
        #expect(await failure(of: Self.meeting(minutes: 0), in: google) == .needsField(.when))
        #expect(server.requests.isEmpty)
    }

    @Test func aLostAnswerIsAskedAboutAndTheEventIsFound() async throws {
        let google = try connected { request in
            request.method == "POST" ? .dropped : Self.google(request)
        }
        let receipt = try await google.execute(Self.meeting())
        #expect(server.requests.map(\.method) == ["POST", "GET"])
        let id = try #require(receipt.remoteID)
        #expect(server.requests.last?.url.lastPathComponent == id)
        #expect(environment.ledger.find(id, for: Self.id)?.details["pending"] == nil)
    }

    /// Lost twice: the next click asks by the same id first and creates nothing when the event is there.
    @Test func tryingAgainAfterAnUncertainCreateFindsTheEventFirst() async throws {
        let google = try connected { request in request.method == "POST" ? .dropped : .offline }
        #expect(await failure(of: Self.meeting(), in: google) == .unknownOutcome)
        #expect(server.requests.map(\.method) == ["POST", "GET"])
        let id = try #require(Self.posted(server.requests[0])["id"] as? String)
        server.answers(Self.google)
        let receipt = try await google.execute(Self.meeting())
        #expect(receipt.remoteID == id)
        #expect(server.requests.map(\.method) == ["POST", "GET", "GET"])
        #expect(environment.ledger.items(for: Self.id).count == 1)
    }

    @Test func tryingAgainWhenTheEventWasNeverMadeSendsTheSameID() async throws {
        let google = try connected { request in request.method == "POST" ? .dropped : .status(404) }
        #expect(await failure(of: Self.meeting(), in: google) == .unknownOutcome)
        server.answers { request in request.method == "GET" ? .status(404) : Self.google(request) }
        _ = try await google.execute(Self.meeting())
        #expect(creations.count == 2)
        #expect(Set(creations.map { Self.posted($0)["id"] as? String }).count == 1)
    }

    /// Without an answer to the question nothing is sent again; this try says why, and the card keeps its warning
    /// about the earlier one.
    @Test func tryingAgainWithoutAnAnswerSendsNothing() async throws {
        let google = try connected { request in request.method == "POST" ? .dropped : .offline }
        #expect(await failure(of: Self.meeting(), in: google) == .unknownOutcome)
        #expect(await failure(of: Self.meeting(), in: google) == .offline)
        #expect(creations.count == 1)
    }

    @Test func anIDThatIsTakenIsTheEventThatIsThere() async throws {
        let google = try connected { request in request.method == "POST" ? .status(409) : Self.google(request) }
        let receipt = try await google.execute(Self.meeting())
        #expect(receipt.remoteID != nil && creations.count == 1)
    }

    @Test(arguments: [
        (FakeConnectorServer.Reply.offline, ConnectorError.offline), (.status(403), .forbidden),
        (.status(429), .rateLimited), (.status(400), .rejected(httpStatus: 400)),
    ])
    func aRefusedEventLeavesNothingBehind(
        _ reply: FakeConnectorServer.Reply, _ expected: ConnectorError
    ) async throws {
        let google = try connected { _ in reply }
        #expect(await failure(of: Self.meeting(), in: google) == expected)
        #expect(server.requests.count == 1)
        #expect(environment.ledger.items(for: Self.id).isEmpty)
    }

    @Test func theEventsIDIsWrittenDownBeforeItIsSent() async throws {
        let ledger = environment.ledger
        let written = Mutex(false)
        let google = try connected { request in
            let id = Self.posted(request)["id"] as? String ?? ""
            written.withLock { $0 = ledger.find(id, for: Self.id) != nil }
            return Self.google(request)
        }
        _ = try await google.execute(Self.meeting())
        #expect(written.withLock { $0 })
    }

    @Test func whatCannotBeWrittenDownIsNotSent() async throws {
        let google = try connected()
        keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        #expect(await failure(of: Self.meeting(), in: google) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    // MARK: The same card again

    private func click(
        _ google: GoogleConnector, _ draft: ActionDraft, card: String
    ) async -> Result<ConnectorReceipt, ConnectorError> {
        do throws(ConnectorError) {
            return .success(try await google.execute(draft, context: ActionExecutionContext(actionID: card)))
        } catch {
            return .failure(error)
        }
    }

    private var sentIDs: [String?] { creations.map { Self.posted($0)["id"] as? String } }

    /// The card is changed after the lost answer: still the same card and the same id, which Google takes once.
    @Test func aChangedCardKeepsItsEventsIDAndTakesTheEventThatIsThere() async throws {
        let google = try connected { $0.method == "POST" ? .dropped : .status(404) }
        _ = await click(google, Self.meeting(), card: "card-1")
        _ = await click(google, Self.meeting(title: "Another title", minutes: 45), card: "card-1")
        #expect(sentIDs.count == 2 && sentIDs[0] == sentIDs[1])

        server.answers(Self.google)
        let receipt = try await click(google, Self.meeting(title: "A third title"), card: "card-1").get()
        #expect(receipt.remoteID == sentIDs[0])
        #expect(creations.count == 2)
    }

    /// What is found was made with the card as it was then; only then is it said.
    @Test func anEventFoundAfterAnEditIsSaidToHoldTheEarlierContent() async throws {
        let google = try connected()
        #expect(try await click(google, Self.meeting(), card: "card-1").get().holdsEarlierContent == false)
        #expect(try await click(google, Self.meeting(), card: "card-1").get().holdsEarlierContent == false)
        let edited = Self.meeting(title: "Another title")
        #expect(try await click(google, edited, card: "card-1").get().holdsEarlierContent)
    }

    /// A later try that made the event itself holds what the card said then; tries with other words that did not answer
    /// leave it open which of them it was.
    @Test func anEventALaterTryMadeHoldsThatTrysContent() async throws {
        let google = try connected { $0.method == "POST" ? .dropped : .status(404) }
        _ = await click(google, Self.meeting(), card: "card-1")
        server.answers { $0.method == "POST" ? Self.google($0) : .status(404) }
        let edited = Self.meeting(title: "Another title")
        #expect(try await click(google, edited, card: "card-1").get().holdsEarlierContent == false)
        server.answers(Self.google)
        #expect(try await click(google, edited, card: "card-1").get().holdsEarlierContent == false)

        server.answers { $0.method == "POST" ? .dropped : .status(404) }
        _ = await click(google, Self.meeting(), card: "card-2")
        _ = await click(google, edited, card: "card-2")
        server.answers(Self.google)
        // Which of the two made it is not known, so the later words may not be in it either.
        #expect(try await click(google, edited, card: "card-2").get().holdsEarlierContent)
    }

    @Test func twoCardsWithTheSameWordsAreTwoEvents() async throws {
        let google = try connected { $0.method == "POST" ? .dropped : .status(404) }
        _ = await click(google, Self.meeting(), card: "card-1")
        _ = await click(google, Self.meeting(), card: "card-2")
        #expect(sentIDs.count == 2 && sentIDs[0] != sentIDs[1])
    }

    /// The app lost the result of a create that worked: the next click of that card finds the event, with guests too.
    /// After Undo the try is used up, and the card's next click is a new event.
    @Test func aDoneCardFindsItsEventUntilItIsUndone() async throws {
        let google = try connected()
        let first = try await click(google, Self.meeting(), card: "card-1").get()
        let again = try await click(google, Self.meeting(), card: "card-1").get()
        #expect(again.remoteID == first.remoteID && creations.count == 1)

        try await google.revert(remoteID: try #require(first.remoteID), kind: .event)
        #expect(environment.ledger.items(for: Self.id).isEmpty)
        let new = try await click(google, Self.meeting(), card: "card-1").get()
        #expect(creations.count == 2 && new.remoteID != first.remoteID)

        _ = try await click(google, Self.meeting(guests: [Self.account]), card: "card-2").get()
        _ = try await click(google, Self.meeting(guests: [Self.account]), card: "card-2").get()
        #expect(creations.count == 3)
    }

    /// The guests of the event that is there count, not those of the card as it is now.
    @Test func anEventFoundWithGuestsHasNoUndo() async throws {
        let google = try connected { $0.method == "POST" ? .dropped : .status(404) }
        _ = await click(google, Self.meeting(guests: [Self.account]), card: "card-1")
        let id = try #require(sentIDs.first ?? nil)
        server.answers { _ in .json(Self.event(id, guests: [Self.account])) }
        let receipt = try await click(google, Self.meeting(), card: "card-1").get()
        #expect(receipt.remoteID == nil && creations.count == 1)
    }

    /// The event of the earlier try is in another account's calendar, which says nothing to this one.
    @Test func aCardWhoseAccountChangedSinceTheTrySendsNothing() async throws {
        let google = try connected { $0.method == "POST" ? .dropped : .status(404) }
        _ = await click(google, Self.meeting(), card: "card-1")
        try environment.tokens.save(
            StoredTokens(access: "b", refresh: "r", scopes: GoogleConnector.scopes, account: Self.other), for: Self.id)
        try environment.trialSettings.pick(
            [.calendar: "primary", .recipient: Self.other], title: Self.other, for: Self.id)
        let sent = server.requests.count
        let again = GoogleConnector(environment: environment)
        let result = await click(again, Self.meeting(owner: Self.other), card: "card-1")
        #expect((try? result.get()) == nil)
        #expect(server.requests.count == sent)
    }

    // MARK: Undo

    @Test func undoDeletesTheEventLintelAdded() async throws {
        let google = try connected()
        let id = try #require(try await google.execute(Self.meeting()).remoteID)
        try await google.revert(remoteID: id, kind: .event)
        #expect(server.requests.map(\.method) == ["POST", "GET", "DELETE"])
        #expect(
            server.requests.last?.url.absoluteString
                == "https://www.googleapis.com/calendar/v3/calendars/primary/events/\(id)?sendUpdates=none")
        #expect(environment.ledger.find(id, for: Self.id) == nil)
    }

    /// The user invited someone in Calendar since: deleting would take it from them too.
    @Test func undoLeavesAnEventThatGotGuests() async throws {
        let google = try connected()
        let id = try #require(try await google.execute(Self.meeting()).remoteID)
        server.answers { _ in .json(Self.event(id, guests: [Self.other])) }
        let error = await connectorError { () throws(ConnectorError) in
            try await google.revert(remoteID: id, kind: .event)
        }
        #expect(error == .changedSince)
        #expect(server.requests.map(\.method) == ["POST", "GET"])
    }

    @Test(arguments: [
        event("x", updated: anHourAfter), event("x", extra: #""attachments":[{"fileUrl":"https://x.example"}],"#),
    ])
    func undoLeavesAnEventThatWasChanged(_ now: String) async throws {
        let google = try connected()
        let id = try #require(try await google.execute(Self.meeting()).remoteID)
        server.answers { _ in .json(now) }
        let error = await connectorError { () throws(ConnectorError) in
            try await google.revert(remoteID: id, kind: .event)
        }
        #expect(error == .changedSince)
        #expect(server.requests.map(\.method) == ["POST", "GET"])
        #expect(environment.ledger.find(id, for: Self.id) != nil)
    }

    /// Google's own time of change cannot tell a person's early change from its finishing, so the words decide.
    @Test(arguments: [
        event("x", updated: soonAfter, content: content(summary: #""Przegląd wydania 2""#)),
        event("x", content: content(description: #""Ustalić termin. I salę.""#)),
        event("x", content: content(description: "null")),
        event("x", content: content(start: #"{"dateTime":"2027-01-15T09:15:00+01:00"}"#)),
        event("x", content: content(end: #"{"dateTime":"2027-01-15T10:00:00+01:00"}"#)),
        event("x", extra: #""location":"Sala 2","#),
        event("x", extra: #""reminders":{"useDefault":false},"#),
        event("x", extra: #""reminders":{"useDefault":true,"overrides":[{"method":"popup","minutes":5}]},"#),
        event("x", extra: #""recurrence":["RRULE:FREQ=WEEKLY"],"#),
        // What cannot be compared stays too.
        event("x", content: content(start: #"{"date":"2027-01-15"}"#)),
        event("x", content: content(end: #"{"dateTime":"soon"}"#)),
        event("x", content: ""),
    ])
    func undoLeavesAnEventThatNoLongerReadsAsItWasSent(_ now: String) async throws {
        let google = try connected()
        let id = try #require(try await google.execute(Self.meeting()).remoteID)
        server.answers { _ in .json(now) }
        let error = await connectorError { () throws(ConnectorError) in
            try await google.revert(remoteID: id, kind: .event)
        }
        #expect(error == .changedSince)
        #expect(server.requests.map(\.method) == ["POST", "GET"])
        #expect(environment.ledger.find(id, for: Self.id) != nil)
    }

    /// Google writes a time, an empty field and the ends of lines its own way, and fills in defaults.
    @Test(arguments: [
        event(
            "x",
            content: content(
                start: #"{"dateTime":"2027-01-15T08:00:00Z","timeZone":"UTC"}"#,
                end: #"{"dateTime":"2027-01-15T08:30:00.000Z"}"#)),
        event(
            "x", updated: soonAfter,
            content: content(summary: #""Przegląd wydania ""#, description: #""Ustalić termin.\r\n""#)),
        event("x", extra: #""location":"","reminders":{"useDefault":true},"recurrence":[],"#),
    ])
    func undoDeletesAnEventThatGoogleOnlyWroteItsOwnWay(_ now: String) async throws {
        let google = try connected()
        let id = try #require(try await google.execute(Self.meeting()).remoteID)
        server.answers { $0.method == "GET" ? .json(now) : .status(204) }
        try await google.revert(remoteID: id, kind: .event)
        #expect(server.requests.map(\.method) == ["POST", "GET", "DELETE"])
    }

    /// A description with a tag is sent escaped; an empty one is not sent at all.
    @Test(arguments: [("<b> i koniec", #""&lt;b&gt; i koniec""#), ("", "null")])
    func undoKnowsTheDescriptionItSent(_ details: String, _ read: String) async throws {
        let google = try connected()
        let id = try #require(try await google.execute(Self.meeting(details: details)).remoteID)
        server.answers { request in
            request.method == "GET"
                ? .json(Self.event(id, content: Self.content(description: read))) : .status(204)
        }
        try await google.revert(remoteID: id, kind: .event)
        #expect(server.requests.last?.method == "DELETE")
    }

    /// The event of a try without an answer is found later: it may hold the words of any of the tries, and only those.
    @Test(arguments: [
        ("Przegląd wydania", true), ("Another title", true), ("Changed in the calendar", false),
    ])
    func undoOfAFoundEventComparesItWithWhatTheTriesSent(_ title: String, _ deletes: Bool) async throws {
        let google = try connected { $0.method == "POST" ? .dropped : .status(404) }
        let edited = Self.meeting(title: "Another title")
        _ = await click(google, Self.meeting(), card: "card-1")
        _ = await click(google, edited, card: "card-1")
        let id = try #require(sentIDs.first ?? nil)
        server.answers { request in
            request.method == "DELETE"
                ? .status(204) : .json(Self.event(id, content: Self.content(summary: "\"\(title)\"")))
        }
        let receipt = try await click(google, edited, card: "card-1").get()
        #expect(receipt.remoteID == id)
        _ = await connectorError { () throws(ConnectorError) in
            try await google.revert(remoteID: id, kind: .event)
        }
        #expect((server.requests.last?.method == "DELETE") == deletes)
    }

    /// An entry that does not say what was sent allows no delete.
    @Test func undoDeletesNothingWithoutWhatWasSent() async throws {
        let google = try connected()
        try environment.ledger.record(
            CreatedItem(id: "x", account: Self.account, targets: [.calendar: "primary"], details: ["guests": "0"]),
            for: Self.id)
        server.answers { _ in .json(Self.event("x")) }
        let error = await connectorError { () throws(ConnectorError) in
            try await google.revert(remoteID: "x", kind: .event)
        }
        #expect(error == .changedSince)
        #expect(server.requests.map(\.method) == ["GET"])
    }

    /// The delete names the version that was read, so a change in between keeps the event.
    @Test func undoDeletesOnlyTheVersionItRead() async throws {
        let google = try connected()
        let id = try #require(try await google.execute(Self.meeting()).remoteID)
        server.answers { request in request.method == "DELETE" ? .status(412) : Self.google(request) }
        let error = await connectorError { () throws(ConnectorError) in
            try await google.revert(remoteID: id, kind: .event)
        }
        #expect(error == .changedSince)
        #expect(server.requests.last?.headers["If-Match"] == Self.etag)
        #expect(environment.ledger.find(id, for: Self.id) != nil)
    }

    @Test(arguments: [
        #"{"id":"x","status":"confirmed"}"#, event("x", updated: "yesterday"),
        event("x").replacingOccurrences(of: "etag", with: "other"),
    ])
    func undoDeletesNothingAfterAReadItCannotTrust(_ now: String) async throws {
        let google = try connected()
        let id = try #require(try await google.execute(Self.meeting()).remoteID)
        server.answers { _ in .json(now) }
        let error = await connectorError { () throws(ConnectorError) in
            try await google.revert(remoteID: id, kind: .event)
        }
        #expect(error != nil && error != .changedSince)
        #expect(server.requests.map(\.method) == ["POST", "GET"])
        #expect(environment.ledger.find(id, for: Self.id) != nil)
    }

    @Test(arguments: [
        ("GET", FakeConnectorServer.Reply.status(404)), ("GET", .status(410)),
        ("GET", .json(Self.event("x", status: "cancelled"))), ("DELETE", .status(404)), ("DELETE", .status(410)),
    ])
    func undoOfAnEventThatIsGoneSucceeds(_ method: String, _ reply: FakeConnectorServer.Reply) async throws {
        let google = try connected()
        let id = try #require(try await google.execute(Self.meeting()).remoteID)
        server.answers { request in request.method == method ? reply : Self.google(request) }
        try await google.revert(remoteID: id, kind: .event)
        #expect(environment.ledger.find(id, for: Self.id) == nil)
    }

    @Test func undoRefusesBeforeAnyRequest() async throws {
        let google = try connected()
        try environment.ledger.record(
            CreatedItem(
                id: "guests", account: Self.account, targets: [.calendar: "primary"], details: ["guests": "1"]),
            for: Self.id)
        try environment.ledger.record(
            CreatedItem(
                id: "theirs", account: Self.other, targets: [.calendar: "primary"], details: ["guests": "0"]),
            for: Self.id)
        try environment.ledger.record(
            CreatedItem(
                id: "work", account: Self.account, targets: [.calendar: "work"], details: ["guests": "0"]),
            for: Self.id)
        let attempts: [(String, ConnectorError)] = [
            ("unknown", .notFound), ("guests", .unsupported), ("theirs", .notConnected),
            ("work", .rejected(httpStatus: nil)),
        ]
        for (remoteID, expected) in attempts {
            let error = await connectorError { () throws(ConnectorError) in
                try await google.revert(remoteID: remoteID, kind: .event)
            }
            #expect(error == expected, "\(remoteID)")
        }
        #expect(server.requests.isEmpty)
    }

    // MARK: Card

    @Test func theCardsSayWhoTheTrialWritesToAndWhichCalendar() throws {
        let google = try connected()
        let mail = google.fieldSpecs(for: .native(.mail))
        #expect(mail.map(\.id) == [.to, .cc, .subject, .body])
        #expect(mail.filter(\.isRequired).map(\.id) == [.to])
        #expect(mail.first { $0.id == .to }?.hint != nil)
        let event = google.fieldSpecs(for: .native(.event))
        #expect(event.map(\.id) == [.title, .when, .guests, .details, .calendar])
        #expect(event.first { $0.id == .guests }?.hint != nil)
        let calendar = try #require(event.last)
        #expect(!calendar.isEditable && calendar.isRequired)
        #expect(calendar.defaultValue == .choice(ActionChoice(id: Self.account, title: "Ola", value: .text("primary"))))
        #expect(GoogleConnector.descriptor.hold.duration == .seconds(10))
        #expect(!GoogleConnector.descriptor.draftsInvitation)
    }

    @Test(arguments: [
        (GoogleConnector.scopes, [ConnectorTarget.native(.mail), .native(.event)]),
        ([GoogleAPI.gmailScope], [.native(.mail)]), ([GoogleAPI.calendarScope], [.native(.event)]), ([], []),
    ])
    func onlyWhatWasAllowedIsOffered(_ scopes: [String], _ targets: [ConnectorTarget]) async throws {
        let google = try connected(scopes: scopes)
        #expect(try await google.targets() == targets)
    }

    @Test func theTrialPageOffersTheAccountItself() async throws {
        let google = try connected()
        let targets = try await google.trialTargets()
        #expect(targets.map(\.id) == [Self.account])
        #expect(targets.first?.values == [.recipient: Self.account, .calendar: "primary"])
        #expect(server.requests.isEmpty)
    }

    // MARK: Connecting

    @Test func anAppThatIsNotAdmittedSendsNothingAtAll() async throws {
        let environment = environment(admitted: []) { _ in true }
        try environment.tokens.save(
            StoredTokens(access: "a", scopes: GoogleConnector.scopes, account: Self.account), for: Self.id)
        try environment.trialSettings.pick([.recipient: Self.account, .calendar: "primary"], for: Self.id)
        try environment.trialSettings.save(fields: ["clientID": "c", "clientSecret": "s"], for: Self.id)
        let google = GoogleConnector(environment: environment)
        #expect(await failure(of: Self.mail(), in: google) == .rejected(httpStatus: nil))
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) { try await google.connect() }
        await google.disconnect()
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: [([:], "google.clientID"), (["clientID": "c"], "google.clientSecret")])
    func withoutWhatMustBeTypedThereIsNoSignIn(_ typed: [String: String], _ missing: String) async throws {
        let opened = CountLatch()
        let environment = environment(admitted: [Self.id]) { _ in
            opened.increment()
            return true
        }
        try environment.trialSettings.save(fields: typed, for: Self.id)
        let google = GoogleConnector(environment: environment)
        let error = await connectorError { () throws(ConnectorError) in _ = try await google.connect() }
        #expect(error == .needsField(ActionFieldID(rawValue: missing)))
        #expect(error.flatMap(GoogleConnector.trialSentence) != nil)
        #expect(opened.count == 0 && server.requests.isEmpty)
    }

    @Test func eachMissingPermissionHasItsSentence() {
        let all = GoogleConnector.scopes
        #expect(GoogleConnector.missingPermission(in: all) == nil)
        #expect(GoogleConnector.missingPermission(in: nil) == nil)
        let cases = [
            all.filter { $0 != GoogleAPI.gmailScope }, all.filter { $0 != GoogleAPI.calendarScope },
            GoogleAPI.identityScopes,
        ].map(GoogleConnector.missingPermission)
        #expect(cases == [.googleSending, .googleEvents, .googlePermissions])
        for missing in cases.compactMap({ $0 }) {
            #expect(GoogleConnector.trialSentence(for: .needsField(missing)) != nil)
        }
        #expect(GoogleConnector.trialSentence(for: .offline) == nil)
    }

    /// The server of a sign-in: a token with `scopes`, the account's address, and a revocation.
    private func signInAnswers(scopes: [String]) {
        let granted = scopes.joined(separator: " ")
        server.answers { request in
            switch request.url.path() {
            case "/token":
                .json(
                    #"{"access_token":"tok","refresh_token":"ref","token_type":"Bearer","expires_in":3599,"#
                        + #""scope":"\#(granted)"}"#)
            case "/revoke": .status(200)
            default: .json(#"{"sub":"sub-1","email":"ola@example.com","email_verified":true}"#)
            }
        }
    }

    /// The browser of the test: it comes back with a code, and what the sign-in page was asked is kept.
    private func signingIn(_ page: Page) -> ConnectorEnvironment {
        environment(admitted: [Self.id]) { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems ?? []
            var query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
            query["host"] = url.host()
            page.query.withLock { [query] in $0 = query }
            let port = query["redirect_uri"].flatMap { URL(string: $0)?.port }.flatMap { UInt16(exactly: $0) }
            guard let port, let client = await LoopbackClient(port: port) else { return false }
            client.send(
                getRequest("/callback?code=c0de&state=\(query["state"] ?? "")", host: "127.0.0.1:\(port)"))
            _ = await client.answer()
            return true
        }
    }

    private final class Page: Sendable {
        let query = Mutex<[String: String]>([:])
    }

    @Test func connectingPicksTheOwnAddressAndDisconnectRevokes() async throws {
        let page = Page()
        let environment = signingIn(page)
        try environment.trialSettings.save(fields: ["clientID": "client-1", "clientSecret": "s3cret"], for: Self.id)
        signInAnswers(scopes: GoogleConnector.scopes)
        let google = GoogleConnector(environment: environment)
        let status = try await google.connect()
        guard case .connected(let account) = status else {
            Issue.record("not connected: \(status)")
            return
        }
        #expect(account?.address == Self.account && account?.id == "sub-1")
        let query = page.query.withLock { $0 }
        #expect(query["host"] == "accounts.google.com")
        #expect(query["scope"] == GoogleConnector.scopes.joined(separator: " "))
        #expect(query["access_type"] == "offline" && query["prompt"] == "consent")
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["client_secret"] == nil, "the secret never goes to the browser")
        let exchange = try #require(server.requests.first)
        #expect(exchange.url.absoluteString == "https://oauth2.googleapis.com/token")
        #expect(FakeConnectorServer.body(exchange).contains("client_secret=s3cret"))
        let stored = try environment.tokens.load(Self.id)
        #expect(stored.refresh == "ref" && stored.account == Self.account)
        #expect(
            environment.trialSettings.targets(for: Self.id) == [.recipient: Self.account, .calendar: "primary"])

        await google.disconnect()
        let revoke = try #require(server.requests.last)
        #expect(revoke.url.absoluteString == "https://oauth2.googleapis.com/revoke")
        #expect(FakeConnectorServer.body(revoke) == "token=ref")
        #expect(throws: ConnectorTokenStoreError.notFound) { try environment.tokens.load(Self.id) }
        #expect(await google.status() == .notConnected)
    }

    @Test func aSignInWithOnePermissionLeftOutDoesNotConnect() async throws {
        let environment = signingIn(Page())
        try environment.trialSettings.save(fields: ["clientID": "client-1", "clientSecret": "s3cret"], for: Self.id)
        signInAnswers(scopes: GoogleConnector.scopes.filter { $0 != GoogleAPI.gmailScope })
        let google = GoogleConnector(environment: environment)
        await #expect(throws: ConnectorError.needsField(.googleSending)) { try await google.connect() }
        #expect(server.requests.map { $0.url.path() } == ["/token", "/revoke"])
        #expect(throws: ConnectorTokenStoreError.notFound) { try environment.tokens.load(Self.id) }
        #expect(environment.trialSettings.targets(for: Self.id).isEmpty)
        #expect(await google.status() == .notConnected)
    }

    // MARK: Registration

    @Test func onlyATrialBuildKnowsTheApp() {
        #expect(ConnectorRegistry(environment: environment)[Self.id] == nil)
        #expect(ConnectorRegistry(environment: environment, includesTrialApps: true)[Self.id] != nil)
        #expect(GoogleConnector.descriptor.hosts.hosts == GoogleAPI.callHosts)
        #expect(!TrialAdmission.live.contains(Self.id))
    }
}
