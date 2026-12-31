import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// Jira over a server in memory: nothing is ever sent. Every site, project and person here is invented.
@Suite struct JiraConnectorTests {
    static let id = JiraConnector.descriptor.id
    static let site = "acme.atlassian.net"
    static let otherSite = "beta.atlassian.net"
    static let account = "ann@example.com · \(site)"
    static let project = "PRO"
    static let type = "10001"
    static let remoteID = "PRO-7 · acme.atlassian.net #10024"
    /// `self` names another host on purpose: a link is never taken from it.
    static let created = #"{"id":"10024","key":"PRO-7","self":"https://evil.example.com/rest/api/3/issue/10024"}"#

    private let keychain = FakeKeychain()
    private let server = FakeConnectorServer()
    private let clock = TestClock()
    private var environment: ConnectorEnvironment { environment(admitted: [Self.id]) }

    private func environment(admitted: Set<ConnectorID>) -> ConnectorEnvironment {
        ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            now: clock.date(origin: completion), network: server.network(keychain: keychain, admitted: admitted))
    }

    // MARK: The pretend server

    static func field(_ id: String, name: String? = nil, required: Bool = false, hasDefault: Bool = false) -> String {
        #"{"fieldId":"\#(id)","name":"\#(name ?? id)","required":\#(required),"hasDefaultValue":\#(hasDefault)}"#
    }

    static let usualFields = [
        field("project", required: true), field("issuetype", required: true), field("summary", required: true),
        field("reporter", required: true, hasDefault: false), field("description"), field("duedate"),
    ]

    static func page(_ fields: [String], total: Int? = nil) -> String {
        #"{"fields":[\#(fields.joined(separator: ","))],"total":\#(total ?? fields.count)}"#
    }

    static let madeAt = "2026-12-24T10:00:00.000+0000"
    static let soonAfter = "2026-12-24T10:00:05.000+0000"
    static let anHourAfter = "2026-12-24T11:00:00.000+0000"

    /// A field change in the issue's history, by a person or by an app.
    static func change(by type: String = "atlassian", at: String = soonAfter) -> String {
        #"{"id":"1","created":"\#(at)","author":{"accountType":"\#(type)"},"items":[{"field":"labels"}]}"#
    }

    /// The issue as Undo reads it before it deletes; without arguments, as Jira made it.
    static func issue(
        updated: String = madeAt, comments: Int = 0, attachments: String = "", subtasks: String = "",
        links: String = "", history: [String] = [], total: Int? = nil
    ) -> String {
        #"{"id":"10024","fields":{"created":"\#(madeAt)","updated":"\#(updated)","#
            + #""comment":{"comments":[],"total":\#(comments)},"attachment":[\#(attachments)],"#
            + #""subtasks":[\#(subtasks)],"issuelinks":[\#(links)]},"#
            + #""changelog":{"total":\#(total ?? history.count),"histories":[\#(history.joined(separator: ","))]}}"#
    }

    /// Answers by address; `post` is the answer to a create.
    static func jira(
        fields: [String] = usualFields,
        post: FakeConnectorServer.Reply = .json(created, status: 201),
        read: FakeConnectorServer.Reply = .json(issue()),
        worklog: FakeConnectorServer.Reply = .json(#"{"total":0,"worklogs":[]}"#),
        remoteLinks: FakeConnectorServer.Reply = .json("[]")
    ) -> @Sendable (ConnectorRequest) -> FakeConnectorServer.Reply {
        { request in
            if request.method == "POST" { return post }
            if request.method == "DELETE" { return .status(204) }
            let path = request.url.path
            if path == "/rest/api/3/issue/10024" { return read }
            if path == "/rest/api/3/issue/10024/worklog" { return worklog }
            if path == "/rest/api/3/issue/10024/remotelink" { return remoteLinks }
            if path == "/rest/api/3/myself" { return .json(#"{"accountId":"a1"}"#) }
            if path == "/rest/api/3/project/search" {
                return .json(#"{"values":[{"key":"PRO","name":"Proba"}],"isLast":true}"#)
            }
            if path == "/rest/api/3/mypermissions" {
                return .json(#"{"permissions":{"DELETE_ISSUES":{"havePermission":true}}}"#)
            }
            if path.hasSuffix("/issuetypes") {
                return .json(
                    #"{"issueTypes":[{"id":"10000","name":"Epic","hierarchyLevel":1},"#
                        + #"{"id":"10001","name":"Task","hierarchyLevel":0,"subtask":false},"#
                        + #"{"id":"10002","name":"Sub-task","hierarchyLevel":-1,"subtask":true}]}"#)
            }
            return .json(page(fields))
        }
    }

    /// A connected Jira with the test project of `site` picked.
    private func connected(
        site: String = JiraConnectorTests.site,
        reply: @escaping @Sendable (ConnectorRequest) -> FakeConnectorServer.Reply = jira()
    ) throws -> JiraConnector {
        let environment = environment
        try connection(site: site)
        try environment.trialSettings.pick(
            [.site: site, .project: Self.project, .issueType: Self.type], title: "Proba (PRO) · Task", for: Self.id)
        server.answers(reply)
        return JiraConnector(environment: environment)
    }

    private func connection(site: String) throws {
        let environment = environment
        try environment.tokens.save(
            StoredTokens(access: "cred-\(site)", refresh: "api-token", account: "ann@example.com · \(site)"),
            for: Self.id)
        try environment.trialSettings.save(
            fields: [JiraConnector.siteField: site, JiraConnector.emailField: "ann@example.com"], for: Self.id)
    }

    static func draft(
        project: String? = "\(site)/PRO/\(type)", title: String = "CSV export drops the last row",
        details: String = "Seen twice this week.", account: String? = nil, extra: [ActionDraft.FieldValue] = []
    ) -> ActionDraft {
        var values: [ActionDraft.FieldValue] = []
        if let project {
            values.append(.init(id: .project, value: .choice(ActionChoice(id: project, title: "Proba"))))
        }
        values += [.init(id: .title, value: .text(title)), .init(id: .details, value: .longText(details))]
        return ActionDraft(
            kind: .task, connectorID: id, target: .native(.task), values: values + extra,
            account: account.map { ActionAccount(id: $0, connectorID: id, appName: "Jira", address: $0) })
    }

    static let dueValue = ActionDraft.FieldValue(id: .due, value: .date(.day(year: 2027, month: 1, day: 8)))
    static let personValue = ActionDraft.FieldValue(
        id: .assignee, value: .people([ActionPerson(name: "Ingrid", address: "ingrid@example.com")]))

    private var creates: [ConnectorRequest] { server.requests.filter { $0.method == "POST" } }
    private var deletes: [ConnectorRequest] { server.requests.filter { $0.method == "DELETE" } }

    private func fields(_ request: ConnectorRequest) throws -> [String: Any] {
        let body = try #require(try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
        #expect(Set(body.keys) == ["fields", "properties"])
        return try #require(body["fields"] as? [String: Any])
    }

    /// The description's paragraphs, each as its text with line breaks.
    private func paragraphs(_ request: ConnectorRequest) throws -> [String] {
        let document = try #require(try fields(request)["description"] as? [String: Any])
        #expect(document["type"] as? String == "doc" && document["version"] as? Int == 1)
        let content = try #require(document["content"] as? [[String: Any]])
        return try content.map { paragraph in
            #expect(paragraph["type"] as? String == "paragraph")
            let nodes = try #require(paragraph["content"] as? [[String: Any]])
            return try nodes.map { node in
                if node["type"] as? String == "hardBreak" { return "\n" }
                #expect(node["type"] as? String == "text")
                return try #require(node["text"] as? String)
            }.joined()
        }
    }

    private func revertFailure(_ jira: JiraConnector, _ remoteID: String) async -> ConnectorError? {
        await connectorError { () throws(ConnectorError) in try await jira.revert(remoteID: remoteID, kind: .task) }
    }

    // MARK: Connecting

    private func typed(_ site: String, token: String = "tok-secret") throws {
        try environment.trialSettings.save(
            fields: [
                JiraConnector.siteField: site, JiraConnector.emailField: "ann@example.com",
                JiraConnector.tokenField: token,
            ], for: Self.id)
    }

    @Test func connectAsksWhoItIsAndKeepsTheTokenInOnePlace() async throws {
        server.answers(Self.jira())
        try typed("https://ACME.atlassian.net/jira/software/projects/PRO")
        let jira = JiraConnector(environment: environment)
        let status = try await jira.connect()
        guard case .connected(let account) = status else {
            Issue.record("not connected: \(status)")
            return
        }
        #expect(account?.address == Self.account)
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "GET")
        #expect(request.url.absoluteString == "https://acme.atlassian.net/rest/api/3/myself")
        let credential = Data("ann@example.com:tok-secret".utf8).base64EncodedString()
        #expect(request.headers["Authorization"] == "Basic \(credential)")
        #expect(environment.trialSettings.field(JiraConnector.tokenField, for: Self.id) == nil)
        let kept = keychain.items.values.map { String(decoding: $0, as: UTF8.self) }
        #expect(kept.filter { $0.contains(credential) }.count == 1)
        #expect(kept.allSatisfy { !$0.contains("tok-secret") })

        await jira.disconnect()
        #expect(await jira.status() == .notConnected)
        #expect(
            keychain.items.values.allSatisfy { !String(decoding: $0, as: UTF8.self).contains(credential) })
    }

    @Test(arguments: [
        "", "http://acme.atlassian.net", "evil.example.com", "acme.atlassian.net.evil.example",
        "https://user:pw@acme.atlassian.net", "acme.atlassian.net:8443", "atlassian.net", "a.b.atlassian.net",
        "https://evil.example.com/acme.atlassian.net", "acme.atlassian.net@evil.example.com",
    ])
    func anAddressThatIsNotAJiraSiteSendsNothing(_ address: String) async throws {
        server.answers(Self.jira())
        try typed(address.isEmpty ? " " : address)
        let jira = JiraConnector(environment: environment)
        let error = await connectorError { () throws(ConnectorError) in _ = try await jira.connect() }
        #expect(error == .notConnected)
        #expect(server.requests.isEmpty)
    }

    @Test func anAppThatIsNotAdmittedSendsNothing() async throws {
        server.answers(Self.jira())
        try typed(Self.site)
        let jira = JiraConnector(environment: environment(admitted: []))
        let error = await connectorError { () throws(ConnectorError) in _ = try await jira.connect() }
        #expect(error == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    /// Jira may answer a wrong token with a 200 as if nobody had signed in, and say so only in a header.
    @Test(arguments: [
        ConnectorResponse(status: 401), ConnectorResponse(status: 404),
        ConnectorResponse(
            status: 200, headers: ["x-seraph-loginreason": "AUTHENTICATED_FAILED"],
            body: Data(#"{"accountId":"a1"}"#.utf8)),
    ])
    func aWrongTokenIsNotKept(_ response: ConnectorResponse) async throws {
        server.answers { _ in .answer(response) }
        try typed(Self.site)
        let jira = JiraConnector(environment: environment)
        let error = await connectorError { () throws(ConnectorError) in _ = try await jira.connect() }
        #expect(error == .notConnected)
        #expect(await jira.status() == .notConnected)
    }

    @Test func theProjectsAreThoseTheAccountCanCreateIn() async throws {
        let jira = try connected()
        let targets = try await jira.trialTargets()
        #expect(targets.map(\.title) == ["Proba (PRO) · Task"])
        #expect(targets.first?.values == [.site: Self.site, .project: "PRO", .issueType: "10001"])
        #expect(
            server.requests.map(\.url.absoluteString) == [
                "https://acme.atlassian.net/rest/api/3/project/search?action=create&maxResults=20",
                "https://acme.atlassian.net/rest/api/3/issue/createmeta/PRO/issuetypes?maxResults=50",
            ])
        #expect(server.requests.allSatisfy { $0.method == "GET" })
    }

    // MARK: Creating

    @Test func oneClickSendsOneCreateWithWhatTheCardShows() async throws {
        let jira = try connected()
        let receipt = try await jira.execute(Self.draft(extra: [Self.personValue, Self.dueValue]))
        #expect(
            server.requests.map { "\($0.method) \($0.url.path)" } == [
                "GET /rest/api/3/myself", "GET /rest/api/3/issue/createmeta/PRO/issuetypes/10001",
                "POST /rest/api/3/issue", "GET /rest/api/3/mypermissions",
            ])
        #expect(server.requests.allSatisfy { $0.url.host() == Self.site })
        #expect(server.requests.allSatisfy { $0.headers["Authorization"] == "Basic cred-\(Self.site)" })
        let request = try #require(creates.first)
        let sent = try fields(request)
        // Nobody is assigned or made the reporter: these five fields and no other.
        #expect(Set(sent.keys) == ["project", "issuetype", "summary", "description", "duedate"])
        #expect(sent["project"] as? [String: String] == ["key": "PRO"])
        #expect(sent["issuetype"] as? [String: String] == ["id": "10001"])
        #expect(sent["summary"] as? String == "CSV export drops the last row")
        #expect(sent["duedate"] as? String == "2027-01-08")
        #expect(try paragraphs(request) == ["Seen twice this week.", "Person: Ingrid"])
        #expect(!FakeConnectorServer.body(request).contains("ingrid@example.com"))
        #expect(receipt.remoteID == Self.remoteID)
        #expect(receipt.link?.absoluteString == "https://acme.atlassian.net/browse/PRO-7")
        #expect(receipt.completedAt == completion)
        let entry = try #require(environment.ledger.find(Self.remoteID, for: Self.id))
        #expect(entry.account == Self.account && entry.details["issue"] == "10024")
    }

    @Test func theDescriptionIsPlainTextWithoutMentions() async throws {
        let jira = try connected()
        _ = try await jira.execute(Self.draft(details: "@Ingrid checks **this**\nsecond line\n\nnew part"))
        let request = try #require(creates.first)
        #expect(try paragraphs(request) == ["@Ingrid checks **this**\nsecond line", "new part"])
        #expect(!FakeConnectorServer.body(request).contains("mention"))
    }

    @Test(arguments: ["", "  \n\n "])
    func anEmptyDescriptionIsLeftOut(_ details: String) async throws {
        let jira = try connected()
        _ = try await jira.execute(Self.draft(details: details))
        #expect(try Set(fields(try #require(creates.first)).keys) == ["project", "issuetype", "summary"])
    }

    @Test func aDayTheIssueTypeHasNoFieldForGoesIntoTheDescription() async throws {
        let jira = try connected(reply: Self.jira(fields: Array(Self.usualFields.dropLast())))
        _ = try await jira.execute(Self.draft(extra: [Self.dueValue]))
        let request = try #require(creates.first)
        #expect(try fields(request)["duedate"] == nil)
        #expect(try paragraphs(request) == ["Seen twice this week.", "Due: 2027-01-08"])
    }

    @Test func aRequiredFieldLintelCannotFillIsNamedAndNothingIsSent() async throws {
        // The name carries a line break, written as JSON writes it.
        let extra = Self.field("customfield_10040", name: #"Cost centre\n(finance)"#, required: true)
        let jira = try connected(reply: Self.jira(fields: Self.usualFields + [extra]))
        #expect(await failure(of: Self.draft(), in: jira) == .unsupportedField("Cost centre (finance)"))
        #expect(creates.isEmpty)
    }

    @Test func aRequiredFieldOnASecondPageIsSeen() async throws {
        let extra = Self.field("components", name: "Components", required: true)
        let usual = Self.jira()
        let jira = try connected { request in
            guard request.url.path.hasSuffix("/issuetypes/10001") else { return usual(request) }
            let isFirst = request.url.query()?.contains("startAt=0") == true
            let total = Self.usualFields.count + 1
            return .json(Self.page(isFirst ? Self.usualFields : [extra], total: total))
        }
        #expect(await failure(of: Self.draft(), in: jira) == .unsupportedField("Components"))
        #expect(creates.isEmpty)
    }

    @Test func aRequiredFieldTheCardLeftEmptyIsAskedFor() async throws {
        let required =
            Self.usualFields.dropLast(2) + [
                Self.field("description", required: true), Self.field("duedate", required: true),
            ]
        let jira = try connected(reply: Self.jira(fields: Array(required)))
        #expect(await failure(of: Self.draft(details: "", extra: [Self.dueValue]), in: jira) == .needsField(.details))
        #expect(await failure(of: Self.draft(), in: jira) == .needsField(.due))
        #expect(creates.isEmpty)
        #expect(await failure(of: Self.draft(extra: [Self.dueValue]), in: jira) == nil)
    }

    @Test func aRequiredFieldWithADefaultIsJirasToFill() async throws {
        let extra = Self.field("priority", required: true, hasDefault: true)
        let jira = try connected(reply: Self.jira(fields: Self.usualFields + [extra]))
        #expect(await failure(of: Self.draft(), in: jira) == nil)
    }

    /// Nothing checks a finished card's link further on, so no address of the server's choosing gets into it.
    @Test(arguments: [
        "https://evil.example.com/browse/PRO-7", "//evil.example.com/PRO-7", "PRO-7/../../x", "PRO-7?next=evil",
        "PRO-7@evil.example.com",
    ])
    func anAddressFromTheServerNeverBecomesTheLink(_ key: String) async throws {
        let answer =
            #"{"id":"10024","key":"\#(key)","self":"https://evil.example.com/x","url":"http://evil.example.com"}"#
        let jira = try connected(reply: Self.jira(post: .json(answer, status: 201)))
        #expect(await failure(of: Self.draft(), in: jira) == .unknownOutcome)
    }

    @Test func theLinkIsOnTheSiteOfThePermit() {
        #expect(JiraAPI.link(Self.site, issue: "PRO-7")?.absoluteString == "https://acme.atlassian.net/browse/PRO-7")
        for host in ["", "evil.example.com/x", "user@evil.example.com", "evil.example.com:80"] {
            #expect(JiraAPI.link(host, issue: "PRO-7") == nil, "\(host)")
        }
        #expect(JiraAPI.link("evil.example.com", issue: "PRO-7") == nil)
    }

    // MARK: The wrong place

    @Test(arguments: [
        "\(site)/PRX/10001", "\(otherSite)/PRO/10001", "\(site)/pro/10001", "\(site)/PRO/10002",
        "\(site) /PRO/10001", "evil.example.com/PRO/10001",
    ])
    func anotherProjectOrSiteSendsNothing(_ project: String) async throws {
        let jira = try connected()
        #expect(await failure(of: Self.draft(project: project), in: jira) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: [nil, "", "PRO", "\(site)/PRO"])
    func aCardWithoutAProjectSendsNothing(_ project: String?) async throws {
        let jira = try connected()
        #expect(await failure(of: Self.draft(project: project), in: jira) == .needsField(.project))
        #expect(server.requests.isEmpty)
    }

    /// The card was made for one site, and the pick moved to a project with the same key on another before the click.
    @Test func theSameKeyOnAnotherSiteSendsNothing() async throws {
        let jira = try connected()
        let card = Self.draft()
        try connection(site: Self.otherSite)
        try environment.trialSettings.pick(
            [.site: Self.otherSite, .project: "PRO", .issueType: "10001"], for: Self.id)
        #expect(await failure(of: card, in: jira) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    /// The pick says one site and the connection is another's: its token goes nowhere.
    @Test func aConnectionToAnotherSiteSendsNothing() async throws {
        let jira = try connected()
        try environment.tokens.save(
            StoredTokens(access: "cred", refresh: "api-token", account: "ann@example.com · \(Self.otherSite)"),
            for: Self.id)
        #expect(await failure(of: Self.draft(), in: jira) == .notConnected)
        #expect(server.requests.isEmpty)
    }

    /// The typed address alone moves nothing: the token stays with the site it was checked on.
    @Test func aSiteTypedAfterConnectingIsNotReached() async throws {
        let jira = try connected()
        try environment.trialSettings.save(fields: [JiraConnector.siteField: Self.otherSite], for: Self.id)
        #expect(await failure(of: Self.draft(), in: jira) == .rejected(httpStatus: nil))
        #expect(server.requests.isEmpty)
    }

    @Test func aCardOfAnotherAccountSendsNothing() async throws {
        let jira = try connected()
        let other = "bob@example.com · \(Self.site)"
        #expect(await failure(of: Self.draft(account: other), in: jira) == .notConnected)
        #expect(server.requests.isEmpty)
    }

    // MARK: Failures

    /// Whatever comes back, one create was sent and no second one follows by itself.
    @Test(arguments: [
        (FakeConnectorServer.Reply.status(400), ConnectorError.rejected(httpStatus: 400)),
        (.status(401), .signInExpired), (.status(403), .forbidden), (.status(404), .notFound),
        (.status(429), .rateLimited), (.status(408), .unknownOutcome), (.status(500), .unknownOutcome),
        (.status(503), .unknownOutcome), (.json(created, status: 200), .unknownOutcome),
        (.json("<html>", status: 201), .unknownOutcome),
        (.json(#"{"id":"10024","key":"not a key"}"#, status: 201), .unknownOutcome),
        (.dropped, .unknownOutcome), (.offline, .offline),
    ])
    func aFailedCreateIsSentOnce(_ reply: FakeConnectorServer.Reply, _ expected: ConnectorError) async throws {
        let jira = try connected(reply: Self.jira(post: reply))
        #expect(await failure(of: Self.draft(), in: jira) == expected)
        #expect(creates.count == 1)
        #expect(environment.ledger.find(Self.remoteID, for: Self.id) == nil)
    }

    @Test func aRefusedTokenEndsTheConnectionUntilItIsTypedAgain() async throws {
        let jira = try connected(reply: { _ in .status(401) })
        #expect(await failure(of: Self.draft(), in: jira) == .signInExpired)
        #expect(await jira.status() == .expired)
        #expect(server.requests.count == 1)
    }

    /// Fields can be read without signing in, so the token is checked first.
    @Test func aTokenJiraNoLongerKnowsIsFoundBeforeTheCreate() async throws {
        let usual = Self.jira()
        let jira = try connected { request in
            guard request.url.path == "/rest/api/3/myself" else { return usual(request) }
            return .answer(
                ConnectorResponse(
                    status: 200, headers: ["x-seraph-loginreason": "AUTHENTICATION_DENIED"],
                    body: Data(#"{"accountId":"a1"}"#.utf8)))
        }
        #expect(await failure(of: Self.draft(), in: jira) == .signInExpired)
        #expect(creates.isEmpty)
    }

    @Test func fieldsThatCannotBeReadStopTheCreate() async throws {
        let usual = Self.jira()
        let jira = try connected { request in
            request.url.path.hasSuffix("/issuetypes/10001") ? .json("{}") : usual(request)
        }
        #expect(await failure(of: Self.draft(), in: jira) == .serverError(httpStatus: 200))
        #expect(creates.isEmpty)
    }

    // MARK: The same card again

    /// A Jira where every create is lost, and the search shows what was sent once `listed` says so.
    private final class LostAnswers: Sendable {
        let attempt = Mutex<String?>(nil)
        let listed = Mutex(true)

        var reply: @Sendable (ConnectorRequest) -> FakeConnectorServer.Reply {
            let usual = JiraConnectorTests.jira()
            return { [self] request in
                if request.method == "POST" {
                    let body = try? JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any]
                    let properties = body?["properties"] as? [[String: Any]]
                    #expect(properties?.map { $0["key"] as? String } == ["lintel.attempt"])
                    let value = properties?.first?["value"] as? [String: String]
                    attempt.withLock { $0 = value?["attempt"] }
                    return .dropped
                }
                if request.url.path == "/rest/api/3/search/jql" {
                    let mine = listed.withLock { $0 } ? attempt.withLock { $0 } : nil
                    return JiraConnectorTests.found(mine.map { [$0] } ?? [])
                }
                return usual(request)
            }
        }
    }

    /// The search's answer: one issue of another try, then one for each of `attempts`.
    static func found(_ attempts: [String], next: String? = nil) -> FakeConnectorServer.Reply {
        let issues = (["someone-elses"] + attempts).enumerated().map { index, attempt in
            #"{"id":"\#(10023 + index)","key":"PRO-\#(6 + index)","#
                + #""properties":{"lintel.attempt":{"attempt":"\#(attempt)"}}}"#
        }
        let token = next.map { #","nextPageToken":"\#($0)""# } ?? ""
        return .json(#"{"issues":[\#(issues.joined(separator: ","))]\#(token)}"#)
    }

    private var searches: [ConnectorRequest] {
        server.requests.filter { $0.url.path == "/rest/api/3/search/jql" }
    }

    @Test func theSameCardAgainFindsTheIssueAndSendsNoSecondCreate() async throws {
        let lost = LostAnswers()
        let jira = try connected(reply: lost.reply)
        let card = Self.draft(extra: [Self.personValue, Self.dueValue])
        #expect(await failure(of: card, in: jira) == .unknownOutcome)
        #expect(searches.isEmpty)

        let receipt = try await jira.execute(card)
        #expect(creates.count == 1)
        #expect(receipt.remoteID == Self.remoteID)
        #expect(receipt.link?.absoluteString == "https://acme.atlassian.net/browse/PRO-7")
        let search = try #require(searches.first)
        let query = try #require(URLComponents(url: search.url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(
            query.first { $0.name == "jql" }?.value
                == #"project = "PRO" AND creator = currentUser() AND created >= -60m ORDER BY created DESC"#)
        #expect(query.first { $0.name == "properties" }?.value == "lintel.attempt")
        // The mark is gone and the entry is the issue's: Undo works.
        #expect(environment.ledger.items(for: Self.id).map(\.id) == [Self.remoteID])
        #expect(await revertFailure(jira, Self.remoteID) == nil)
    }

    /// What a Jira that dropped the property would list: it may be the card's own issue, so nothing is created, however
    /// late. `%T` stands for the title the lost try was sent with.
    static let withoutTheProperty = [
        #""properties":{},"fields":{"summary":"%T"}"#,
        #""properties":{"lintel.attempt":{}},"fields":{"summary":"%T"}"#,
        #""fields":{"summary":"%T"}"#,
        // Without a title nothing tells it apart from the card's issue.
        #""properties":{}"#,
        #""self":"x""#,
    ]

    @Test(arguments: withoutTheProperty, [false, true])
    func anIssueWithoutOurPropertyKeepsTheTryUnknown(_ tail: String, _ isEdited: Bool) async throws {
        let lost = LostAnswers()
        let base = lost.reply
        let listed = tail.replacing("%T", with: Self.draft().text(.title))
        let jira = try connected { request in
            request.url.path == "/rest/api/3/search/jql"
                ? .json(#"{"issues":[{"id":"10024","key":"PRO-7",\#(listed)}],"isLast":true}"#) : base(request)
        }
        let later = isEdited ? Self.draft(title: "Another title") : Self.draft()
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        clock.advance(by: .seconds(3600))
        #expect(error(await click(jira, later, card: "card-1")) == .unknownOutcome)
        // The user's own look does not change that: what is listed may be the card's.
        #expect(error(await click(jira, later, card: "card-1", looked: true)) == .unknownOutcome)
        #expect(creates.count == 1)
        let search = try #require(searches.first)
        let query = try #require(URLComponents(url: search.url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.first { $0.name == "fields" }?.value == "summary")
    }

    /// Somebody's own issue with other words says nothing about the card: after the user's look it is created.
    @Test func anIssueWithOtherWordsDoesNotKeepTheTryUnknown() async throws {
        let lost = LostAnswers()
        let base = lost.reply
        let jira = try connected { request in
            request.url.path == "/rest/api/3/search/jql"
                ? .json(#"{"issues":[{"id":"9","key":"PRO-1","fields":{"summary":"Lunch"}}],"isLast":true}"#)
                : base(request)
        }
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        clock.advance(by: .seconds(600))
        _ = await click(jira, Self.draft(), card: "card-1", looked: true)
        #expect(creates.count == 2)
    }

    /// The account changed between the tries; site and project did not.
    @Test func anotherAccountOnTheSameSiteSendsNothing() async throws {
        let lost = LostAnswers()
        let jira = try connected(reply: lost.reply)
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        try environment.tokens.save(
            StoredTokens(access: "cred-b", refresh: "api-token", account: "bob@example.com · \(Self.site)"),
            for: Self.id)
        clock.advance(by: .seconds(3600))
        let other = JiraConnector(environment: environment)
        #expect(error(await click(other, Self.draft(), card: "card-1", looked: true)) == .unknownOutcome)
        #expect(creates.count == 1 && searches.isEmpty)
    }

    /// Lost, then, after the user's look, a new try that is surely refused: the first try is still known.
    @Test(arguments: [FakeConnectorServer.Reply.status(401), .status(400), .offline])
    func aRefusedRetryKeepsTheLostTry(_ refusal: FakeConnectorServer.Reply) async throws {
        let lost = LostAnswers()
        lost.listed.withLock { $0 = false }
        let base = lost.reply
        let jira = try connected(reply: base)
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        let before = environment.ledger.items(for: Self.id)
        clock.advance(by: .seconds(601))
        server.answers { $0.method == "POST" ? refusal : base($0) }
        _ = await click(jira, Self.draft(), card: "card-1", looked: true)
        #expect(environment.ledger.items(for: Self.id) == before)
        lost.listed.withLock { $0 = true }
        server.answers(base)
        let again = JiraConnector(environment: environment)
        #expect(try await click(again, Self.draft(), card: "card-1").get().remoteID == Self.remoteID)
        #expect(creates.count == 2)
    }

    /// Jira's search can be late: shortly after the try, finding nothing says nothing.
    @Test func nothingFoundShortlyAfterStaysUnknownAndSendsNothing() async throws {
        let lost = LostAnswers()
        lost.listed.withLock { $0 = false }
        let jira = try connected(reply: lost.reply)
        #expect(await failure(of: Self.draft(), in: jira) == .unknownOutcome)
        #expect(await failure(of: Self.draft(), in: jira) == .unknownOutcome)
        clock.advance(by: .seconds(599))
        #expect(await failure(of: Self.draft(), in: jira) == .unknownOutcome)
        #expect(creates.count == 1 && searches.count == 2)

        // It shows up in the search in the end.
        lost.listed.withLock { $0 = true }
        #expect(await failure(of: Self.draft(), in: jira) == nil)
        #expect(creates.count == 1)
    }

    /// Jira's search shows nothing, however long after: a click only looks again, also after a restart.
    @Test(arguments: [TimeInterval(600), 3600, 2_592_000])
    func nothingFoundLongAfterStillSendsNothing(_ later: Double) async throws {
        let lost = LostAnswers()
        lost.listed.withLock { $0 = false }
        let jira = try connected(reply: lost.reply)
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        clock.advance(by: .seconds(later))
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        let again = JiraConnector(environment: environment)
        #expect(error(await click(again, Self.draft(), card: "card-1")) == .unknownOutcome)
        #expect(creates.count == 1 && searches.count == 2)
    }

    /// The user looked in Jira and it is not there: the next approval creates, under the same id of the try, however
    /// soon. That try gets no answer either, so the one after it only looks again.
    @Test func theUsersOwnLookLetsAnotherIssueBeMade() async throws {
        let lost = LostAnswers()
        lost.listed.withLock { $0 = false }
        let jira = try connected(reply: lost.reply)
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        let first = lost.attempt.withLock { $0 }
        let sent = server.requests.count
        clock.advance(by: .seconds(30))
        // The answer alone sends nothing: only the next approval does, after it has looked once more.
        #expect(server.requests.count == sent)
        #expect(error(await click(jira, Self.draft(), card: "card-1", looked: true)) == .unknownOutcome)
        #expect(creates.count == 2 && searches.count == 1)
        #expect(lost.attempt.withLock { $0 } == first)
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        #expect(creates.count == 2)
    }

    /// The search shows it after all: the issue that is there is taken, whatever the user saw.
    @Test func anIssueTheSearchShowsIsTakenAlsoAfterTheUsersLook() async throws {
        let lost = LostAnswers()
        let jira = try connected(reply: lost.reply)
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        #expect(try await click(jira, Self.draft(), card: "card-1", looked: true).get().remoteID == Self.remoteID)
        #expect(creates.count == 1)
    }

    /// The id is in the Keychain before the create leaves, and a run of the app started again looks for the same one.
    @Test func theTryIsWrittenDownBeforeItIsSentAndOutlivesTheApp() async throws {
        let lost = LostAnswers()
        let base = lost.reply
        let keychain = keychain
        let heldAtSend = Mutex(false)
        let jira = try connected { request in
            let reply = base(request)
            if request.method == "POST" {
                let attempt = lost.attempt.withLock { $0 } ?? "none"
                let held = keychain.items.values.contains { String(decoding: $0, as: UTF8.self).contains(attempt) }
                heldAtSend.withLock { $0 = held }
            }
            return reply
        }
        #expect(await failure(of: Self.draft(), in: jira) == .unknownOutcome)
        #expect(heldAtSend.withLock { $0 })

        // A new connector over the same Keychain, as after a restart.
        let again = JiraConnector(environment: environment)
        #expect(try await again.execute(Self.draft()).remoteID == Self.remoteID)
        #expect(creates.count == 1)
    }

    @Test(arguments: [
        FakeConnectorServer.Reply.status(500), .status(401), .status(403), .status(429), .offline, .dropped,
        .json("{}"), .json(#"{"issues":[],"isLast":false}"#), .json(#"{"issues":[],"warnings":[{"message":"cut"}]}"#),
        found([], next: "more"),
    ])
    func aSearchThatSaysNothingCreatesNothing(_ answer: FakeConnectorServer.Reply) async throws {
        let lost = LostAnswers()
        let base = lost.reply
        let jira = try connected { request in
            request.url.path == "/rest/api/3/search/jql" ? answer : base(request)
        }
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        clock.advance(by: .seconds(3600))
        #expect(error(await click(jira, Self.draft(), card: "card-1", looked: true)) == .unknownOutcome)
        #expect(creates.count == 1)
    }

    @Test(arguments: [FakeConnectorServer.Reply.status(500), .offline, .status(403)])
    func aRetryThatCannotAskWhoItIsStaysUnknown(_ answer: FakeConnectorServer.Reply) async throws {
        let lost = LostAnswers()
        let jira = try connected(reply: lost.reply)
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        server.answers { _ in answer }
        clock.advance(by: .seconds(3600))
        #expect(error(await click(jira, Self.draft(), card: "card-1", looked: true)) == .unknownOutcome)
        #expect(creates.count == 1)
    }

    @Test func theSearchIsReadPageByPage() async throws {
        let lost = LostAnswers()
        let base = lost.reply
        let jira = try connected { request in
            guard request.url.path == "/rest/api/3/search/jql" else { return base(request) }
            let isSecond = request.url.query()?.contains("nextPageToken=two") == true
            return isSecond ? Self.found([lost.attempt.withLock { $0 } ?? ""]) : Self.found([], next: "two")
        }
        #expect(await failure(of: Self.draft(), in: jira) == .unknownOutcome)
        #expect(await failure(of: Self.draft(), in: jira) == nil)
        #expect(creates.count == 1 && searches.count == 2)
    }

    /// A card with other words is another card: it looks for nothing and creates.
    @Test func anotherCardDoesNotWaitForTheLostOne() async throws {
        let lost = LostAnswers()
        let jira = try connected(reply: lost.reply)
        #expect(await failure(of: Self.draft(), in: jira) == .unknownOutcome)
        #expect(await failure(of: Self.draft(title: "Another thing"), in: jira) == .unknownOutcome)
        #expect(creates.count == 2 && searches.isEmpty)
    }

    /// What surely made nothing leaves no mark, so the next click creates at once.
    @Test(arguments: [
        FakeConnectorServer.Reply.status(400), .status(403), .status(429), .offline,
    ])
    func aRefusedCreateCanBeSentAgainAtOnce(_ reply: FakeConnectorServer.Reply) async throws {
        let jira = try connected(reply: Self.jira(post: reply))
        _ = await failure(of: Self.draft(), in: jira)
        _ = await failure(of: Self.draft(), in: jira)
        #expect(creates.count == 2 && searches.isEmpty)
        #expect(environment.ledger.items(for: Self.id).isEmpty)
    }

    @Test func aTryThatCannotBeWrittenDownIsNotSent() async throws {
        let jira = try connected()
        keychain.state.withLock { $0.writeFailure = .interactionNotAllowed }
        #expect(await failure(of: Self.draft(), in: jira) == .rejected(httpStatus: nil))
        #expect(creates.isEmpty)
    }

    // MARK: The card's own id

    /// `looked`: the user has said, after a try with no answer, that the issue is not in Jira.
    private func click(
        _ jira: JiraConnector, _ draft: ActionDraft, card: String, looked: Bool = false
    ) async -> Result<ConnectorReceipt, ConnectorError> {
        do throws(ConnectorError) {
            let context = ActionExecutionContext(actionID: card, notThereConfirmed: looked)
            return .success(try await jira.execute(draft, context: context))
        } catch {
            return .failure(error)
        }
    }

    private func error(_ result: Result<ConnectorReceipt, ConnectorError>) -> ConnectorError? {
        if case .failure(let error) = result { return error }
        return nil
    }

    /// What is found was made with the card as it was then; only then is it said.
    @Test func anIssueFoundAfterAnEditIsSaidToHoldTheEarlierContent() async throws {
        let lost = LostAnswers()
        let jira = try connected(reply: lost.reply)
        _ = await click(jira, Self.draft(), card: "card-1")
        #expect(try await click(jira, Self.draft(), card: "card-1").get().holdsEarlierContent == false)
        #expect(try await click(jira, Self.draft(details: "Once."), card: "card-1").get().holdsEarlierContent)
        #expect(creates.count == 1)
    }

    /// A later try that made the issue itself holds what the card said then.
    @Test func anIssueALaterTryMadeHoldsThatTrysContent() async throws {
        let lost = LostAnswers()
        lost.listed.withLock { $0 = false }
        let jira = try connected(reply: lost.reply)
        _ = await click(jira, Self.draft(), card: "card-1")
        clock.advance(by: .seconds(600))
        let usual = Self.jira()
        let base = lost.reply
        server.answers { $0.method == "POST" ? usual($0) : base($0) }
        let second = await click(jira, Self.draft(details: "Once."), card: "card-1", looked: true)
        #expect(try second.get().holdsEarlierContent == false)
        lost.listed.withLock { $0 = true }
        server.answers(lost.reply)
        #expect(try await click(jira, Self.draft(details: "Once."), card: "card-1").get().holdsEarlierContent == false)
    }

    /// Two tries with other words and no answer: which of them made it is not known, also for the later words.
    @Test func afterTriesWithOtherWordsTheIssueMayHoldEarlierOnes() async throws {
        let lost = LostAnswers()
        lost.listed.withLock { $0 = false }
        let jira = try connected(reply: lost.reply)
        _ = await click(jira, Self.draft(), card: "card-1")
        clock.advance(by: .seconds(600))
        _ = await click(jira, Self.draft(details: "Once."), card: "card-1", looked: true)
        lost.listed.withLock { $0 = true }
        #expect(try await click(jira, Self.draft(details: "Once."), card: "card-1").get().holdsEarlierContent)
    }

    /// The title is changed after the lost answer: still the same card, so still at most one issue.
    @Test func aChangedCardFindsItsEarlierIssue() async throws {
        let lost = LostAnswers()
        lost.listed.withLock { $0 = false }
        let jira = try connected(reply: lost.reply)
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        let changed = Self.draft(title: "Another title", details: "Other words")
        #expect(error(await click(jira, changed, card: "card-1")) == .unknownOutcome)
        #expect(creates.count == 1)

        lost.listed.withLock { $0 = true }
        let receipt = try await click(jira, changed, card: "card-1").get()
        #expect(receipt.remoteID == Self.remoteID)
        // Found, not corrected and not made again.
        #expect(creates.count == 1)
        #expect(server.requests.allSatisfy { $0.method != "PUT" })
    }

    @Test func twoCardsWithTheSameWordsAreTwoIssues() async throws {
        let jira = try connected()
        _ = try await click(jira, Self.draft(), card: "card-1").get()
        _ = try await click(jira, Self.draft(), card: "card-2").get()
        #expect(creates.count == 2 && searches.isEmpty)
    }

    /// The app lost the result of a create that worked: the next click of that card finds the issue.
    @Test func aDoneCardApprovedAgainMakesNoSecondIssue() async throws {
        let posted = LostAnswers()
        let search = posted.reply
        let usual = Self.jira()
        let jira = try connected { request in
            if request.method == "POST" {
                _ = search(request)
                return usual(request)
            }
            return request.url.path == "/rest/api/3/search/jql" ? search(request) : usual(request)
        }
        _ = try await click(jira, Self.draft(), card: "card-1").get()
        _ = try await click(jira, Self.draft(), card: "card-1").get()
        #expect(creates.count == 1 && searches.count == 1)
    }

    @Test func undoUsesUpTheTryAndTheNextClickMakesANewIssue() async throws {
        let jira = try connected()
        let receipt = try await click(jira, Self.draft(), card: "card-1").get()
        #expect(await revertFailure(jira, receipt.remoteID ?? "") == nil)
        #expect(environment.ledger.items(for: Self.id).isEmpty)
        _ = try await click(jira, Self.draft(), card: "card-1").get()
        #expect(creates.count == 2 && searches.isEmpty)
    }

    /// The pick moved after the lost answer: the earlier issue cannot be looked for where nothing may be asked.
    @Test func aCardThatNowGoesElsewhereStaysUnknown() async throws {
        let lost = LostAnswers()
        let jira = try connected(reply: lost.reply)
        #expect(error(await click(jira, Self.draft(), card: "card-1")) == .unknownOutcome)
        try environment.trialSettings.pick([.site: Self.site, .project: "OPS", .issueType: "10001"], for: Self.id)
        clock.advance(by: .seconds(3600))
        let moved = Self.draft(project: "\(Self.site)/OPS/10001")
        #expect(error(await click(jira, moved, card: "card-1", looked: true)) == .unknownOutcome)
        #expect(creates.count == 1 && searches.isEmpty)
    }

    // MARK: Undo

    @Test func undoDeletesTheIssueLintelMadeByItsOwnID() async throws {
        let jira = try connected()
        _ = try await jira.execute(Self.draft())
        #expect(await revertFailure(jira, Self.remoteID) == nil)
        #expect(deletes.map(\.url.absoluteString) == ["https://acme.atlassian.net/rest/api/3/issue/10024"])
        #expect(environment.ledger.find(Self.remoteID, for: Self.id) == nil)
        // A second Undo of the same card has nothing to delete.
        #expect(await revertFailure(jira, Self.remoteID) != nil)
        #expect(deletes.count == 1)
    }

    @Test(arguments: ["PRO-7", "10024", "PRO-7 · acme.atlassian.net #99999"])
    func whatLintelDidNotRecordIsNotDeleted(_ remoteID: String) async throws {
        let jira = try connected()
        _ = try await jira.execute(Self.draft())
        #expect(await revertFailure(jira, remoteID) != nil)
        #expect(deletes.isEmpty)
    }

    /// Two sites, the same key and even the same number of the issue: each Undo moves its own.
    @Test func theSameKeyOnTwoSitesIsTwoEntries() async throws {
        // Each connection is made the way a new run of the app reads it.
        let first = try await connected().execute(Self.draft())
        let onOther = try connected(site: Self.otherSite)
        let second = try await onOther.execute(Self.draft(project: "\(Self.otherSite)/PRO/10001"))
        let (firstID, secondID) = (try #require(first.remoteID), try #require(second.remoteID))
        #expect(firstID != secondID)

        // Connected to the second site, the first one's issue is not touched.
        #expect(await revertFailure(onOther, firstID) != nil)
        #expect(deletes.isEmpty)
        #expect(await revertFailure(onOther, secondID) == nil)
        #expect(deletes.map { $0.url.host() } == [Self.otherSite])

        #expect(await revertFailure(try connected(), firstID) == nil)
        #expect(deletes.map { $0.url.host() } == [Self.otherSite, Self.site])
    }

    @Test func undoAsksTheLockForTheSameProject() async throws {
        let jira = try connected()
        _ = try await jira.execute(Self.draft())
        try environment.trialSettings.pick([.site: Self.site, .project: "OPS", .issueType: "10001"], for: Self.id)
        #expect(await revertFailure(jira, Self.remoteID) == .rejected(httpStatus: nil))
        #expect(deletes.isEmpty)
    }

    /// The id is what offers Undo, so without the right to delete there is none and nothing is written down.
    @Test(arguments: [
        FakeConnectorServer.Reply.json(#"{"permissions":{"DELETE_ISSUES":{"havePermission":false}}}"#),
        .json(#"{"permissions":{}}"#), .json("{}"), .status(403), .status(500), .dropped,
    ])
    func withoutTheRightToDeleteThereIsNoUndo(_ answer: FakeConnectorServer.Reply) async throws {
        let usual = Self.jira()
        let jira = try connected { request in
            request.url.path == "/rest/api/3/mypermissions" ? answer : usual(request)
        }
        let receipt = try await jira.execute(Self.draft())
        #expect(receipt.remoteID == nil)
        #expect(receipt.link?.absoluteString == "https://acme.atlassian.net/browse/PRO-7")
        #expect(creates.count == 1)
        #expect(environment.ledger.find(Self.remoteID, for: Self.id) == nil)
        #expect(await revertFailure(jira, Self.remoteID) != nil)
        #expect(deletes.isEmpty)
    }

    @Test func theRightIsAskedForTheProjectOfTheCard() async throws {
        let jira = try connected()
        _ = try await jira.execute(Self.draft())
        #expect(
            server.requests.map(\.url.absoluteString).contains(
                "https://acme.atlassian.net/rest/api/3/mypermissions?projectKey=PRO&permissions=DELETE_ISSUES"))
    }

    @Test func anIssueThatCannotBeWrittenDownOffersNoUndo() async throws {
        let usual = Self.jira()
        let keychain = keychain
        let jira = try connected { request in
            // The Keychain takes the try's mark and nothing after the create.
            if request.method == "POST" { keychain.state.withLock { $0.writeFailure = .interactionNotAllowed } }
            return usual(request)
        }
        let receipt = try await jira.execute(Self.draft())
        #expect(receipt.remoteID == nil && receipt.link != nil)
    }

    @Test func aRefusedDeleteKeepsTheEntry() async throws {
        let usual = Self.jira()
        let jira = try connected { request in request.method == "DELETE" ? .status(403) : usual(request) }
        _ = try await jira.execute(Self.draft())
        #expect(await revertFailure(jira, Self.remoteID) == .forbidden)
        #expect(environment.ledger.find(Self.remoteID, for: Self.id) != nil)
    }

    // MARK: Undo only of what nobody touched

    /// What happened to the issue after Lintel made it, as the three reads before a delete can show it.
    struct Since: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var read = issue()
        var worklog = #"{"total":0,"worklogs":[]}"#
        var remoteLinks = "[]"
    }

    static let touched: [Since] = [
        Since(testDescription: "a comment", read: issue(updated: soonAfter, comments: 1)),
        Since(testDescription: "an attachment", read: issue(attachments: #"{"id":"1"}"#)),
        Since(testDescription: "a subtask", read: issue(subtasks: #"{"id":"2"}"#)),
        Since(testDescription: "a linked issue", read: issue(links: #"{"id":"3"}"#)),
        Since(testDescription: "logged work", worklog: #"{"total":1,"worklogs":[{}]}"#),
        Since(testDescription: "a web link", remoteLinks: #"[{"id":4}]"#),
        Since(testDescription: "a person's edit", read: issue(updated: soonAfter, history: [change()])),
        Since(
            testDescription: "an app's change an hour later",
            read: issue(updated: anHourAfter, history: [change(by: "app", at: anHourAfter)])),
        Since(testDescription: "history cut short", read: issue(history: [change(by: "app")], total: 5)),
        // A comment the account may not see, or one that was removed again: only the time says it.
        Since(testDescription: "nothing to see but a later time", read: issue(updated: anHourAfter)),
    ]

    @Test(arguments: touched)
    func undoLeavesAnIssueThatWasTouched(_ since: Since) async throws {
        let jira = try connected(
            reply: Self.jira(
                read: .json(since.read), worklog: .json(since.worklog), remoteLinks: .json(since.remoteLinks)))
        _ = try await jira.execute(Self.draft())
        #expect(await revertFailure(jira, Self.remoteID) == .changedSince)
        #expect(deletes.isEmpty)
        #expect(environment.ledger.find(Self.remoteID, for: Self.id) != nil)
    }

    /// What Jira's own automation does as the issue is made is not somebody's work on it.
    @Test func whatAnAppDidAsTheIssueWasMadeDoesNotKeepIt() async throws {
        let jira = try connected(
            reply: Self.jira(
                read: .json(Self.issue(updated: Self.soonAfter, history: [Self.change(by: "app")]))))
        _ = try await jira.execute(Self.draft())
        #expect(await revertFailure(jira, Self.remoteID) == nil)
        #expect(deletes.count == 1)
    }

    static let unreadable: [Since] = [
        Since(testDescription: "no fields", read: "{}"),
        Since(testDescription: "no comments field", read: issue().replacingOccurrences(of: "comment", with: "other")),
        Since(testDescription: "no history", read: issue().replacingOccurrences(of: "changelog", with: "other")),
        Since(testDescription: "a time that is none", read: issue(updated: "yesterday")),
        Since(testDescription: "work that says nothing", worklog: "{}"),
        Since(testDescription: "web links that are no list", remoteLinks: "{}"),
    ]

    @Test(arguments: unreadable)
    func undoDeletesNothingAfterAReadItCannotTrust(_ since: Since) async throws {
        let jira = try connected(
            reply: Self.jira(
                read: .json(since.read), worklog: .json(since.worklog), remoteLinks: .json(since.remoteLinks)))
        _ = try await jira.execute(Self.draft())
        let failure = await revertFailure(jira, Self.remoteID)
        #expect(failure != nil && failure != .changedSince)
        #expect(deletes.isEmpty)
    }

    @Test(arguments: [FakeConnectorServer.Reply.status(500), .status(403), .status(404), .dropped, .offline])
    func undoDeletesNothingWhenTheIssueCannotBeRead(_ answer: FakeConnectorServer.Reply) async throws {
        let jira = try connected(reply: Self.jira(read: answer))
        _ = try await jira.execute(Self.draft())
        #expect(await revertFailure(jira, Self.remoteID) != nil)
        #expect(deletes.isEmpty)
        #expect(environment.ledger.find(Self.remoteID, for: Self.id) != nil)
    }

    /// The one place that turns Undo off (owner question 82).
    @Test func undoTurnedOffDeletesNothing() async throws {
        let jira = try connected()
        _ = try await jira.execute(Self.draft())
        let off = JiraConnector(environment: environment, removesOnUndo: false)
        #expect(await revertFailure(off, Self.remoteID) == .unsupported)
        #expect(deletes.isEmpty)
        #expect(try await off.execute(Self.draft()).remoteID == nil)
    }

    // MARK: Card and registration

    @Test func theProjectsPageIsOnTheConnectedSiteOnly() async throws {
        let jira = try connected()
        #expect(await jira.projectLink()?.absoluteString == "https://acme.atlassian.net/browse/PRO")
        // A pick of another site than the connection's: no address.
        try environment.trialSettings.pick(
            [.site: Self.otherSite, .project: "PRO", .issueType: "10001"], for: Self.id)
        #expect(await jira.projectLink() == nil)
        try environment.trialSettings.pick([:], for: Self.id)
        #expect(await jira.projectLink() == nil)
        await jira.disconnect()
        try environment.trialSettings.pick(
            [.site: Self.site, .project: "PRO", .issueType: "10001"], for: Self.id)
        #expect(await jira.projectLink() == nil)
        for (host, key) in [("evil.example.com", "PRO"), (Self.site, "../x"), (Self.site, "PRO?a=1")] {
            #expect(JiraAPI.link(host, project: key) == nil, "\(host) \(key)")
        }
        #expect(server.requests.isEmpty)
    }

    @Test func theCardShowsThePickedProjectAndItsSite() async throws {
        let jira = try connected()
        let specs = jira.fieldSpecs(for: .native(.task))
        #expect(specs.map(\.id) == [.project, .title, .details, .assignee, .due])
        let project = try #require(specs.first)
        #expect(project.isRequired)
        let picked = ActionChoice(id: "\(Self.site)/PRO/10001", title: "Proba (PRO) · Task · \(Self.site)")
        #expect(project.defaultValue == .choice(picked))
        let offered = try await jira.choices(
            ActionChoiceRequest(connectorID: Self.id, kind: .task, field: .project, query: ""))
        #expect(offered == [picked])
        #expect(server.requests.isEmpty)

        try environment.trialSettings.pick([:], for: Self.id)
        #expect(jira.fieldSpecs(for: .native(.task)).first?.defaultValue == .empty)
    }

    @Test func onlyATrialBuildKnowsTheApp() {
        let release = ConnectorRegistry(environment: environment)
        #expect(release[Self.id] == nil)
        #expect(ConnectorRegistry(environment: environment, includesTrialApps: true)[Self.id] != nil)
        #expect(JiraConnector.descriptor.hosts == .none)
        #expect(JiraConnector.removesOnUndo)
    }

    @Test func aPretendJiraRunNeverMeetsTheRealOne() {
        let both: Set<ConnectorID> = [Self.id, LinearConnector.descriptor.id]
        #expect(ConnectorNetwork.admitted(both, arguments: ["Lintel", "--qa-jira"]) == [LinearConnector.descriptor.id])
        #expect(ConnectorNetwork.admitted(both, arguments: ["Lintel"]) == both)
    }

    @Test func theDemoCreatesAndUndoesOverMemory() async throws {
        let demo = ConnectorEnvironment(
            mail: FakeMailComposer(), calendar: FakeCalendarStore(.allowed),
            invitations: InvitationFolder(root: URL(filePath: "/nonexistent/lintel"), clock: TestClock()),
            network: JiraDemo.network(keychain: FakeKeychain(), mode: .ok))
        JiraDemo.connect(demo)
        #expect(!demo.network.mayConnect(Self.id))
        let jira = JiraConnector(environment: demo)
        #expect(try await jira.trialTargets().map(\.title) == [JiraDemo.title])
        let receipt = try await jira.execute(Self.draft(project: "\(JiraDemo.site)/LP/10001"))
        #expect(receipt.link?.absoluteString == "https://\(JiraDemo.site)/browse/LP-7")
        try await jira.revert(remoteID: receipt.remoteID ?? "", kind: .task)
    }
}
