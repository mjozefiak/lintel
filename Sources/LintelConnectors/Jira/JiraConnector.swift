import CryptoKit
import Foundation
import LintelKit

/// Creates issues in Jira Cloud over its REST API with the user's own API token (spec
/// `2026-12-09-post-meeting-actions`, phase 7). Trial only: writes go to the one project of the one site picked on the
/// "Trial connections" page (`TargetLock`), nobody is assigned, and Undo deletes only an issue Lintel created, by its
/// own id, with the account it was created with.
public struct JiraConnector: TrialConnector {
    static let siteField = "site"
    static let emailField = "email"
    static let tokenField = "token"
    /// The one place that turns Undo off (owner question 82): `false`, and nothing is ever deleted.
    static let removesOnUndo = true
    /// In a ledger entry: the issue's own id, which never changes, unlike its key.
    static let issueDetail = "issue"
    /// In the entry of a try: what knows the card again, its own id or else a hash of what it holds. The entry's key is
    /// the try's id.
    static let pendingDetail = "pending"
    /// In the entry of a made issue: the key of its try's entry, which Undo uses up.
    static let attemptDetail = "attempt"
    /// In the same entry: when it was sent, in seconds since 1970.
    static let sentDetail = "sent"
    /// In the entry of a try: a hash of what was sent, or `mixed` when tries with other content did not answer, so which
    /// of them made the thing is not known.
    static let contentDetail = "content"
    /// In the same entry: the titles sent in every try, a JSON array. They stay on this Mac, in the Keychain.
    static let titlesDetail = "titles"
    /// The session asks for a new access token after a 401, and an API token has none: the mark makes it ask
    /// `NoRenewal`, which ends the connection until the user types a token again.
    private static let renewal = "api-token"

    private static let name: LocalizedStringResource = LocalizedStringResource(
        "connectors.jira.name", defaultValue: "Jira", comment: "Connected apps and actions: Jira")

    public static let descriptor = ConnectorDescriptor(
        id: ConnectorID(rawValue: "jira"),
        group: .workTools,
        kinds: [.task],
        layout: .native(.task),
        auth: .apiToken,
        // The host is the user's site, typed: the transport reads it at every request.
        hosts: .none,
        hold: .fixed(.seconds(6)),
        copy: ConnectorCopy(
            name: name,
            help: LocalizedStringResource(
                "connectors.jira.help", defaultValue: "Creates the issues you approve",
                comment: "Connected apps: what Lintel uses Jira for"),
            via: LocalizedStringResource(
                "connectors.jira.via", defaultValue: "Goes to Jira. Jira gets exactly these fields.",
                comment: "Actions: the line of a Jira issue card"),
            viaOwnTask: LocalizedStringResource(
                "connectors.jira.viaOwnTask",
                defaultValue:
                    "Goes to Jira. This is your task, so Lintel does not write you into the issue as the person.",
                comment:
                    "Action card, under the fields: a task for the user themself. Lintel makes the issue and writes no person for them."
            )))

    public static let trialFields = [
        TrialField(
            id: siteField,
            label: LocalizedStringResource(
                "connectors.jira.site", defaultValue: "Site address",
                comment: "Trial connections: the address of the user's Jira, like name.atlassian.net"),
            isSecret: false),
        TrialField(
            id: emailField,
            label: LocalizedStringResource(
                "connectors.jira.email", defaultValue: "Email",
                comment: "Trial connections: the address of the Atlassian account"),
            isSecret: false),
        TrialField(
            id: tokenField,
            label: LocalizedStringResource(
                "connectors.jira.token", defaultValue: "API token",
                comment: "Trial connections: the token the user creates in their Atlassian account"),
            isSecret: true),
    ]

    public let environment: ConnectorEnvironment
    /// One per connector (`ConnectorTokenSession`). Its access token is the whole `Basic` credential, and its account
    /// names the site, so a credential never goes to another site than the one it was checked on.
    private let session: ConnectorTokenSession
    private let removes: Bool

    public init(environment: ConnectorEnvironment) {
        self.init(environment: environment, removesOnUndo: Self.removesOnUndo)
    }

    init(environment: ConnectorEnvironment, removesOnUndo: Bool) {
        self.environment = environment
        removes = removesOnUndo
        session = environment.trialSession(
            for: Self.descriptor, transport: Self.transport(environment), refresher: NoRenewal())
    }

    private struct NoRenewal: TokenRefresher {
        func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens { throw .signInExpired }
    }

    /// Only the typed site, read at every request.
    private static func transport(_ environment: ConnectorEnvironment) -> any ConnectorTransport {
        let settings = environment.trialSettings
        return environment.transport(for: descriptor) {
            let typed = settings.field(siteField, for: descriptor.id) ?? ""
            return .site(JiraAPI.host(from: typed) ?? "", under: JiraAPI.domain)
        }
    }

    // MARK: Connection

    public func status() async -> ConnectionStatus {
        if await session.needsSignIn { return .expired }
        guard let account = try? await session.account() else { return .notConnected }
        return .connected(
            ActionAccount(
                id: account, connectorID: Self.descriptor.id, appName: String(localized: Self.name), address: account))
    }

    /// Checks the typed address, email and token with `/myself`. While the app is not admitted, and with a field that
    /// cannot be right, nothing is sent. The token is then kept in one place only, the connection's Keychain item.
    public func connect() async throws(ConnectorError) -> ConnectionStatus {
        let id = Self.descriptor.id
        guard environment.network.mayConnect(id) else { throw .rejected(httpStatus: nil) }
        let settings = environment.trialSettings
        func typed(_ field: String) -> String {
            (settings.field(field, for: id) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let email = typed(Self.emailField)
        let token = typed(Self.tokenField)
        // A `:` ends the user name of a `Basic` credential.
        guard let host = JiraAPI.host(from: typed(Self.siteField)), !email.isEmpty, !email.contains(":"), !token.isEmpty
        else { throw .notConnected }
        let credential = Data("\(email):\(token)".utf8).base64EncodedString()
        let response = try await Self.transport(environment)
            .send(Self.request("GET", JiraAPI.url(host, "/rest/api/3/myself"), credential: credential, effect: .read))
        // Wrong email, token or site: "check the fields", not "the sign-in expired".
        if JiraAPI.refusedSignIn(response) || response.status == 401 || response.status == 404 { throw .notConnected }
        guard response.status == 200 else { throw JiraAPI.failure(response, write: false) }
        guard (try? JSONDecoder().decode(JiraAPI.Myself.self, from: response.body)) != nil else {
            throw .serverError(httpStatus: 200)
        }
        do {
            try await session.connect(
                StoredTokens(access: credential, refresh: Self.renewal, account: "\(email) · \(host)"))
        } catch {
            throw error.connectorError
        }
        try? settings.restore([Self.tokenField: nil], for: id)
        return await status()
    }

    /// Deletes the token from the Keychain. Jira has no call that revokes it: the user does that in their Atlassian
    /// account.
    public func disconnect() async {
        try? environment.trialSettings.restore([Self.tokenField: nil], for: Self.descriptor.id)
        do {
            try await session.disconnect()
        } catch {
            // The item stays and the row stays "Connected", so the user sees it and can try again.
        }
    }

    private static func site(of account: String) -> String? {
        account.range(of: " · ", options: .backwards).map { String(account[$0.upperBound...]) }
    }

    private func connectedAccount() async throws(ConnectorError) -> String {
        guard let account = try await session.account() else { throw .notConnected }
        return account
    }

    /// The page of the picked project, for a card that sends the user to look: `https` on the connected account's own
    /// site only. `nil` without a connection and while the pick is of another site.
    public func projectLink() async -> URL? {
        let targets = environment.trialSettings.targets(for: Self.descriptor.id)
        guard let account = try? await session.account(), let site = Self.site(of: account), targets[.site] == site,
            let project = targets[.project]
        else { return nil }
        return JiraAPI.link(site, project: project)
    }

    public func appLink() async -> URL? { await projectLink() }

    // MARK: Card

    public func targets() async throws(ConnectorError) -> [ConnectorTarget] { [.native(.task)] }

    /// The project a card shows, read each time: the picked one with its issue type and site. A card keeps none, so one
    /// drawn before the pick changed is another card (its revision) and its project is refused by the lock.
    private var pickedProject: ActionValue {
        let id = Self.descriptor.id
        let targets = environment.trialSettings.targets(for: id)
        guard let site = targets[.site], let project = targets[.project], let type = targets[.issueType] else {
            return .empty
        }
        let title = environment.trialSettings.pickedTitle(for: id) ?? project
        return .choice(ActionChoice(id: "\(site)/\(project)/\(type)", title: "\(title) · \(site)"))
    }

    /// Said at the card's empty project: only that page picks one.
    private static let pickHint = LocalizedStringResource(
        "connectors.jira.pickProject", defaultValue: "Choose a project in Settings → Trial connections.",
        comment: "Actions: at the Project field of a Jira card while none is picked")

    public func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec] {
        guard target == .native(.task) else { return [] }
        let project = pickedProject
        return [
            ActionFieldSpec(
                id: .project,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.project", defaultValue: "Project", comment: "Actions: the project of an issue"
                    )
                ),
                type: .choice, defaultValue: project, isRequired: true,
                hint: project == .empty ? Self.pickHint : nil),
            ActionFieldSpec(
                id: .title,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.title", defaultValue: "Title", comment: "Actions: the event's title")),
                type: .text, isRequired: true),
            ActionFieldSpec(
                id: .details,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.description", defaultValue: "Description",
                        comment: "Actions: the event's description")),
                type: .longText),
            // The person the meeting named goes into the description as a line: nobody is assigned.
            ActionFieldSpec(
                id: .assignee,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.jira.person", defaultValue: "Person (in the description)",
                        comment: "Actions: who the issue is about; written into its description, nobody is assigned")),
                type: .people),
            ActionFieldSpec(
                id: .due,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.due", defaultValue: "Due date",
                        comment: "Actions: the day an issue is due")),
                type: .date),
        ]
    }

    /// Only the picked project, the one Lintel can write to. Nothing is asked of Jira.
    public func choices(_ request: ActionChoiceRequest) async throws(ConnectorError) -> [ActionChoice] {
        guard request.field == .project, case .choice(let choice) = pickedProject,
            request.query.isEmpty || choice.title.localizedCaseInsensitiveContains(request.query)
        else { return [] }
        return [choice]
    }

    /// The projects the account can create in, one entry for each ordinary issue type.
    public func trialTargets() async throws(ConnectorError) -> [TrialTarget] {
        let account = try await connectedAccount()
        guard let site = Self.site(of: account) else { throw .notConnected }
        let projects = try await read(
            JiraAPI.Projects.self,
            JiraAPI.url(
                site, "/rest/api/3/project/search",
                query: [("action", "create"), ("maxResults", "\(JiraAPI.projectLimit)")]),
            as: account
        ).values
        var targets: [TrialTarget] = []
        for project in projects where JiraAPI.isProjectKey(project.key) {
            let types = try await read(
                JiraAPI.IssueTypes.self,
                JiraAPI.url(
                    site, "/rest/api/3/issue/createmeta/\(project.key)/issuetypes", query: [("maxResults", "50")]),
                as: account
            ).issueTypes
            for type in types where type.isOrdinary && JiraAPI.isNumber(type.id) {
                targets.append(
                    TrialTarget(
                        id: "\(project.key)/\(type.id)", title: "\(project.name) (\(project.key)) · \(type.name)",
                        values: [.site: site, .project: project.key, .issueType: type.id]))
            }
        }
        return targets
    }

    /// Whether the account may delete in the project, which Undo needs. An answer that cannot be read is a no.
    private func mayDelete(_ site: String, _ project: String, as account: String) async -> Bool {
        let url = JiraAPI.url(
            site, "/rest/api/3/mypermissions", query: [("projectKey", project), ("permissions", "DELETE_ISSUES")])
        let answer = try? await read(JiraAPI.Permissions.self, url, as: account)
        return answer?.permissions["DELETE_ISSUES"]?.havePermission == true
    }

    // MARK: Create and undo

    /// One click, one request that creates: it is never sent again by itself, and an answer that does not say what
    /// happened is `unknownOutcome`. The same card again first looks for the issue of that try. Jira's search can show
    /// it late, for how long is not known, so finding nothing says nothing: another one is created only when the user
    /// has looked and said it is not there (`notThereConfirmed`), and the search shows none either.
    public func execute(
        _ draft: ActionDraft, context: ActionExecutionContext
    ) async throws(ConnectorError) -> ConnectorReceipt {
        guard draft.kind == .task, draft.target == .native(.task) else { throw .unsupported }
        guard case .choice(let choice) = draft.value(.project), case .text(let target) = choice.value else {
            throw .needsField(.project)
        }
        let parts = target.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { throw .needsField(.project) }
        let title = draft.text(.title).split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { throw .needsField(.title) }
        let person = try Self.personLine(draft.value(.assignee))
        let due = try Self.day(draft.value(.due))
        // The lock first: nothing is asked or built for another site or project.
        let permit = try environment.lock.permit(
            for: Self.descriptor.id, [.site: parts[0], .project: parts[1], .issueType: parts[2]])
        guard let site = permit[.site], let project = permit[.project], let type = permit[.issueType],
            JiraAPI.isProjectKey(project), JiraAPI.isNumber(type)
        else { throw .rejected(httpStatus: nil) }
        let account = try await connectedAccount()
        guard Self.site(of: account) == site, draft.account?.address == nil || draft.account?.address == account else {
            throw .notConnected
        }
        // The card's own id, so a change to the card after a lost answer cannot make a second issue. Without one, a hash
        // of what the card holds, not of the lines built from it: those follow the app's language.
        let held =
            [account, project, type, title, draft.text(.details), due ?? ""] + Self.names(draft.value(.assignee))
        let content = Self.fingerprint(held)
        let mark = context.actionID.map { "card:\($0)" } ?? content
        // A card's entry outlives its success, in case the app loses the result: only Undo uses it up. A hash cannot
        // tell the same card from another with the same words, so it goes with the success.
        let keepsMark = context.actionID != nil
        // A ledger that cannot be read may hold the card's try: nothing is sent.
        let earlier = try environment.ledger.read(for: Self.descriptor.id).first {
            $0.details[Self.pendingDetail] == mark
        }
        let attempt = earlier?.id ?? UUID().uuidString.lowercased()
        // Anonymous callers can read some of what follows, so a token that no longer works is found out here.
        do {
            _ = try await read(JiraAPI.Myself.self, JiraAPI.url(site, "/rest/api/3/myself"), as: account)
        } catch {
            // The same card again: what became of the earlier try is still not known.
            throw earlier == nil || error == .signInExpired || error == .notConnected ? error : .unknownOutcome
        }
        if let earlier {
            // That try went where nothing may be asked now: another account or another project.
            guard earlier.account == account, earlier[.site] == site, earlier[.project] == project else {
                throw .unknownOutcome
            }
            let sent = Date(timeIntervalSince1970: earlier.details[Self.sentDetail].flatMap(Double.init) ?? 0)
            let age = environment.now().timeIntervalSince(sent)
            let titles = Set(Self.titles(of: earlier) + [title])
            if let made = try await find(attempt, titles, site, project, age: age, as: account) {
                return await receipt(
                    made, site: site, project: project, account: account, attempt: attempt, keepsMark: keepsMark,
                    isEarlierContent: earlier.details[Self.contentDetail] != content)
            }
            guard context.notThereConfirmed else { throw .unknownOutcome }
        }
        let fields = try await createFields(site, project, type, as: account)
        // A day the issue type has no field for is a line of the description, so nothing on the card is lost.
        let hasDueField = fields.contains { $0.fieldId == "duedate" }
        let dueLine = due.flatMap { hasDueField ? nil : Self.dueLine($0) }
        let description = JiraAPI.Document(
            [draft.text(.details), person, dueLine].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n"))
        try Self.check(fields, hasDescription: description != nil, hasDue: due != nil)
        let issue = JiraAPI.NewIssue(
            fields: .init(
                project: .init(key: project), issuetype: .init(id: type), summary: title, description: description,
                duedate: hasDueField ? due : nil),
            properties: [.init(key: JiraAPI.attemptProperty, value: .init(attempt: attempt))])
        guard let body = try? JSONEncoder().encode(issue) else { throw .rejected(httpStatus: nil) }
        // Written down before it is sent; what cannot be written down is not sent.
        let sent = earlier == nil || earlier?.details[Self.contentDetail] == content ? content : "mixed"
        var entry = CreatedItem(
            id: attempt, account: account, targets: [.site: site, .project: project],
            details: [
                Self.pendingDetail: mark,
                Self.sentDetail: String(environment.now().timeIntervalSince1970),
                Self.titlesDetail: Self.joined(earlier.map(Self.titles) ?? [], title),
                Self.contentDetail: sent,
            ])
        do {
            try environment.ledger.record(entry, for: Self.descriptor.id)
        } catch {
            throw .rejected(httpStatus: nil)
        }
        let url = JiraAPI.url(site, "/rest/api/3/issue")
        do throws(ConnectorError) {
            let response = try await session.send(as: account) { credential in
                Self.request("POST", url, credential: credential, body: body, effect: .write, permit: permit)
            }
            guard response.status == 201,
                let made = try? JSONDecoder().decode(JiraAPI.Issue.self, from: response.body),
                JiraAPI.isNumber(made.id), JiraAPI.isIssueKey(made.key)
            else { throw JiraAPI.failure(response, write: true) }
            // This try made it, so it holds what this try sent.
            entry.details[Self.contentDetail] = content
            try? environment.ledger.record(entry, for: Self.descriptor.id)
            return await receipt(
                made, site: site, project: project, account: account, attempt: attempt, keepsMark: keepsMark,
                isEarlierContent: false)
        } catch {
            // Surely not made: this try leaves no mark, and an earlier one that may have made it keeps its own.
            if error != .unknownOutcome {
                if let earlier {
                    try? environment.ledger.record(earlier, for: Self.descriptor.id)
                } else {
                    environment.ledger.forget(attempt, for: Self.descriptor.id)
                }
            }
            throw error
        }
    }

    /// Every title the card's tries were sent with.
    private static func titles(of item: CreatedItem) -> [String] {
        let data = Data((item.details[titlesDetail] ?? "").utf8)
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    private static func joined(_ titles: [String], _ title: String) -> String {
        let all = titles.contains(title) ? titles : titles + [title]
        return String(decoding: (try? JSONEncoder().encode(all)) ?? Data(), as: UTF8.self)
    }

    /// The issue that try made, or `nil` when the search shows none. A search that fails or is not read to its end says
    /// nothing, and neither does one that shows an issue without a try's id that may be the card's: nothing is created
    /// on either, also after the user's own look.
    private func find(
        _ attempt: String, _ titles: Set<String>, _ site: String, _ project: String, age: TimeInterval,
        as account: String
    ) async throws(ConnectorError) -> JiraAPI.Issue? {
        // An hour more than the try's age, for a clock that is off.
        let minutes = Int(max(0, age) / 60) + 60
        var page: String?
        var mayBeThere = false
        for _ in 0..<JiraAPI.searchPageLimit {
            let found: JiraAPI.Found
            do {
                found = try await read(
                    JiraAPI.Found.self, JiraAPI.search(site, project, minutes: minutes, page: page), as: account)
            } catch {
                throw .unknownOutcome
            }
            let mine = found.issues.first { $0.properties?[JiraAPI.attemptProperty]?.attempt == attempt }
            if let mine {
                guard JiraAPI.isNumber(mine.id), JiraAPI.isIssueKey(mine.key) else { throw .unknownOutcome }
                return JiraAPI.Issue(id: mine.id, key: mine.key)
            }
            guard found.warnings?.isEmpty != false else { throw .unknownOutcome }
            if found.issues.contains(where: { $0.mayBeUnmarked(of: titles) }) { mayBeThere = true }
            guard let next = found.nextPageToken else {
                guard found.isLast != false, !mayBeThere else { throw .unknownOutcome }
                return nil
            }
            page = next
        }
        throw .unknownOutcome
    }

    /// Stands for a card's content without keeping it.
    private static func fingerprint(_ parts: [String]) -> String {
        let data = (try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// What the issue type requires and Lintel cannot fill in stops the card before anything is sent, with the field's
    /// name. Jira fills in the reporter itself: the account.
    private static func check(
        _ fields: [JiraAPI.Fields.Field], hasDescription: Bool, hasDue: Bool
    ) throws(ConnectorError) {
        var filled: Set<String> = ["project", "issuetype", "summary", "reporter"]
        if hasDescription { filled.insert("description") }
        if hasDue { filled.insert("duedate") }
        let missing = fields.filter { $0.required && $0.hasDefaultValue != true && !filled.contains($0.fieldId) }
        if let other = missing.first(where: { $0.fieldId != "description" && $0.fieldId != "duedate" }) {
            throw .unsupportedField(JiraAPI.shown(other.name ?? other.fieldId))
        }
        if missing.contains(where: { $0.fieldId == "description" }) { throw .needsField(.details) }
        if !missing.isEmpty { throw .needsField(.due) }
    }

    private func createFields(
        _ site: String, _ project: String, _ type: String, as account: String
    ) async throws(ConnectorError) -> [JiraAPI.Fields.Field] {
        var fields: [JiraAPI.Fields.Field] = []
        let path = "/rest/api/3/issue/createmeta/\(project)/issuetypes/\(type)"
        for _ in 0..<JiraAPI.fieldPageLimit {
            let page = try await read(
                JiraAPI.Fields.self,
                JiraAPI.url(site, path, query: [("startAt", "\(fields.count)"), ("maxResults", "200")]),
                as: account)
            fields += page.fields
            if page.fields.isEmpty || fields.count >= page.total ?? 0 { return fields }
        }
        throw .serverError(httpStatus: 200)
    }

    private func read<Answer: Decodable>(
        _ type: Answer.Type, _ url: URL, as account: String
    ) async throws(ConnectorError) -> Answer {
        let response = try await session.send(as: account) { credential in
            Self.request("GET", url, credential: credential, effect: .read)
        }
        guard response.status == 200, !JiraAPI.refusedSignIn(response) else {
            throw JiraAPI.failure(response, write: false)
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: response.body) else {
            throw .serverError(httpStatus: 200)
        }
        return answer
    }

    /// A `remoteID` is what offers Undo, so it is given only when Lintel can delete the issue and wrote it down. It
    /// holds the site and the issue's own id beside the key the card shows: two sites can each have a `PRO-7`, and a
    /// project made again starts its keys over.
    private func receipt(
        _ issue: JiraAPI.Issue, site: String, project: String, account: String, attempt: String, keepsMark: Bool,
        isEarlierContent: Bool
    ) async -> ConnectorReceipt {
        var canUndo = false
        if removes { canUndo = await mayDelete(site, project, as: account) }
        var remoteID: String?
        if canUndo {
            let id = "\(issue.key) · \(site) #\(issue.id)"
            do {
                try environment.ledger.record(
                    CreatedItem(
                        id: id, account: account, targets: [.site: site, .project: project],
                        details: [Self.issueDetail: issue.id, Self.attemptDetail: attempt]),
                    for: Self.descriptor.id)
                remoteID = id
            } catch {
                // The issue is there and nothing says it is Lintel's, so no Undo.
            }
        }
        if !keepsMark { environment.ledger.forget(attempt, for: Self.descriptor.id) }
        return ConnectorReceipt(
            remoteID: remoteID, link: JiraAPI.link(site, issue: issue.key), completedAt: environment.now(),
            holdsEarlierContent: isEarlierContent)
    }

    private static func names(_ value: ActionValue?) -> [String] {
        guard case .people(let people) = value else { return [] }
        return people.map { $0.name.split(whereSeparator: \.isNewline).joined(separator: " ") }.filter { !$0.isEmpty }
    }

    /// Who the meeting named, as one line of the description.
    private static func personLine(_ value: ActionValue?) throws(ConnectorError) -> String? {
        switch value {
        case nil, .empty: return nil
        case .people:
            let names = Self.names(value).joined(separator: ", ")
            guard !names.isEmpty else { return nil }
            return String(
                localized: "connectors.jira.personLine", defaultValue: "Person: \(names)",
                comment: "Jira: a line added to the description of an issue; %@ is one or more names")
        default: throw .needsField(.assignee)
        }
    }

    private static func dueLine(_ day: String) -> String {
        String(
            localized: "connectors.jira.dueLine", defaultValue: "Due: \(day)",
            comment: "Jira: a line added to the description of an issue without a due date field; %@ is a date")
    }

    /// Jira's `date`: a calendar day, `2026-12-27`. A moment is the day it falls on here.
    private static func day(_ value: ActionValue?) throws(ConnectorError) -> String? {
        switch value {
        case nil, .empty: return nil
        case .date(.day(let year, let month, let day)):
            return String(format: "%04d-%02d-%02d", year, month, day)
        case .date(.dateTime(let date)):
            let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        default: throw .needsField(.due)
        }
    }

    /// Deletes nothing that anybody has worked on since Lintel made it: comments, attachments, logged work, links,
    /// subtasks and every change of a field go with a deleted issue. A read that fails, or says less than it should,
    /// deletes nothing either. The issue is read last, right before the delete.
    private func requireUntouched(_ issue: String, _ site: String, as account: String) async throws(ConnectorError) {
        let path = "/rest/api/3/issue/\(issue)"
        let work = try await read(
            JiraAPI.Worklogs.self, JiraAPI.url(site, "\(path)/worklog", query: [("maxResults", "1")]), as: account)
        let links = try await read(
            [JiraAPI.RemoteLink].self, JiraAPI.url(site, "\(path)/remotelink"), as: account)
        let fields = "created,updated,comment,attachment,subtasks,issuelinks"
        let state = try await read(
            JiraAPI.State.self, JiraAPI.url(site, path, query: [("fields", fields), ("expand", "changelog")]),
            as: account)
        guard let isTouched = state.isTouched else { throw .serverError(httpStatus: 200) }
        if isTouched || work.total > 0 || !links.isEmpty { throw .changedSince }
    }

    /// Deletes the issue (variant A), only one nobody has touched since. Only the shared Undo calls this, for an entry
    /// of Lintel's own.
    public func takeBack(_ item: CreatedItem, kind: ActionKind, permit: WritePermit) async throws(ConnectorError) {
        guard removes, kind == .task else { throw .unsupported }
        guard let issue = item.details[Self.issueDetail], JiraAPI.isNumber(issue) else { throw .notFound }
        guard let site = permit[.site], Self.site(of: item.account) == site else { throw .rejected(httpStatus: nil) }
        try await requireUntouched(issue, site, as: item.account)
        let url = JiraAPI.url(site, "/rest/api/3/issue/\(issue)")
        let response = try await session.send(as: item.account) { credential in
            Self.request("DELETE", url, credential: credential, effect: .write, permit: permit)
        }
        guard response.status == 204 else { throw JiraAPI.failure(response, write: true) }
        // The card's next approval is a new issue.
        if let attempt = item.details[Self.attemptDetail] {
            environment.ledger.forget(attempt, for: Self.descriptor.id)
        }
    }

    private static func request(
        _ method: String, _ url: URL, credential: String, body: Data? = nil, effect: ConnectorRequest.Effect,
        permit: WritePermit? = nil
    ) -> ConnectorRequest {
        var headers = ["Authorization": "Basic \(credential)", "Accept": "application/json"]
        if body != nil { headers["Content-Type"] = "application/json" }
        return ConnectorRequest(
            method: method, url: url, headers: headers, body: body, effect: effect, permit: permit)
    }
}

extension ActionFieldID {
    public static let project = ActionFieldID(rawValue: "project")
}

extension TargetKey {
    /// Jira: the id of the issue type the project's issues get.
    public static let issueType = TargetKey(rawValue: "issueType")
}
