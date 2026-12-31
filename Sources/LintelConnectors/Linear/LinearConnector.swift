import CryptoKit
import Foundation
import LintelKit

/// Creates issues in Linear over its GraphQL API (spec `2026-12-09-post-meeting-actions`, step 5.6). In a trial build,
/// and as an ordinary app once released (`LinearRelease`): writes go to the one team the user picked (`TargetLock`),
/// nobody is assigned or subscribed, and Undo cancels only an issue Lintel created, with the account it was created
/// with.
public struct LinearConnector: TrialConnector {
    static let clientIDField = "clientID"
    /// Linear accepts the redirect address only as it is on record, port included.
    static let redirectPort: UInt16 = 47_821
    /// Read, and create and update issues: the narrowest that creates an issue.
    static let scopes = ["read", "issues:create"]
    /// The issue's own id in a ledger entry, whose key is the identifier the card shows.
    static let issueDetail = "issue"
    /// In the entry of a try: what knows the card again, its own id or else a hash of what it holds. Its key is the
    /// chosen id.
    static let pendingDetail = "pending"
    /// In the entry of a made issue: the key of its try's entry, which Undo uses up.
    static let attemptDetail = "attempt"
    /// In the entry of a try: a hash of what was sent, or `mixed` when tries with other content did not answer, so which
    /// of them made the thing is not known.
    static let contentDetail = "content"
    /// Between the address and the workspace in an account's name.
    private static let accountSeparator = " · "

    private static let name: LocalizedStringResource = LocalizedStringResource(
        "connectors.linear.name", defaultValue: "Linear", comment: "Connected apps and actions: Linear")

    public static let descriptor = ConnectorDescriptor(
        id: ConnectorID(rawValue: "linear"),
        group: .workTools,
        kinds: [.task],
        layout: .native(.task),
        auth: .oauth,
        hosts: HostAllowlist(hosts: [LinearAPI.apiHost]),
        hold: .fixed(.seconds(6)),
        copy: ConnectorCopy(
            name: name,
            help: LocalizedStringResource(
                "connectors.linear.help", defaultValue: "Creates the issues you approve",
                comment: "Connected apps: what Lintel uses Linear for"),
            via: LocalizedStringResource(
                "connectors.linear.via", defaultValue: "Goes to Linear. Linear gets exactly these fields.",
                comment: "Actions: the line of a Linear issue card"),
            viaOwnTask: LocalizedStringResource(
                "connectors.linear.viaOwnTask",
                defaultValue:
                    "Goes to Linear. This is your task, so Lintel does not write you into the issue as the person.",
                comment:
                    "Action card, under the fields: a task for the user themself. Lintel makes the issue and writes no person for them."
            )))

    public static let trialFields = [
        TrialField(
            id: clientIDField,
            label: LocalizedStringResource(
                "connectors.linear.clientID", defaultValue: "Client ID",
                comment: "Trial connections: the public id of the OAuth application registered in Linear"),
            isSecret: false)
    ]

    public let environment: ConnectorEnvironment
    /// One per connector (`ConnectorTokenSession`).
    let session: ConnectorTokenSession
    private let port: UInt16?

    public init(environment: ConnectorEnvironment) {
        self.init(environment: environment, redirectPort: Self.redirectPort)
    }

    /// - Parameter redirectPort: `nil` only in a test: the system picks a free port, so no test holds the registered
    ///   one, which another test run or the app itself may be listening on.
    init(environment: ConnectorEnvironment, redirectPort: UInt16?) {
        port = redirectPort
        self.environment = environment
        let transport = environment.transport(for: Self.descriptor)
        let (offer, settings) = (environment.network.linear, environment.trialSettings)
        session = environment.trialSession(
            for: Self.descriptor, transport: transport,
            refresher: TrialTokenRefresher(transport: transport, now: environment.now) { () throws(ConnectorError) in
                guard let clientID = Self.clientID(offer, settings) else { throw .notConnected }
                return Self.profile(clientID: clientID)
            })
    }

    /// Lintel's own once Linear is released, else the one typed on the trial page; `nil` without one.
    private static func clientID(_ offer: LinearOffer, _ settings: TrialSettingsStore) -> String? {
        switch offer {
        case .typed: settings.field(clientIDField, for: descriptor.id)
        case .released(let id): id.isEmpty ? nil : id
        }
    }

    private var clientID: String? { Self.clientID(environment.network.linear, environment.trialSettings) }

    /// Whether "Connect" can do anything: Linear may be reached and there is a client id to sign in with. A typed id
    /// comes with the sign-in itself, so for it only the first counts.
    public var canConnect: Bool {
        guard environment.network.mayConnect(Self.descriptor.id) else { return false }
        if case .released = environment.network.linear { return clientID != nil }
        return true
    }

    /// The address and the workspace of an account as `status()` names it.
    public static func accountParts(_ account: String) -> (email: String, workspace: String) {
        guard let split = account.range(of: accountSeparator, options: .backwards) else { return (account, "") }
        return (String(account[..<split.lowerBound]), String(account[split.upperBound...]))
    }

    /// The team writes go to, with its name: the picked one, read each time. `nil` when none is picked, and in a trial
    /// when another than the test team is.
    public var pickedTeam: (id: String, title: String)? {
        let settings = environment.trialSettings
        guard let id = settings.targets(for: Self.descriptor.id)[.team], !id.isEmpty, mayWriteTo(id) else {
            return nil
        }
        return (id, settings.pickedTitle(for: Self.descriptor.id) ?? id)
    }

    /// Whether a trial's second lock leaves this team; every team in an ordinary build.
    private func mayWriteTo(_ team: String) -> Bool {
        guard let only = environment.network.confined[Self.descriptor.id]?[.team] else { return true }
        return only.utf8.elementsEqual(team.utf8)
    }

    // MARK: Connection

    public func status() async -> ConnectionStatus {
        // Released and without its client id: nothing is connected, whatever the Keychain holds from before.
        if case .released = environment.network.linear, clientID == nil { return .notConnected }
        if await session.needsSignIn { return .expired }
        guard let account = try? await session.account() else { return .notConnected }
        return .connected(
            ActionAccount(
                id: account, connectorID: Self.descriptor.id, appName: String(localized: Self.name), address: account))
    }

    /// Signs in. Without a client id, and while the app is not admitted, nothing is opened or sent. Cancelling the task
    /// ends the sign-in: the port is let go, and nothing is stored.
    public func connect() async throws(ConnectorError) -> ConnectionStatus {
        try await connect(again: nil)
    }

    /// `connect()`, with the page it opens to be opened again while the browser is waited for. Once Linear issued the
    /// keys of this sign-in, every way out that does not keep them asks Linear to revoke them; the keys of a connection
    /// that was there before are not touched.
    public func connect(again: SignInPage?) async throws(ConnectorError) -> ConnectionStatus {
        // Before anything listens or opens.
        guard environment.network.mayConnect(Self.descriptor.id) else { throw .rejected(httpStatus: nil) }
        guard let clientID else { throw .notConnected }
        let tokens = try await environment.signIn(for: Self.descriptor)
            .signIn(signInProfile(clientID: clientID), again: again) { unused in
                revoke(unused.refresh ?? unused.access, clientID: clientID)
            }
        var isKept = false
        defer { if !isKept { revoke(tokens.refresh ?? tokens.access, clientID: clientID) } }
        let body = try LinearAPI.body(LinearAPI.viewer, LinearAPI.NoVariables())
        let response = try await environment.transport(for: Self.descriptor)
            .send(Self.request(body, token: tokens.access, effect: .read))
        let viewer = try LinearAPI.read(LinearAPI.ViewerData.self, from: response, write: false).viewer
        // The workspace is part of the account: one address can be in several.
        let account = "\(viewer.email)\(Self.accountSeparator)\(viewer.organization.urlKey)"
        // Cancelled while Linear answered: what came is not kept.
        guard !Task.isCancelled else { throw .notConnected }
        do {
            try await session.connect(
                StoredTokens(
                    access: tokens.access, refresh: tokens.refresh, expiresAt: tokens.expiresAt,
                    scopes: tokens.scopes ?? Self.scopes, account: account))
        } catch {
            // Not `notConnected`, which says the consent was declined: Linear confirmed, the Keychain did not take it.
            throw .signInNotSaved(accountMayRemain: error == .accountLeft)
        }
        isKept = true
        return await status()
    }

    /// Asks Linear to revoke the grant (a failure is dropped), then forgets the account and the picked team and deletes
    /// the tokens from the Keychain, also when Linear could not be told. Where the Keychain refuses one of the two, the
    /// row stays connected so that Disconnect can be tried again, though Linear may have revoked the grant by then.
    /// What Lintel created stays written down.
    public func disconnect() async {
        if let tokens = await tokensToRevoke() {
            let revocation = revoke(tokens.refresh ?? tokens.access, clientID: clientID ?? "")
            // A disconnect in a cancelled task (a sign-in taken back) does not wait for Linear.
            if !Task.isCancelled { await revocation.value }
        }
        // The account and the team go first. Where the Keychain keeps them, the tokens stay too, so the row stays
        // "Connected" and the user can try again: nothing is left behind a row that says "Not connected".
        let restore: TrialSettingsRestore
        do {
            restore = try environment.trialSettings.forget(Self.descriptor.id, keeping: [Self.clientIDField])
        } catch {
            return
        }
        do {
            try await session.disconnect()
        } catch {
            // The tokens stay, so their account and team come back with them.
            try? restore()
        }
    }

    /// The newest keys of the connection, also where the Keychain cannot be read; `nil` with no item.
    private func tokensToRevoke() async -> StoredTokens? {
        let stored: StoredTokens?
        do {
            stored = try environment.tokens.load(Self.descriptor.id)
        } catch .notFound {
            return nil
        } catch {
            stored = nil
        }
        return await session.newest(of: stored)
    }

    /// Asks Linear to revoke a grant, in a task of its own: a cancelled sign-in does not stop it, and nobody has to
    /// wait for it. The request's time limit ends it, and a failure is dropped.
    @discardableResult
    private func revoke(_ token: String, clientID: String) -> Task<Void, Never> {
        let revocation = OAuthRevocation(
            profile: Self.profile(clientID: clientID), transport: environment.transport(for: Self.descriptor))
        return Task { try? await revocation.revoke(token) }
    }

    /// What this connector signs in with.
    func signInProfile(clientID: String) -> OAuthProfile {
        Self.profile(clientID: clientID, redirectPort: port)
    }

    static func profile(clientID: String, redirectPort: UInt16? = redirectPort) -> OAuthProfile {
        OAuthProfile(
            authorizationEndpoint: LinearAPI.authorize,
            authorizationHosts: HostAllowlist(hosts: [LinearAPI.webHost]),
            tokenEndpoint: LinearAPI.token, clientID: clientID, scopes: scopes, redirect: .localhost,
            authorizationParameters: ["prompt": "consent"], scopeSeparator: ",", redirectPort: redirectPort,
            revocationEndpoint: LinearAPI.revoke)
    }

    // MARK: Card

    public func targets() async throws(ConnectorError) -> [ConnectorTarget] { [.native(.task)] }

    /// The team a card shows. A card keeps none, so one drawn before the pick changed is another card (its revision)
    /// and its team is refused by the lock.
    private var teamValue: ActionValue {
        guard let team = pickedTeam else { return .empty }
        return .choice(ActionChoice(id: team.id, title: team.title))
    }

    /// Said at the card's empty team: where one is picked, which differs between a release and a trial build.
    private var pickHint: LocalizedStringResource {
        if case .released = environment.network.linear {
            return LocalizedStringResource(
                "connectors.linear.pickTeam.settings", defaultValue: "Choose a team in Settings → Meetings.",
                comment: "Actions: at the Team field of a Linear card while none is picked")
        }
        return LocalizedStringResource(
            "connectors.linear.pickTeam", defaultValue: "Choose a team in Settings → Trial connections.",
            comment: "Actions: at the Team field of a Linear card while none is picked, in a trial build")
    }

    public func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec] {
        guard target == .native(.task) else { return [] }
        let team = teamValue
        return [
            ActionFieldSpec(
                id: .team,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.team", defaultValue: "Team", comment: "Actions: the team of an issue")),
                type: .choice, defaultValue: team, isRequired: true,
                hint: team == .empty ? pickHint : nil),
            ActionFieldSpec(
                id: .priority,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.priority", defaultValue: "Priority",
                        comment: "Actions: the priority of an issue")),
                type: .choice, listedChoices: Self.priorities),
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
                        "connectors.linear.person", defaultValue: "Person (in the description)",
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

    /// Linear's own numbers; 0, "No priority", is what an issue has when none is sent.
    static var priorities: [ActionChoice] {
        [
            LocalizedStringResource(
                "connectors.linear.priority.urgent", defaultValue: "Urgent", comment: "Actions: a Linear priority"),
            LocalizedStringResource(
                "connectors.linear.priority.high", defaultValue: "High", comment: "Actions: a Linear priority"),
            LocalizedStringResource(
                "connectors.linear.priority.medium", defaultValue: "Medium", comment: "Actions: a Linear priority"),
            LocalizedStringResource(
                "connectors.linear.priority.low", defaultValue: "Low", comment: "Actions: a Linear priority"),
        ].enumerated().map { index, title in
            ActionChoice(id: "\(index + 1)", title: String(localized: title), value: .number(Decimal(index + 1)))
        }
    }

    /// The card's team picker: only the picked team, the one Lintel can write to.
    public func choices(_ request: ActionChoiceRequest) async throws(ConnectorError) -> [ActionChoice] {
        if request.field == .priority { return Self.priorities }
        guard request.field == .team else { return [] }
        let picked = environment.trialSettings.targets(for: Self.descriptor.id)[.team]
        return try await trialTargets()
            .filter { $0.id == picked }
            .filter { request.query.isEmpty || $0.title.localizedCaseInsensitiveContains(request.query) }
            .map { ActionChoice(id: $0.id, title: $0.title) }
    }

    public func trialTargets() async throws(ConnectorError) -> [TrialTarget] {
        let account = try await connectedAccount()
        let body = try LinearAPI.body(LinearAPI.teams, LinearAPI.NoVariables())
        let response = try await session.send(as: account) { token in
            Self.request(body, token: token, effect: .read)
        }
        // A trial lists the one team it can write to.
        return try LinearAPI.read(LinearAPI.TeamsData.self, from: response, write: false).teams.nodes
            .filter { mayWriteTo($0.id) }
            .map { TrialTarget(id: $0.id, title: "\($0.name) (\($0.key))", values: [.team: $0.id]) }
    }

    // MARK: Create and undo

    public func execute(
        _ draft: ActionDraft, context: ActionExecutionContext
    ) async throws(ConnectorError) -> ConnectorReceipt {
        guard draft.kind == .task, draft.target == .native(.task) else { throw .unsupported }
        guard case .choice(let team) = draft.value(.team), case .text(let teamID) = team.value else {
            throw .needsField(.team)
        }
        let title = draft.text(.title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw .needsField(.title) }
        var description = draft.text(.details)
        if LinearAPI.mentionsSomeone(title) { throw .needsField(.title) }
        if LinearAPI.mentionsSomeone(description) { throw .needsField(.details) }
        if let person = try Self.personLine(draft.value(.assignee)) {
            description = description.isEmpty ? person : "\(description)\n\n\(person)"
        }
        let due = try Self.day(draft.value(.due))
        let priority = try Self.priority(draft.value(.priority))
        // The lock first: nothing is built for another team.
        let permit = try environment.lock.permit(for: Self.descriptor.id, [.team: teamID])
        guard let teamID = permit[.team] else { throw .rejected(httpStatus: nil) }
        // The connected account. A card that names one is sent by that one or by none; a task card names none yet, and
        // the team lock holds then: another workspace has no such team.
        let account = try await connectedAccount()
        guard draft.account?.address == nil || draft.account?.address == account else { throw .notConnected }
        // The same card again after a lost answer keeps the issue's id, so it cannot become a second issue. The card is
        // known by its own id, so a change to it does not start another one; without an id, by what it holds.
        let content = Self.fingerprint(
            [account, teamID, title, description, priority.map(String.init) ?? "", due ?? ""])
        let mark = context.actionID.map { "card:\($0)" } ?? content
        // A card's entry outlives its success, in case the app loses the result: only Undo uses it up.
        let keepsMark = context.actionID != nil
        // A ledger that cannot be read may hold the card's try: nothing is sent.
        let earlier = try environment.ledger.read(for: Self.descriptor.id).first {
            $0.details[Self.pendingDetail] == mark
        }
        let issueID = earlier?.id ?? UUID().uuidString.lowercased()
        if let earlier {
            // Another workspace would not know the id and would take it again.
            guard earlier.account == account else { throw .unknownOutcome }
            // Only Linear's word that there is none lets the card be sent again.
            switch await lookUp(issueID, in: [earlier[.team] ?? teamID], as: account) {
            case .own(let issue):
                return receipt(
                    issue, account: account, pending: issueID, keepsMark: keepsMark,
                    isEarlierContent: earlier.details[Self.contentDetail] != content)
            case .absent: break
            case .foreign: throw .unknownOutcome
            case .unread(let error):
                // What the user can act on is said; the rest only says that it is not known.
                throw [.offline, .signInExpired, .notConnected].contains(error) ? error : .unknownOutcome
            }
        }
        let body = try LinearAPI.body(
            LinearAPI.issueCreate,
            [
                "input": LinearAPI.IssueInput(
                    id: issueID, teamId: teamID, title: title, description: description.isEmpty ? nil : description,
                    priority: priority, dueDate: due)
            ])
        // Written down before it is sent; what cannot be written down is not sent.
        let sent = earlier == nil || earlier?.details[Self.contentDetail] == content ? content : "mixed"
        var entry = CreatedItem(
            id: issueID, account: account, targets: [.team: teamID],
            details: [Self.pendingDetail: mark, Self.contentDetail: sent])
        do {
            try environment.ledger.record(entry, for: Self.descriptor.id)
        } catch {
            throw .rejected(httpStatus: nil)
        }
        let check = { @Sendable () async throws(ConnectorError) in
            try await requireTeam(teamID, as: account)
            try requireEntry(issueID)
        }
        do throws(ConnectorError) {
            // Asked right before the request leaves, with the token it leaves with.
            let response = try await session.send(as: account) { token in
                Self.request(body, token: token, effect: .write, permit: permit)
            } checking: {
                () async throws(ConnectorError) in
                try await check()
            }
            let payload = try LinearAPI.read(LinearAPI.CreateData.self, from: response, write: true).issueCreate
            // Neither the answer of a create that worked nor one that surely made nothing.
            guard payload.success else { throw .unknownOutcome }
            // Said to be done, without the issue: it may be there.
            guard let issue = payload.issue else { throw .unknownOutcome }
            // Another id or team than what was sent does not say what was made.
            guard Self.isOwn(issue, id: issueID, teams: [teamID]) else { throw .unknownOutcome }
            // This try made it, so it holds what this try sent.
            entry.details[Self.contentDetail] = content
            try? environment.ledger.record(entry, for: Self.descriptor.id)
            return receipt(issue, account: account, pending: issueID, keepsMark: keepsMark, isEarlierContent: false)
        } catch {
            // Asked, never sent again.
            if error == .unknownOutcome || earlier != nil {
                switch await lookUp(issueID, in: [teamID, earlier?[.team]].compactMap(\.self), as: account) {
                case .own(let issue):
                    return receipt(
                        issue, account: account, pending: issueID, keepsMark: keepsMark,
                        isEarlierContent: sent != content)
                case .foreign: throw .unknownOutcome
                case .absent, .unread: break
                }
            }
            // Surely not made: this try leaves no trace, and an earlier one that may have made it keeps its own.
            if error != .unknownOutcome {
                if let earlier {
                    try? environment.ledger.record(earlier, for: Self.descriptor.id)
                } else {
                    environment.ledger.forget(issueID, for: Self.descriptor.id)
                }
            }
            throw error
        }
    }

    /// What Linear shows under the id Lintel chose for an issue.
    private enum Lookup {
        /// The issue, with that id and in a team it was sent to.
        case own(LinearAPI.Issue)
        /// Linear says it has none.
        case absent
        /// One with another id or in another team: what was made is not known.
        case foreign
        /// Linear could not be asked, or the answer does not say.
        case unread(ConnectorError)
    }

    private func lookUp(_ id: String, in teams: [String], as account: String) async -> Lookup {
        do throws(ConnectorError) {
            let body = try LinearAPI.body(LinearAPI.issue, ["id": id])
            let response = try await session.send(as: account) { token in
                Self.request(body, token: token, effect: .read)
            }
            if LinearAPI.saysThereIsNone(response) { return .absent }
            let data = try LinearAPI.read(LinearAPI.IssueData.self, from: response, write: false)
            guard let issue = data.issue else { return .unread(.serverError(httpStatus: response.status)) }
            return Self.isOwn(issue, id: id, teams: teams) ? .own(issue) : .foreign
        } catch {
            return .unread(error)
        }
    }

    /// An issue is taken only with the id that was sent and in a team it was sent to.
    private static func isOwn(_ issue: LinearAPI.Issue, id: String, teams: [String]) -> Bool {
        isSame(issue.id, id) && teams.contains { isSame(issue.team.id, $0) }
    }

    /// Byte for byte, as `TargetLock` reads ids.
    private static func isSame(_ value: String, _ other: String) -> Bool {
        value.utf8.elementsEqual(other.utf8)
    }

    /// Asked right before a create leaves: Linear has to show the team it goes to.
    private func requireTeam(_ team: String, as account: String) async throws(ConnectorError) {
        let body = try LinearAPI.body(LinearAPI.team, ["id": team])
        let response = try await session.send(as: account) { token in
            Self.request(body, token: token, effect: .read)
        }
        let shown = try LinearAPI.read(LinearAPI.TeamData.self, from: response, write: false).team
        guard let shown, Self.isSame(shown.id, team) else { throw .rejected(httpStatus: nil) }
    }

    /// Asked right before a write leaves: its entry has to be readable. The lock asks the pick and the session the
    /// account as the request leaves.
    private func requireEntry(_ id: String) throws(ConnectorError) {
        guard environment.ledger.find(id, for: Self.descriptor.id) != nil else { throw .rejected(httpStatus: nil) }
    }

    /// The entry of what was made, under the identifier the card shows. The try's entry goes, unless a card's id knows
    /// it.
    private func receipt(
        _ issue: LinearAPI.Issue, account: String, pending: String, keepsMark: Bool, isEarlierContent: Bool
    ) -> ConnectorReceipt {
        // The issue's team, which `isOwn` has checked: Undo looks for the canceled state there.
        let made = CreatedItem(
            id: issue.identifier, account: account, targets: [.team: issue.team.id],
            details: [Self.issueDetail: issue.id, Self.attemptDetail: pending])
        do {
            try environment.ledger.record(made, for: Self.descriptor.id)
            if !keepsMark { environment.ledger.forget(pending, for: Self.descriptor.id) }
        } catch {
            // The pending entry stays: the issue is there, and Lintel cannot undo it.
        }
        return ConnectorReceipt(
            remoteID: issue.identifier, link: LinearAPI.link(issue.url), completedAt: environment.now(),
            holdsEarlierContent: isEarlierContent)
    }

    /// Stands for a card's content without keeping it.
    private static func fingerprint(_ parts: [String]) -> String {
        let data = (try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func priority(_ value: ActionValue?) throws(ConnectorError) -> Int? {
        switch value {
        case nil, .empty: return nil
        case .choice(let choice):
            guard case .number(let number) = choice.value,
                let priority = (0...4).first(where: { Decimal($0) == number })
            else { throw .needsField(.priority) }
            return priority
        default: throw .needsField(.priority)
        }
    }

    /// Who the meeting named, as one line of the description.
    private static func personLine(_ value: ActionValue?) throws(ConnectorError) -> String? {
        switch value {
        case nil, .empty: return nil
        case .people(let people):
            let names = people.map { $0.name.split(whereSeparator: \.isNewline).joined(separator: " ") }
                .filter { !$0.isEmpty }.joined(separator: ", ")
            guard !LinearAPI.mentionsSomeone(names) else { throw .needsField(.assignee) }
            guard !names.isEmpty else { return nil }
            return String(
                localized: "connectors.linear.personLine", defaultValue: "Person: \(names)",
                comment: "Linear: a line added to the description of an issue; %@ is one or more names")
        default: throw .needsField(.assignee)
        }
    }

    /// Linear's `TimelessDate`: a calendar day, `2026-12-27`. A moment is the day it falls on here.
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

    /// Cancels nothing that anybody has worked on since Lintel made it: a comment, an attachment, a sub-issue, a
    /// relation, a change of a field or a move to another team. A read that fails, says less than it should or shows
    /// another issue cancels nothing either.
    private func requireUntouched(
        _ issueID: String, team: String, as account: String
    ) async throws(ConnectorError) {
        let body = try LinearAPI.body(LinearAPI.issueChanges, ["id": issueID])
        let response = try await session.send(as: account) { token in
            Self.request(body, token: token, effect: .read)
        }
        let data = try LinearAPI.read(LinearAPI.ChangesData.self, from: response, write: false)
        guard let issue = data.issue else { throw .notFound }
        guard Self.isSame(issue.id, issueID) else { throw .serverError(httpStatus: response.status) }
        guard Self.isSame(issue.team.id, team) else { throw .changedSince }
        guard let isTouched = issue.isTouched else { throw .serverError(httpStatus: response.status) }
        if isTouched { throw .changedSince }
    }

    /// Moves the issue to the team's canceled state, only one nobody has touched since.
    public func takeBack(_ item: CreatedItem, kind: ActionKind, permit: WritePermit) async throws(ConnectorError) {
        guard kind == .task else { throw .unsupported }
        guard let issueID = item.details[Self.issueDetail] else { throw .notFound }
        guard let teamID = permit[.team] else { throw .rejected(httpStatus: nil) }
        let lookup = try LinearAPI.body(LinearAPI.canceledStates, ["teamId": teamID])
        let states = try await session.send(as: item.account) { token in
            Self.request(lookup, token: token, effect: .read)
        }
        let canceled = try LinearAPI.read(LinearAPI.StatesData.self, from: states, write: false).workflowStates
        guard let state = canceled.nodes.min(by: { $0.position < $1.position }) else { throw .unsupported }
        let check = { @Sendable () async throws(ConnectorError) in
            try await requireUntouched(issueID, team: teamID, as: item.account)
            try requireEntry(item.id)
        }
        let body = try LinearAPI.body(
            LinearAPI.issueCancel, CancelVariables(id: issueID, input: LinearAPI.StateInput(stateId: state.id)))
        // Read last, right before the change, and again when the token changed meanwhile: the change goes only over an
        // issue that was read with the token it goes with.
        let response = try await session.send(as: item.account) { token in
            Self.request(body, token: token, effect: .write, permit: permit)
        } checking: {
            () async throws(ConnectorError) in
            try await check()
        }
        let update = try LinearAPI.read(LinearAPI.UpdateData.self, from: response, write: true).issueUpdate
        guard update.success else { throw .unknownOutcome }
        // The card's next approval is a new issue.
        if let attempt = item.details[Self.attemptDetail] {
            environment.ledger.forget(attempt, for: Self.descriptor.id)
        }
    }

    private struct CancelVariables: Encodable {
        let id: String
        let input: LinearAPI.StateInput
    }

    private func connectedAccount() async throws(ConnectorError) -> String {
        guard let account = try await session.account() else { throw .notConnected }
        return account
    }

    private static func request(
        _ body: Data, token: String, effect: ConnectorRequest.Effect, permit: WritePermit? = nil
    ) -> ConnectorRequest {
        ConnectorRequest(
            method: "POST", url: LinearAPI.graphql,
            headers: ["Authorization": "Bearer \(token)", "Content-Type": "application/json"], body: body,
            effect: effect, permit: permit, exemption: permit == nil ? .graphQLQuery : nil)
    }
}

extension ActionFieldID {
    public static let team = ActionFieldID(rawValue: "team")
    public static let priority = ActionFieldID(rawValue: "priority")
    public static let assignee = ActionFieldID(rawValue: "assignee")
    public static let due = ActionFieldID(rawValue: "due")
}
