import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// Linear over a server in memory: nothing is ever sent. Every issue, team and person here is invented.
@Suite struct LinearConnectorTests {
    static let id = LinearConnector.descriptor.id
    static let account = "ann@example.com · proba"
    static let team = "team-test"
    /// What a fixture leaves for `answer(_:to:)` to fill from the request: the id that was sent or asked about, and the
    /// team the issue was sent to.
    static let askedID = "ASKED-ID"
    static let askedTeam = "ASKED-TEAM"
    static let created = """
        {"data":{"issueCreate":{"success":true,"issue":{"id":"ASKED-ID","team":{"id":"ASKED-TEAM"},\
        "identifier":"TST-1","url":"https://linear.app/proba/issue/TST-1/export"}}}}
        """

    /// The answer as Linear gives it: with the request's own id and team.
    static func answer(_ text: String, to request: ConnectorRequest, status: Int = 200) -> FakeConnectorServer.Reply {
        let variables = FakeConnectorServer.variables(request)
        let input = variables["input"] as? [String: Any]
        let id = input?["id"] as? String ?? variables["id"] as? String ?? ""
        return .json(
            text.replacingOccurrences(of: askedID, with: id)
                .replacingOccurrences(of: askedTeam, with: input?["teamId"] as? String ?? team), status: status)
    }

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

    /// A connected Linear with the test team picked.
    private func connected(
        team: String? = LinearConnectorTests.team,
        reply: @escaping @Sendable (ConnectorRequest) -> FakeConnectorServer.Reply = { answer(created, to: $0) }
    ) throws -> LinearConnector {
        let environment = environment
        try environment.tokens.save(StoredTokens(access: "access-1", account: Self.account), for: Self.id)
        if let team { try environment.trialSettings.pick([.team: team], for: Self.id) }
        server.answers(reply)
        return LinearConnector(environment: environment)
    }

    static func draft(
        team: String? = LinearConnectorTests.team, title: String = "CSV export drops the last row",
        details: String = "Seen twice this week.", priority: ActionValue? = nil,
        account: String? = LinearConnectorTests.account, extra: [ActionDraft.FieldValue] = []
    ) -> ActionDraft {
        var values: [ActionDraft.FieldValue] = []
        if let team { values.append(.init(id: .team, value: .choice(ActionChoice(id: team, title: "Test")))) }
        values += [
            .init(id: .priority, value: priority ?? .choice(LinearConnector.priorities[1])),
            .init(id: .title, value: .text(title)), .init(id: .details, value: .longText(details)),
        ]
        return ActionDraft(
            kind: .task, connectorID: id, target: .native(.task), values: values + extra,
            account: account.map { ActionAccount(id: $0, connectorID: id, appName: "Linear", address: $0) })
    }

    private func input(_ request: ConnectorRequest) throws -> [String: Any] {
        let body = try #require(
            try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
        let variables = try #require(body["variables"] as? [String: Any])
        return try #require(variables["input"] as? [String: Any])
    }

    // MARK: Creating

    @Test func oneClickSendsOneWriteWithExactlyTheCardsFields() async throws {
        let linear = try connected()
        let receipt = try await linear.execute(
            Self.draft(extra: [
                .init(id: ActionFieldID(rawValue: "assignee"), value: .people([ActionPerson(name: "Ingrid")])),
                .init(id: ActionFieldID(rawValue: "due"), value: .date(.day(year: 2027, month: 1, day: 8))),
            ]))
        // The team, read right before the one write.
        #expect(server.requests.map(\.effect) == [.read, .write])
        #expect(server.requests.first.map(FakeConnectorServer.isTeamRead) == true)
        let request = try #require(creations.first)
        #expect(request.url.absoluteString == "https://api.linear.app/graphql")
        #expect(request.method == "POST" && request.effect == .write)
        #expect(request.headers["Authorization"] == "Bearer access-1")
        #expect(FakeConnectorServer.body(request).contains("mutation IssueCreate($input: IssueCreateInput!)"))
        let input = try input(request)
        // Nobody is assigned, subscribed or named: these six keys and no other.
        #expect(Set(input.keys) == ["id", "teamId", "title", "description", "priority", "dueDate"])
        #expect(input["dueDate"] as? String == "2027-01-08")
        #expect(input["teamId"] as? String == Self.team)
        // Lintel's own UUID v4, so the issue can be asked about.
        let chosen = try #require(input["id"] as? String)
        #expect(UUID(uuidString: chosen) != nil && Array(chosen)[14] == "4" && chosen == chosen.lowercased())
        #expect(input["title"] as? String == "CSV export drops the last row")
        #expect(input["description"] as? String == "Seen twice this week.\n\nPerson: Ingrid")
        #expect(input["priority"] as? Int == 2)
        #expect(receipt.remoteID == "TST-1")
        #expect(receipt.link?.absoluteString == "https://linear.app/proba/issue/TST-1/export")
        #expect(receipt.completedAt == completion)
        #expect(environment.ledger.find("TST-1", for: Self.id)?.account == Self.account)
    }

    @Test func emptyDescriptionAndPriorityAreNotSent() async throws {
        let linear = try connected()
        _ = try await linear.execute(Self.draft(details: "", priority: .empty))
        let sent = try #require(creations.first)
        #expect(try Set(input(sent).keys) == ["id", "teamId", "title"])
    }

    @Test(arguments: [nil, "", "team-work", "TEAM-TEST"])
    func anotherOrNoTeamSendsNothing(_ team: String?) async throws {
        let linear = try connected()
        let error = await failure(of: Self.draft(team: team), in: linear)
        #expect(error == (team == nil ? .needsField(.team) : .rejected(httpStatus: nil)))
        #expect(server.requests.isEmpty)
    }

    @Test func nothingPickedForTheTrialSendsNothing() async throws {
        let linear = try connected(team: nil)
        #expect(await failure(of: Self.draft(), in: linear) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    /// The card was made for the picked team, and the pick changed before the click reached Linear.
    @Test func aTeamThatIsNoLongerThePickedOneSendsNothing() async throws {
        let linear = try connected()
        let draft = Self.draft()
        try environment.trialSettings.pick([.team: "team-other"], for: Self.id)
        #expect(await failure(of: draft, in: linear) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: ["bob@example.com · proba", "ann@example.com · work"])
    func aCardOfAnotherAccountSendsNothing(_ account: String) async throws {
        let linear = try connected()
        #expect(await failure(of: Self.draft(account: account), in: linear) == .notConnected)
        #expect(server.requests.isEmpty)
    }

    /// A task card names no account: the issue is the connected one's, and Undo is bound to it.
    @Test func aCardWithoutAnAccountIsSentByTheConnectedOne() async throws {
        let linear = try connected()
        _ = try await linear.execute(Self.draft(account: nil))
        #expect(environment.ledger.find("TST-1", for: Self.id)?.account == Self.account)
    }

    @Test(arguments: [
        "Ask https://linear.app/proba/profiles/ingrid first.", "Linear.App/x/Profiles/ola",
        "Same as https://linear.app/proba/issue/TST-2", "[here](https://LINEAR.APP/proba)",
    ])
    func aTextThatWouldMentionSomeoneSendsNothing(_ text: String) async throws {
        let linear = try connected()
        #expect(await failure(of: Self.draft(details: text), in: linear) == .needsField(.details))
        #expect(await failure(of: Self.draft(title: text), in: linear) == .needsField(.title))
        #expect(server.requests.isEmpty)
    }

    /// A `@name` alone is plain text in Linear's Markdown, and goes as it is.
    @Test func anAtSignGoesAsItIs() async throws {
        let linear = try connected()
        _ = try await linear.execute(Self.draft(details: "@Ingrid checks it, mail ola@example.com"))
        let sent = try #require(creations.first)
        #expect(try input(sent)["description"] as? String == "@Ingrid checks it, mail ola@example.com")
    }

    // MARK: Person and day

    @Test func thePersonIsOneLineAndAlsoStandsAlone() async throws {
        let linear = try connected()
        let people = [ActionPerson(name: "Ingrid\nLund"), ActionPerson(name: "Ola")]
        _ = try await linear.execute(
            Self.draft(details: "", extra: [.init(id: .assignee, value: .people(people))]))
        let sent = try #require(creations.first)
        #expect(try input(sent)["description"] as? String == "Person: Ingrid Lund, Ola")
    }

    @Test func aNameThatWouldMentionSomeoneSendsNothing() async throws {
        let linear = try connected()
        let person = ActionPerson(name: "linear.app/proba/profiles/ingrid")
        let draft = Self.draft(extra: [.init(id: .assignee, value: .people([person]))])
        #expect(await failure(of: draft, in: linear) == .needsField(.assignee))
        #expect(server.requests.isEmpty)
    }

    @Test func aMomentIsDueOnItsDayAndAWordIsNoDay() async throws {
        let linear = try connected()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let noon = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 4, hour: 12)))
        _ = try await linear.execute(Self.draft(extra: [.init(id: .due, value: .date(.dateTime(noon)))]))
        let sent = try #require(creations.first)
        #expect(try input(sent)["dueDate"] as? String == "2027-03-04")
        let words = Self.draft(extra: [.init(id: .due, value: .text("Friday"))])
        #expect(await failure(of: words, in: linear) == .needsField(.due))
        #expect(creations.count == 1)
    }

    /// A card gets a field of its own for a required value of an app (`MeetingActionMapping`). No app of a release has
    /// one, so their mail and event cards stay as they are.
    @Test func theAppsOfAReleaseFillInNoRequiredField() {
        for connector in ConnectorRegistry(environment: environment).connectors {
            let descriptor = type(of: connector).descriptor
            for kind in descriptor.kinds {
                let filled = connector.fieldSpecs(for: .native(kind)).filter {
                    $0.isRequired && $0.defaultValue != .empty
                }
                #expect(filled.isEmpty, "\(descriptor.id.rawValue) \(kind)")
            }
        }
    }

    /// The card shows the picked team by its name, and asks when nothing is picked.
    @Test func theCardsTeamIsThePickedOne() throws {
        let environment = environment
        let linear = LinearConnector(environment: environment)
        func team() -> ActionValue? {
            linear.fieldSpecs(for: .native(.task)).first { $0.id == .team }?.defaultValue
        }
        #expect(team() == .empty)
        try environment.trialSettings.pick([.team: Self.team], title: "Lintel próba (PRO)", for: Self.id)
        #expect(team() == .choice(ActionChoice(id: Self.team, title: "Lintel próba (PRO)")))
        try environment.trialSettings.pick([.team: "team-other"], for: Self.id)
        #expect(team() == .choice(ActionChoice(id: "team-other", title: "team-other")))
        try environment.trialSettings.forget(Self.id, keeping: [])
        #expect(team() == .empty)
    }

    // MARK: Uncertain outcomes

    /// The id Lintel chose for the issue in a create request.
    private func chosenID(_ request: ConnectorRequest?) throws -> String {
        let sent = try #require(request)
        let fields = try input(sent)
        return try #require(fields["id"] as? String)
    }

    private static let notThere = #"{"errors":[{"message":"Entity not found"}],"data":null}"#
    static let there = #"""
        {"data":{"issue":{"id":"ASKED-ID","team":{"id":"ASKED-TEAM"},"identifier":"TST-1",\#
        "url":"https://linear.app/proba/issue/TST-1/export"}}}
        """#

    private static func isLookup(_ request: ConnectorRequest) -> Bool {
        FakeConnectorServer.body(request).contains("query Issue(")
    }

    private var creations: [ConnectorRequest] {
        server.requests.filter { FakeConnectorServer.body($0).contains("mutation IssueCreate") }
    }

    /// Whatever goes wrong, one click makes at most one request that creates: nothing is repeated by itself. After an
    /// answer that does not say, Linear is asked once; after a clear refusal nothing is remembered.
    @Test(arguments: [
        (FakeConnectorServer.Reply.dropped, ConnectorError.unknownOutcome),
        (.status(500), .unknownOutcome),
        (.status(503), .unknownOutcome),
        (.json("not json"), .unknownOutcome),
        (.json(#"{"data":{"issueCreate":{"success":true}}}"#), .unknownOutcome),
        // A 200 may carry errors beside data that says it worked.
        (.json(#"{"data":{"issueCreate":{"success":true,"issue":null}},"errors":[{}]}"#), .unknownOutcome),
        // Not the answer of a create that worked, and not one that surely wrote nothing.
        (.json(#"{"data":{"issueCreate":{"success":false}}}"#), .unknownOutcome),
        (.status(408), .unknownOutcome),
        (.status(201), .unknownOutcome),
        (.status(302), .unknownOutcome),
        // A limit or a lack of rights refuses only when nothing may have been made beside it.
        (.json(#"{"errors":[{"extensions":{"code":"RATELIMITED"}}],"data":{"issueCreate":null}}"#), .unknownOutcome),
        (
            .json(#"{"errors":[{"extensions":{"type":"forbidden"}},{"extensions":{"type":"internal error"}}]}"#),
            .unknownOutcome
        ),
        (.json(#"{"errors":[{"extensions":{"code":"RATELIMITED"}}]}"#, status: 500), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"type":"forbidden"}}]}"#, status: 409), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"code":"AUTHENTICATION_ERROR"}}]}"#), .signInExpired),
        (.offline, .offline),
        (.status(401), .signInExpired),
        (.status(403), .forbidden),
        (.status(429), .rateLimited),
        (.json(#"{"errors":[{"extensions":{"code":"RATELIMITED"}}]}"#, status: 400), .rateLimited),
        (.json(#"{"errors":[{"extensions":{"type":"forbidden"}}]}"#), .forbidden),
        (.json(#"{"errors":[{"extensions":{"code":"AUTHENTICATION_ERROR"}}]}"#, status: 400), .signInExpired),
        (.json(#"{"errors":[{"extensions":{"code":"INPUT_ERROR"}}]}"#), .rejected(httpStatus: 200)),
        (.json(#"{"errors":[{"extensions":{"type":"invalid input"}}],"data":null}"#), .rejected(httpStatus: 200)),
        (
            .json(#"{"errors":[{"extensions":{"type":"usage limit exceeded"}}],"data":null}"#),
            .rejected(httpStatus: 200)
        ),
        (
            .json(#"{"errors":[{"extensions":{"type":"feature not accessible"}}],"data":null}"#),
            .rejected(httpStatus: 200)
        ),
        // Not a refusal Lintel knows: the issue may be there.
        (.json(#"{"errors":[{"extensions":{"type":"internal error"}}],"data":null}"#), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"type":"lock timeout"}}],"data":null}"#), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"code":"INTERNAL_SERVER_ERROR"}}]}"#), .unknownOutcome),
        (.json(#"{"errors":[{"message":"Something went wrong"}],"data":null}"#), .unknownOutcome),
        (
            .json(#"{"errors":[{"extensions":{"type":"invalid input"}},{"extensions":{"type":"internal error"}}]}"#),
            .unknownOutcome
        ),
        // HTTP 400 refuses only when the body can be read, every error in it is a refusal and there is no data.
        (.status(400), .unknownOutcome),
        (.json("not json", status: 400), .unknownOutcome),
        (.json("{}", status: 400), .unknownOutcome),
        (.json(#"{"errors":[]}"#, status: 400), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"code":"INTERNAL_SERVER_ERROR"}}]}"#, status: 400), .unknownOutcome),
        (
            .json(
                #"{"errors":[{"extensions":{"code":"INPUT_ERROR"}},{"extensions":{"type":"internal error"}}]}"#,
                status: 400), .unknownOutcome
        ),
        (.json(#"{"errors":[{"extensions":{"code":"INPUT_ERROR"}}],"data":{}}"#, status: 400), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"code":"INPUT_ERROR"}}]}"#, status: 400), .rejected(httpStatus: 400)),
        // The other refusing statuses, when the body tells of an error inside Linear.
        (.json(#"{"errors":[{"extensions":{"code":"INTERNAL_SERVER_ERROR"}}]}"#, status: 403), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"type":"internal error"}}]}"#, status: 404), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"type":"internal error"}}]}"#, status: 410), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"type":"internal error"}}]}"#, status: 422), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"type":"internal error"}}]}"#, status: 429), .unknownOutcome),
        (.json(#"{"errors":[{"extensions":{"type":"forbidden"}}],"data":{}}"#, status: 403), .unknownOutcome),
    ])
    func aFailedCreateIsNeverRepeated(_ reply: FakeConnectorServer.Reply, _ expected: ConnectorError) async throws {
        let notThere = Self.notThere
        let linear = try connected { Self.isLookup($0) ? .json(notThere) : reply }
        #expect(await failure(of: Self.draft(), in: linear) == expected)
        let uncertain = expected == .unknownOutcome
        #expect(creations.count == 1)
        // The team, the create, and after an answer that does not say one question about the issue.
        #expect(server.requests.count == (uncertain ? 3 : 2))
        #expect(environment.ledger.find("TST-1", for: Self.id) == nil)
        #expect(environment.ledger.items(for: Self.id).count == (uncertain ? 1 : 0))
    }

    /// The issue is made, the status is one that refuses and the body tells of an error inside Linear: the try's id
    /// stays, and one more click makes no second issue.
    @Test(arguments: [400, 403, 404, 410, 422, 429])
    func aRefusingStatusWithAnInternalErrorMakesOneIssue(_ status: Int) async throws {
        let notThere = Self.notThere
        let failed = #"{"errors":[{"extensions":{"code":"INTERNAL_SERVER_ERROR"}}]}"#
        let linear = try connected { Self.isLookup($0) ? .json(notThere) : .json(failed, status: status) }
        #expect(await failure(of: Self.draft(), in: linear) == .unknownOutcome)
        let there = Self.there
        let created = Self.created
        server.answers { Self.answer(Self.isLookup($0) ? there : created, to: $0) }
        #expect(try await linear.execute(Self.draft()).remoteID == "TST-1")
        #expect(creations.count == 1)
    }

    @Test func aLostAnswerIsAskedAboutAndTheIssueIsFound() async throws {
        let there = Self.there
        let linear = try connected { Self.isLookup($0) ? Self.answer(there, to: $0) : .dropped }
        let receipt = try await linear.execute(Self.draft())
        #expect(receipt.remoteID == "TST-1")
        // The team, the create and the question.
        #expect(creations.count == 1 && server.requests.count == 3)
        #expect(environment.ledger.items(for: Self.id).map(\.id) == ["TST-1"])
        let asked = try #require(server.requests.last)
        #expect(asked.effect == .read)
        let sent = try chosenID(creations.first)
        #expect(FakeConnectorServer.body(asked).contains(sent))
    }

    /// The user tries the same card again: the issue that was made is found, and nothing is created twice.
    @Test func tryingAgainAfterAnUncertainCreateFindsTheIssueFirst() async throws {
        let linear = try connected { _ in .dropped }
        #expect(await failure(of: Self.draft(), in: linear) == .unknownOutcome)
        let there = Self.there
        server.answers { Self.isLookup($0) ? Self.answer(there, to: $0) : .status(500) }
        let receipt = try await linear.execute(Self.draft())
        #expect(receipt.remoteID == "TST-1")
        #expect(creations.count == 1)
        #expect(environment.ledger.items(for: Self.id).map(\.id) == ["TST-1"])
    }

    /// Linear cannot say the issue is there: it is sent again only on the user's click, under the same id, which
    /// Linear takes once. Another card gets another id.
    @Test(arguments: [
        FakeConnectorServer.Reply.dropped,
        .json(#"{"errors":[{"extensions":{"type":"internal error"}}],"data":null}"#),
    ])
    func tryingAgainKeepsTheIssuesId(_ lost: FakeConnectorServer.Reply) async throws {
        let notThere = Self.notThere
        let created = Self.created
        let linear = try connected { Self.isLookup($0) ? .json(notThere) : lost }
        #expect(await failure(of: Self.draft(), in: linear) == .unknownOutcome)
        server.answers { Self.isLookup($0) ? .json(notThere) : Self.answer(created, to: $0) }
        _ = try await linear.execute(Self.draft(title: "Another one"))
        _ = try await linear.execute(Self.draft())
        let ids = try creations.map { try chosenID($0) }
        #expect(ids.count == 3)
        #expect(ids[0] == ids[2] && ids[0] != ids[1])
    }

    @Test func theIssuesIdIsWrittenDownBeforeItIsSent() async throws {
        let ledger = environment.ledger
        let id = Self.id
        let created = Self.created
        let written = Mutex<[String]>([])
        let linear = try connected {
            written.withLock { $0 = ledger.items(for: id).map(\.id) }
            return Self.answer(created, to: $0)
        }
        _ = try await linear.execute(Self.draft())
        let sent = try chosenID(creations.first)
        #expect(written.withLock { $0 } == [sent])
    }

    @Test func whatCannotBeWrittenDownIsNotSent() async throws {
        let linear = try connected()
        keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        #expect(await failure(of: Self.draft(), in: linear) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    /// The fixture with another id, or with another team, than the request's.
    private static func foreign(_ text: String, _ way: String) -> String {
        way == "id"
            ? text.replacingOccurrences(of: askedID, with: "00000000-0000-4000-8000-000000000000")
            : text.replacingOccurrences(of: askedTeam, with: "team-work")
    }

    /// An answer to a create for another id or team than what was sent does not say what was made: the try stays and
    /// nothing is written down as made. Also when the question that follows gets no answer.
    @Test(arguments: ["id", "team"], [true, false])
    func aCreateAnswerForAnotherIssueIsNotTaken(_ way: String, _ canBeAsked: Bool) async throws {
        let shown = Self.foreign(Self.created, way)
        let other = Self.foreign(Self.there, way)
        let linear = try connected {
            guard Self.isLookup($0) else { return Self.answer(shown, to: $0) }
            return canBeAsked ? Self.answer(other, to: $0) : .status(500)
        }
        #expect(await failure(of: Self.draft(), in: linear) == .unknownOutcome)
        let kept = environment.ledger.items(for: Self.id)
        #expect(try kept.map(\.id) == [chosenID(creations.first)])
        #expect(kept.first?.details[LinearConnector.pendingDetail] != nil)
    }

    /// The same for the issue a lost answer is asked about, and at the card's next click nothing more is sent.
    @Test(arguments: ["id", "team"])
    func anIssueFoundWithAnotherIdOrTeamIsNotTaken(_ way: String) async throws {
        let other = Self.foreign(Self.there, way)
        let linear = try connected { Self.isLookup($0) ? Self.answer(other, to: $0) : .dropped }
        #expect(await failure(of: Self.draft(), in: linear) == .unknownOutcome)
        #expect(await failure(of: Self.draft(), in: linear) == .unknownOutcome)
        #expect(creations.count == 1)
        #expect(try environment.ledger.items(for: Self.id).map(\.id) == [chosenID(creations.first)])
    }

    /// Only Linear's word that there is no such issue lets the card be sent again.
    @Test(arguments: [
        (FakeConnectorServer.Reply.status(500), ConnectorError.unknownOutcome),
        (.dropped, .offline), (.offline, .offline), (.status(401), .signInExpired),
        (.json("{}"), .unknownOutcome), (.json(#"{"data":{}}"#), .unknownOutcome),
        (.json(#"{"errors":[{"message":"Something went wrong"}],"data":null}"#), .unknownOutcome),
        // An issue without its team.
        (
            .json(#"{"data":{"issue":{"id":"a","identifier":"TST-1","url":"https://linear.app/proba"}}}"#),
            .unknownOutcome
        ),
    ])
    func aQuestionWithoutAnAnswerSendsNothingAgain(
        _ answer: FakeConnectorServer.Reply, _ said: ConnectorError
    ) async throws {
        let linear = try connected { Self.isLookup($0) ? answer : .dropped }
        #expect(await failure(of: Self.draft(), in: linear) == .unknownOutcome)
        #expect(await failure(of: Self.draft(), in: linear) == said)
        #expect(creations.count == 1)
    }

    @Test(arguments: [
        "https://evil.example/TST-1", "http://linear.app/proba/issue/TST-1",
        "https://linear.app.evil.example/TST-1", "https://user@linear.app/TST-1",
    ])
    func aLinkElsewhereIsDropped(_ link: String) async throws {
        let linear = try connected {
            Self.answer(
                Self.created.replacingOccurrences(of: "https://linear.app/proba/issue/TST-1/export", with: link), to: $0
            )
        }
        let receipt = try await linear.execute(Self.draft())
        #expect(receipt.link == nil && receipt.remoteID == "TST-1")
    }

    // MARK: The card's own id

    private func click(
        _ linear: LinearConnector, _ draft: ActionDraft, card: String
    ) async -> Result<ConnectorReceipt, ConnectorError> {
        do throws(ConnectorError) {
            return .success(try await linear.execute(draft, context: ActionExecutionContext(actionID: card)))
        } catch {
            return .failure(error)
        }
    }

    /// The title is changed after the lost answer: still the same card and the same id, which Linear takes once.
    @Test func aChangedCardKeepsItsIssuesIdAndTakesTheIssueThatIsThere() async throws {
        let notThere = Self.notThere
        let linear = try connected { Self.isLookup($0) ? .json(notThere) : .dropped }
        _ = await click(linear, Self.draft(), card: "card-1")
        _ = await click(linear, Self.draft(title: "Another title"), card: "card-1")
        let ids = try creations.map { try chosenID($0) }
        #expect(ids.count == 2 && ids[0] == ids[1])

        let there = Self.there
        server.answers { Self.isLookup($0) ? Self.answer(there, to: $0) : .status(500) }
        let receipt = try await click(linear, Self.draft(title: "A third title"), card: "card-1").get()
        #expect(receipt.remoteID == "TST-1")
        #expect(creations.count == 2)
    }

    /// What is found was made with the card as it was then; only then is it said.
    @Test func anIssueFoundAfterAnEditIsSaidToHoldTheEarlierContent() async throws {
        let created = Self.created
        let there = Self.there
        let linear = try connected { Self.answer(Self.isLookup($0) ? there : created, to: $0) }
        #expect(try await click(linear, Self.draft(), card: "card-1").get().holdsEarlierContent == false)
        #expect(try await click(linear, Self.draft(), card: "card-1").get().holdsEarlierContent == false)
        let edited = Self.draft(title: "Another title")
        #expect(try await click(linear, edited, card: "card-1").get().holdsEarlierContent)
    }

    /// A later try that made the issue itself holds what the card said then.
    @Test func anIssueALaterTryMadeHoldsThatTrysContent() async throws {
        let created = Self.created
        let there = Self.there
        let notThere = Self.notThere
        let linear = try connected { Self.isLookup($0) ? .json(notThere) : .dropped }
        _ = await click(linear, Self.draft(), card: "card-1")
        server.answers { Self.isLookup($0) ? .json(notThere) : Self.answer(created, to: $0) }
        let edited = Self.draft(title: "Another title")
        #expect(try await click(linear, edited, card: "card-1").get().holdsEarlierContent == false)
        server.answers { Self.isLookup($0) ? Self.answer(there, to: $0) : .status(500) }
        #expect(try await click(linear, edited, card: "card-1").get().holdsEarlierContent == false)
    }

    /// Two tries with other words and no answer: which of them made it is not known, also for the later words.
    @Test func afterTriesWithOtherWordsTheIssueMayHoldEarlierOnes() async throws {
        let there = Self.there
        let notThere = Self.notThere
        let linear = try connected { Self.isLookup($0) ? .json(notThere) : .dropped }
        let edited = Self.draft(title: "Another title")
        _ = await click(linear, Self.draft(), card: "card-1")
        _ = await click(linear, edited, card: "card-1")
        server.answers { Self.isLookup($0) ? Self.answer(there, to: $0) : .status(500) }
        #expect(try await click(linear, edited, card: "card-1").get().holdsEarlierContent)
    }

    @Test func twoCardsWithTheSameWordsAreTwoIssues() async throws {
        let notThere = Self.notThere
        let linear = try connected { Self.isLookup($0) ? .json(notThere) : .dropped }
        _ = await click(linear, Self.draft(), card: "card-1")
        _ = await click(linear, Self.draft(), card: "card-2")
        let ids = try creations.map { try chosenID($0) }
        #expect(ids.count == 2 && ids[0] != ids[1])
    }

    /// The app lost the result of a create that worked: the next click of that card finds the issue. After Undo the
    /// try is used up, and the card's next click is a new issue.
    @Test func aDoneCardFindsItsIssueUntilItIsUndone() async throws {
        let created = Self.created
        let there = Self.there
        let states = Self.states
        let linear = try connected { request in
            if Self.isLookup(request) { return Self.answer(there, to: request) }
            let body = FakeConnectorServer.body(request)
            if body.contains("mutation IssueCreate") { return Self.answer(created, to: request) }
            if body.contains("query CanceledStates") { return .json(states) }
            if Self.isCheck(request) { return Self.answer(Self.unchanged(), to: request) }
            return .json(#"{"data":{"issueUpdate":{"success":true}}}"#)
        }
        _ = try await click(linear, Self.draft(), card: "card-1").get()
        _ = try await click(linear, Self.draft(), card: "card-1").get()
        #expect(creations.count == 1)

        try await linear.revert(remoteID: "TST-1", kind: .task)
        #expect(environment.ledger.items(for: Self.id).isEmpty)
        let lookups = server.requests.filter(Self.isLookup).count
        _ = try await click(linear, Self.draft(), card: "card-1").get()
        #expect(creations.count == 2 && server.requests.filter(Self.isLookup).count == lookups)
        let ids = try creations.map { try chosenID($0) }
        #expect(ids[0] != ids[1])
    }

    @Test func aCardWhoseAccountChangedSinceTheTrySendsNothing() async throws {
        let linear = try connected { _ in .dropped }
        _ = await click(linear, Self.draft(account: nil), card: "card-1")
        try environment.tokens.save(StoredTokens(access: "b", account: "bob@example.com · work"), for: Self.id)
        let sent = server.requests.count
        let other = LinearConnector(environment: environment)
        let result = await click(other, Self.draft(account: nil), card: "card-1")
        #expect((try? result.get()) == nil)
        #expect(server.requests.count == sent)
    }

    // MARK: Undo

    private static let states = #"""
        {"data":{"workflowStates":{"nodes":[{"id":"state-duplicate","position":5},{"id":"state-canceled","position":4}]}}}
        """#

    static let madeAt = "2026-12-24T10:00:00.000Z"
    static let soonAfter = "2026-12-24T10:00:05.000Z"
    private static let anHourAfter = "2026-12-24T11:00:00.000Z"

    /// One entry of the issue's history: a change of its labels, by a person or by Linear itself.
    private static func entry(at: String = soonAfter, actor: String? = "user-2", change: String? = nil) -> String {
        let actorJSON = actor.map { #"{"id":"\#($0)"}"# } ?? "null"
        return #"{"createdAt":"\#(at)","actor":\#(actorJSON),\#(change ?? #""addedLabelIds":["label-1"]"#)}"#
    }

    /// The issue as Undo reads it before it cancels; without arguments, as Linear made it.
    static func unchanged(
        updated: String = madeAt, archived: String = "null", comments: String = "", attachments: String = "",
        children: String = "", relations: String = "", inverse: String = "", history: [String] = [],
        more: Bool = false
    ) -> String {
        func nodes(_ text: String) -> String { #"{"nodes":[\#(text)]}"# }
        return #"{"data":{"issue":{"id":"\#(askedID)","team":{"id":"\#(team)"},"#
            + #""createdAt":"\#(madeAt)","updatedAt":"\#(updated)","#
            + #""archivedAt":\#(archived),"trashed":null,"comments":\#(nodes(comments)),"#
            + #""attachments":\#(nodes(attachments)),"children":\#(nodes(children)),"#
            + #""relations":\#(nodes(relations)),"inverseRelations":\#(nodes(inverse)),"#
            + #""history":{"nodes":[\#(history.joined(separator: ","))],"pageInfo":{"hasNextPage":\#(more)}}}}}"#
    }

    private static func isCheck(_ request: ConnectorRequest) -> Bool {
        FakeConnectorServer.body(request).contains("query IssueChanges(")
    }

    private static func undo(
        check: FakeConnectorServer.Reply = .json(unchanged())
    ) -> @Sendable (ConnectorRequest) -> FakeConnectorServer.Reply {
        { request in
            let body = FakeConnectorServer.body(request)
            if body.contains("mutation IssueCreate") { return answer(created, to: request) }
            if body.contains("query CanceledStates") { return .json(states) }
            // A check that is given as text is filled from the request.
            if isCheck(request) {
                guard case .answer(let response) = check else { return check }
                return answer(String(decoding: response.body, as: UTF8.self), to: request, status: response.status)
            }
            return .json(#"{"data":{"issueUpdate":{"success":true}}}"#)
        }
    }

    private static let undoReply = undo()

    private var cancels: [ConnectorRequest] {
        server.requests.filter { FakeConnectorServer.body($0).contains("mutation IssueCancel") }
    }

    static let touched: [String] = [
        unchanged(comments: #"{"id":"c"}"#),
        unchanged(attachments: #"{"id":"a"}"#),
        unchanged(children: #"{"id":"s"}"#),
        unchanged(relations: #"{"id":"r"}"#),
        unchanged(inverse: #"{"id":"r"}"#),
        unchanged(updated: soonAfter, history: [entry()]),
        unchanged(updated: soonAfter, history: [entry(change: #""updatedDescription":true"#)]),
        unchanged(updated: soonAfter, history: [entry(change: #""toStateId":"done""#)]),
        unchanged(updated: anHourAfter, history: [entry(at: anHourAfter, actor: nil)]),
        unchanged(history: [entry(actor: nil)], more: true),
        unchanged(updated: anHourAfter),
        unchanged(archived: #""2026-12-24T10:00:05.000Z""#),
        // A move to another team counts however soon and with nobody named, also when the issue is back.
        unchanged(history: [entry(actor: nil, change: #""fromTeamId":"team-test","toTeamId":"team-work""#)]),
        unchanged(history: [entry(actor: nil, change: #""toTeamId":"team-test""#)]),
        // And one that sits in another team now, whatever its history says.
        unchanged().replacingOccurrences(of: #""team":{"id":"\#(team)"}"#, with: #""team":{"id":"team-work"}"#),
    ]

    @Test(arguments: 0..<15)
    func undoLeavesAnIssueThatWasTouched(_ index: Int) async throws {
        #expect(Self.touched.count == 15)
        let linear = try connected(reply: Self.undo(check: .json(Self.touched[index])))
        _ = try await linear.execute(Self.draft())
        let error = await connectorError { () throws(ConnectorError) in
            try await linear.revert(remoteID: "TST-1", kind: .task)
        }
        #expect(error == .changedSince)
        #expect(cancels.isEmpty)
        #expect(environment.ledger.find("TST-1", for: Self.id) != nil)
    }

    /// What Linear does itself as the issue is made (no person behind it), and an entry that changes nothing.
    @Test(arguments: [0, 1])
    func whatLinearDidAsTheIssueWasMadeDoesNotKeepIt(_ index: Int) async throws {
        let entries = [Self.entry(actor: nil), Self.entry(actor: "user-1", change: #""updatedDescription":false"#)]
        let check = Self.unchanged(updated: Self.soonAfter, history: [entries[index]])
        let linear = try connected(reply: Self.undo(check: .json(check)))
        _ = try await linear.execute(Self.draft())
        try await linear.revert(remoteID: "TST-1", kind: .task)
        #expect(cancels.count == 1)
    }

    @Test(arguments: [
        FakeConnectorServer.Reply.status(500), .dropped, .offline, .json(#"{"data":{"issue":null}}"#),
        .json(#"{"data":{"issue":{"createdAt":"2026-12-24T10:00:00.000Z"}}}"#),
        .json(#"{"errors":[{"message":"no"}],"data":null}"#),
        .json(unchanged(updated: "yesterday")),
    ])
    func undoCancelsNothingAfterAReadItCannotTrust(_ answer: FakeConnectorServer.Reply) async throws {
        let linear = try connected(reply: Self.undo(check: answer))
        _ = try await linear.execute(Self.draft())
        let error = await connectorError { () throws(ConnectorError) in
            try await linear.revert(remoteID: "TST-1", kind: .task)
        }
        #expect(error != nil && error != .changedSince)
        #expect(cancels.isEmpty)
        #expect(environment.ledger.find("TST-1", for: Self.id) != nil)
    }

    @Test func undoTakesAnAnswerAboutAnotherIssueForNoRead() async throws {
        let other = Self.foreign(Self.unchanged(), "id")
        let linear = try connected(reply: Self.undo(check: .json(other)))
        _ = try await linear.execute(Self.draft())
        let error = await connectorError { () throws(ConnectorError) in
            try await linear.revert(remoteID: "TST-1", kind: .task)
        }
        #expect(error == .serverError(httpStatus: 200))
        #expect(cancels.isEmpty)
    }

    /// A 401 to the change itself: the issue is read again before the change is sent a second time.
    @Test(arguments: [false, true])
    func afterARefreshUndoReadsTheIssueAgain(_ isTouchedMeanwhile: Bool) async throws {
        try environment.trialSettings.save(fields: [LinearConnector.clientIDField: "client-1"], for: Self.id)
        let commented = Self.unchanged(comments: #"{"id":"c"}"#)
        let refused = Mutex(false)
        let linear = try connected { request in
            if request.url.path() == "/oauth/token" {
                return .json(#"{"access_token":"access-2","token_type":"Bearer","expires_in":3600}"#)
            }
            let body = FakeConnectorServer.body(request)
            if body.contains("mutation IssueCancel") {
                return refused.withLock { first in
                    defer { first = true }
                    return first ? .json(#"{"data":{"issueUpdate":{"success":true}}}"#) : .status(401)
                }
            }
            if Self.isCheck(request) {
                let touched = isTouchedMeanwhile && refused.withLock { $0 }
                return Self.answer(touched ? commented : Self.unchanged(), to: request)
            }
            if body.contains("query CanceledStates") { return .json(Self.states) }
            return Self.answer(Self.created, to: request)
        }
        try environment.tokens.save(
            StoredTokens(access: "access-1", refresh: "refresh-1", account: Self.account), for: Self.id)
        _ = try await linear.execute(Self.draft())
        let sent = server.requests.count
        let error = await connectorError { () throws(ConnectorError) in
            try await linear.revert(remoteID: "TST-1", kind: .task)
        }
        #expect(error == (isTouchedMeanwhile ? .changedSince : nil))
        #expect(cancels.count == (isTouchedMeanwhile ? 1 : 2))
        // The states, the issue, the change, the new token, the issue again, and only then the change again.
        let after = server.requests.dropFirst(sent).map { request in
            if request.url.path() == "/oauth/token" { return "token" }
            let body = FakeConnectorServer.body(request)
            return ["CanceledStates", "IssueChanges", "IssueCancel"].first { body.contains($0) } ?? "?"
        }
        let expected = ["CanceledStates", "IssueChanges", "IssueCancel", "token", "IssueChanges"]
        #expect(after == expected + (isTouchedMeanwhile ? [] : ["IssueCancel"]))
    }

    @Test func undoCancelsTheIssueLintelCreated() async throws {
        let linear = try connected(reply: Self.undoReply)
        _ = try await linear.execute(Self.draft())
        try await linear.revert(remoteID: "TST-1", kind: .task)
        // After the team and the create: the states, the issue as it is now, then the change.
        #expect(server.requests.count == 5)
        #expect(server.requests.dropFirst(3).first.map(Self.isCheck) == true)
        let update = try #require(server.requests.last)
        #expect(FakeConnectorServer.body(update).contains("mutation IssueCancel"))
        #expect(try FakeConnectorServer.variables(update)["id"] as? String == chosenID(creations.first))
        let input = try input(update)
        #expect(input.count == 1 && input["stateId"] as? String == "state-canceled")
        // Once: the next try finds nothing to take back.
        let again = await connectorError { () throws(ConnectorError) in
            try await linear.revert(remoteID: "TST-1", kind: .task)
        }
        #expect(again == .notFound)
        #expect(server.requests.count == 5)
    }

    private static func made(_ id: String, team: String = team, account: String = account) -> CreatedItem {
        CreatedItem(
            id: id, account: account, targets: [.team: team], details: [LinearConnector.issueDetail: "uuid"])
    }

    @Test func undoRefusesBeforeAnyRequest() async throws {
        let linear = try connected(reply: Self.undoReply)
        try environment.ledger.record(Self.made("WRK-7", team: "team-work"), for: Self.id)
        try environment.ledger.record(Self.made("TST-9", account: "bob@example.com · proba"), for: Self.id)
        let attempts: [(String, ConnectorError)] = [
            ("TST-404", .notFound),  // not created by Lintel
            ("uuid-1", .notFound),
            ("WRK-7", .rejected(httpStatus: nil)),  // another team than the picked one
            ("TST-9", .notConnected),  // made with another account
        ]
        for (remoteID, expected) in attempts {
            let error = await connectorError { () throws(ConnectorError) in
                try await linear.revert(remoteID: remoteID, kind: .task)
            }
            #expect(error == expected, "\(remoteID)")
        }
        #expect(server.requests.isEmpty)
    }

    @Test func undoWithAnotherConnectionSendsNothing() async throws {
        let linear = try connected(reply: Self.undoReply)
        try environment.ledger.record(Self.made("TST-9"), for: Self.id)
        // The user connected another account since.
        try environment.tokens.save(StoredTokens(access: "b", account: "bob@example.com · proba"), for: Self.id)
        let error = await connectorError { () throws(ConnectorError) in
            try await linear.revert(remoteID: "TST-9", kind: .task)
        }
        #expect(error == .notConnected)
        #expect(server.requests.isEmpty)
    }

    /// A create for another team leaves nothing to undo, and neither sends anything.
    @Test func createAndUndoForAnotherTeamSendNothing() async throws {
        let linear = try connected(reply: Self.undoReply)
        #expect(await failure(of: Self.draft(team: "team-work"), in: linear) != nil)
        let error = await connectorError { () throws(ConnectorError) in
            try await linear.revert(remoteID: "TST-1", kind: .task)
        }
        #expect(error == .notFound)
        #expect(server.requests.isEmpty)
    }

    // MARK: Teams and fields

    private static let teams = #"""
        {"data":{"teams":{"nodes":[{"id":"team-test","name":"Lintel próba","key":"TST"},{"id":"team-work","name":"Work","key":"WRK"}]}}}
        """#

    @Test func theTrialPageListsEveryTeamAndTheCardOnlyThePickedOne() async throws {
        let linear = try connected { _ in .json(Self.teams) }
        let targets = try await linear.trialTargets()
        #expect(targets.map(\.title) == ["Lintel próba (TST)", "Work (WRK)"])
        #expect(targets.first?.values == [.team: "team-test"])
        let request = ActionChoiceRequest(connectorID: Self.id, kind: .task, field: .team, query: "")
        #expect(try await linear.choices(request).map(\.value) == [.text("team-test")])
        #expect(server.requests.allSatisfy { $0.effect == .read })
    }

    @Test func theCardHasTeamPriorityTitleAndDescription() throws {
        let linear = LinearConnector(environment: environment)
        let specs = linear.fieldSpecs(for: .native(.task))
        #expect(specs.map(\.id) == [.team, .priority, .title, .details, .assignee, .due])
        #expect(specs.filter(\.isRequired).map(\.id) == [.team, .title])
        #expect(specs[1].listedChoices.map(\.value) == [.number(1), .number(2), .number(3), .number(4)])
        #expect(linear.fieldSpecs(for: .native(.mail)).isEmpty)
        #expect(LinearConnector.descriptor.hold.duration == .seconds(6))
    }

    // MARK: Connecting

    @Test func anAppThatIsNotAdmittedSendsNothingAtAll() async throws {
        let environment = environment(admitted: []) { _ in true }
        try environment.tokens.save(StoredTokens(access: "a", account: Self.account), for: Self.id)
        try environment.trialSettings.pick([.team: Self.team], for: Self.id)
        try environment.trialSettings.save(fields: ["clientID": "client"], for: Self.id)
        let linear = LinearConnector(environment: environment)
        #expect(await failure(of: Self.draft(), in: linear) == .rejected(httpStatus: nil))
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) { try await linear.connect() }
        await #expect(throws: ConnectorError.rejected(httpStatus: nil)) { try await linear.trialTargets() }
        await linear.disconnect()
        #expect(server.requests.isEmpty)
        #expect(await linear.status() == .notConnected)
    }

    @Test func withoutAClientIDThereIsNoSignIn() async throws {
        let opened = CountLatch()
        let environment = environment(admitted: [Self.id]) { _ in
            opened.increment()
            return true
        }
        let linear = LinearConnector(environment: environment)
        await #expect(throws: ConnectorError.notConnected) { try await linear.connect() }
        #expect(opened.count == 0 && server.requests.isEmpty)
    }

    /// Linear takes this address and no other. Nothing listens here: the port may be another run's or the app's.
    /// The whole address the sign-in page carries, built from Linear's own profile as `signIn` builds it.
    @Test func theRedirectIsTheRegisteredAddress() throws {
        let profile = LinearConnector(environment: environment(admitted: [Self.id]) { _ in false })
            .signInProfile(clientID: "client-1")
        let client = OAuthPKCEClient(transport: RefusingTransport(), openBrowser: { _ in false })
        let page = try client.signInPage(
            profile, pkce: try #require(PKCE(verifier: String(repeating: "a", count: 43))), state: "state",
            redirect: LoopbackRedirect(host: profile.loopbackHost, port: try #require(profile.redirectPort)))
        let items = URLComponents(url: page, resolvingAgainstBaseURL: true)?.queryItems ?? []
        #expect(items.first { $0.name == "redirect_uri" }?.value == "http://localhost:47821/callback")
    }

    /// The whole sign-in over a browser and a server of the test's own, on a port the system picks.
    @Test func connectingSignsInAndNamesTheAccountAndDisconnectRevokes() async throws {
        let page = Mutex<[String: String]>([:])
        let environment = environment(admitted: [Self.id]) { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems ?? []
            let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
            page.withLock {
                $0 = query
                $0["host"] = url.host()
            }
            let port = query["redirect_uri"].flatMap { URL(string: $0)?.port }.flatMap { UInt16(exactly: $0) }
            // Without this the sign-in only says `.unsupported`, as it does when this Mac gives no port.
            guard let port, let client = await LoopbackClient(port: port) else {
                Issue.record("the test's browser did not reach the sign-in on port \(String(describing: port))")
                return false
            }
            client.send(
                getRequest("/callback?code=c0de&state=\(query["state"] ?? "")", host: "localhost:\(port)"))
            _ = await client.answer()
            return true
        }
        try environment.trialSettings.save(fields: ["clientID": "client-1"], for: Self.id)
        let email = Mutex("ann@example.com")
        server.answers { request in
            if request.url.path() == "/oauth/token" {
                return .json(
                    #"{"access_token":"tok","refresh_token":"ref","token_type":"Bearer","expires_in":86399,"#
                        + #""scope":["read","issues:create"]}"#)
            }
            if request.url.path() == "/oauth/revoke" { return .status(200) }
            if FakeConnectorServer.body(request).contains("mutation IssueCreate") {
                return Self.answer(Self.created, to: request)
            }
            let address = email.withLock { $0 }
            return .json(#"{"data":{"viewer":{"email":"\#(address)","organization":{"urlKey":"proba"}}}}"#)
        }
        let linear = LinearConnector(environment: environment, redirectPort: nil)
        let status = try await linear.connect()
        guard case .connected(let account) = status else {
            Issue.record("not connected: \(status)")
            return
        }
        #expect(account?.address == Self.account)
        let query = page.withLock { $0 }
        #expect(query["host"] == "linear.app")
        #expect(query["scope"] == "read,issues:create")
        #expect(query["client_id"] == "client-1")
        #expect(query["redirect_uri"]?.wholeMatch(of: /http:\/\/localhost:\d+\/callback/) != nil)
        #expect(query["redirect_uri"]?.contains(":47821") == false, "the test signs in on a port of its own")
        // The code is traded with the same address the page carried.
        let trade = try #require(server.requests.first { $0.url.path() == "/oauth/token" })
        let traded = URLComponents(string: "?" + FakeConnectorServer.body(trade))?.queryItems
        #expect(traded?.first { $0.name == "redirect_uri" }?.value == query["redirect_uri"])
        #expect(query["code_challenge_method"] == "S256")
        #expect(server.bodies.allSatisfy { !$0.contains("client_secret") })
        let stored = try environment.tokens.load(Self.id)
        #expect(stored.refresh == "ref" && stored.scopes == ["read", "issues:create"])

        // The same account again keeps the picked team. Another one between the card and the click has none, so
        // the card's team is refused.
        try environment.trialSettings.pick([.team: Self.team], for: Self.id)
        _ = try await linear.connect()
        #expect(environment.trialSettings.targets(for: Self.id) == [.team: Self.team])
        let card = Self.draft(account: nil)
        email.withLock { $0 = "bob@example.com" }
        _ = try await linear.connect()
        #expect(environment.trialSettings.targets(for: Self.id).isEmpty)
        #expect(await failure(of: card, in: linear) == .rejected(httpStatus: nil))
        #expect(creations.isEmpty)

        try environment.trialSettings.pick([.team: Self.team], title: "Test", for: Self.id)
        await linear.disconnect()
        let revoke = try #require(server.requests.last)
        #expect(revoke.url.absoluteString == "https://api.linear.app/oauth/revoke")
        #expect(FakeConnectorServer.body(revoke) == "token=ref")
        #expect(throws: ConnectorTokenStoreError.notFound) { try environment.tokens.load(Self.id) }
        #expect(await linear.status() == .notConnected)

        // Connecting again, with the same account and with another, works and offers no team of before.
        for address in ["bob@example.com", "ann@example.com"] {
            email.withLock { $0 = address }
            _ = try await linear.connect()
            #expect(await linear.status() != .notConnected)
            #expect(environment.trialSettings.targets(for: Self.id).isEmpty)
            #expect(environment.trialSettings.pickedTitle(for: Self.id) == nil)
            try environment.trialSettings.pick([.team: Self.team], title: "Test", for: Self.id)
            await linear.disconnect()
        }
    }

    /// What Disconnect leaves in the Keychain about the connection: nothing but the typed client id, also offline and
    /// when Linear does not take the grant back.
    @Test(arguments: [FakeConnectorServer.Reply.status(200), .status(500), .offline])
    func disconnectForgetsTheAccountAndTheTeam(_ revocation: FakeConnectorServer.Reply) async throws {
        let linear = try connected { _ in revocation }
        try environment.trialSettings.save(fields: ["clientID": "client-1"], for: Self.id)
        try environment.trialSettings.adopt(account: Self.account, for: Self.id)
        try environment.trialSettings.pick([.team: Self.team], title: "Test", for: Self.id)
        #expect(try settingsItem()["account"] as? String == Self.account)

        await linear.disconnect()

        let kept = try settingsItem()
        #expect(kept["account"] == nil && kept["targetTitle"] == nil)
        #expect((kept["targets"] as? [String: String]) == [:])
        #expect((kept["fields"] as? [String: String]) == ["clientID": "client-1"])
        #expect(await linear.status() == .notConnected)
    }

    @Test func aKeychainThatKeepsTheTokensKeepsTheWholeConnection() async throws {
        let linear = try connected { _ in .status(200) }
        try environment.trialSettings.adopt(account: Self.account, for: Self.id)
        try environment.trialSettings.pick([.team: Self.team], title: "Test", for: Self.id)
        keychain.state.withLock { $0.deleteFailure = .interactionNotAllowed }

        await linear.disconnect()

        #expect(await linear.status() != .notConnected)
        #expect(try settingsItem()["account"] as? String == Self.account)
        #expect(environment.trialSettings.targets(for: Self.id) == [.team: Self.team])
        #expect(environment.trialSettings.pickedTitle(for: Self.id) == "Test")
    }

    /// The stored item of what was typed and picked, as written.
    private func settingsItem() throws -> [String: Any] {
        let data = try keychain.readGenericPassword(service: TrialSettingsStore.service, account: Self.id.rawValue)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Registration

    @Test func onlyATrialBuildKnowsTheApp() {
        let release = ConnectorRegistry(environment: environment)
        #expect(release[Self.id] == nil && release.trialApps.isEmpty)
        #expect(release.connectors.map { type(of: $0).descriptor.id.rawValue } == ["mail.draft", "calendar.mac"])
        let trial = ConnectorRegistry(environment: environment, includesTrialApps: true)
        #expect(trial[Self.id] != nil)
        #expect(LinearConnector.descriptor.hosts.hosts == ["api.linear.app"])
    }
}
