import CryptoKit
import Foundation
import LintelKit

/// Sends mail through Gmail and adds events to the primary calendar of one Google account (spec
/// `2026-12-09-post-meeting-actions`, step 4.2). Trial only: a mail and an invitation go only to the picked address,
/// which is the account's own, and events only to the picked calendar (`TargetLock`). Nothing is read from the mail,
/// nothing is sent twice by itself, and Undo deletes only an event without guests that Lintel added.
public struct GoogleConnector: TrialConnector {
    static let clientIDField = "clientID"
    static let clientSecretField = "clientSecret"
    /// Not typed: Google's own key of the account, kept beside what was typed and gone at Disconnect.
    static let subjectKey = "subject"
    static let primaryCalendar = "primary"
    /// The one place that turns the Undo of an event off (owner question 82).
    static let undoDeletesEvents = true
    /// In the ledger entry of an event that was sent and not yet seen: a hash of the card.
    static let pendingDetail = "pending"
    /// How many guests the event was added with: only one without any is ever deleted.
    static let guestsDetail = "guests"
    /// In the entry of a try: a hash of what was sent, or `mixed` when tries with other content did not answer, so which
    /// of them made the thing is not known.
    static let contentDetail = "content"
    /// In an event's entry: a hash of the words and times each try sent, comma-separated. Undo deletes only an event
    /// that still reads as one of them.
    static let madeDetail = "made"
    static let scopes = [GoogleAPI.gmailScope, GoogleAPI.calendarScope] + GoogleAPI.identityScopes

    private static let name = LocalizedStringResource(
        "connectors.google.name", defaultValue: "Google", comment: "Connected apps and actions: Google")

    public static let descriptor = ConnectorDescriptor(
        id: ConnectorID(rawValue: "google"),
        group: .mailAndCalendar,
        kinds: [.mail, .event],
        layout: .native(.mail),
        auth: .oauth,
        hosts: HostAllowlist(hosts: GoogleAPI.callHosts),
        // One hold for both kinds: the mail's ten seconds. The spec gives an event six.
        hold: .fixed(.seconds(10)),
        copy: ConnectorCopy(
            name: name,
            help: LocalizedStringResource(
                "connectors.google.help", defaultValue: "Sends the mail and adds the events you approve",
                comment: "Connected apps: what Lintel uses Google for"),
            via: LocalizedStringResource(
                "connectors.google.via", defaultValue: "Goes to Google. Google gets exactly these fields.",
                comment: "Actions: the line of a Gmail or Google Calendar card")))

    public static let trialFields = [
        TrialField(
            id: clientIDField,
            label: LocalizedStringResource(
                "connectors.google.clientID", defaultValue: "Client ID",
                comment: "Trial connections: the id of the OAuth client created in Google Cloud"),
            isSecret: false),
        TrialField(
            id: clientSecretField,
            label: LocalizedStringResource(
                "connectors.google.clientSecret", defaultValue: "Client secret",
                comment: "Trial connections: the secret of the OAuth client created in Google Cloud"),
            isSecret: true),
    ]

    public let environment: ConnectorEnvironment
    /// One per connector (`ConnectorTokenSession`).
    private let session: ConnectorTokenSession

    public init(environment: ConnectorEnvironment) {
        self.environment = environment
        let transport = environment.transport(for: Self.descriptor)
        session = environment.trialSession(
            for: Self.descriptor, transport: transport,
            refresher: Refresher(settings: environment.trialSettings, transport: transport, now: environment.now))
    }

    static func profile(clientID: String) -> OAuthProfile {
        OAuthProfile(
            authorizationEndpoint: GoogleAPI.authorize,
            authorizationHosts: HostAllowlist(hosts: [GoogleAPI.signInHost]),
            tokenEndpoint: GoogleAPI.token, clientID: clientID, scopes: scopes,
            // The consent screen each time, so a permission left out before is asked again.
            authorizationParameters: ["access_type": "offline", "prompt": "consent"],
            revocationEndpoint: GoogleAPI.revoke)
    }

    /// Google asks for the secret at a refresh too; both are read as they are typed now.
    private struct Refresher: TokenRefresher {
        let settings: TrialSettingsStore
        let transport: any ConnectorTransport
        let now: @Sendable () -> Date

        func refresh(_ refreshToken: String) async throws(ConnectorError) -> OAuthTokens {
            let id = GoogleConnector.descriptor.id
            guard let clientID = settings.field(clientIDField, for: id),
                let secret = OAuthClientSecret(settings.field(clientSecretField, for: id) ?? "")
            else { throw .notConnected }
            return try await OAuthTokenRefresher(
                profile: profile(clientID: clientID), secret: secret, transport: transport, now: now
            ).refresh(refreshToken)
        }
    }

    // MARK: Connection

    public func status() async -> ConnectionStatus {
        if await session.needsSignIn { return .expired }
        guard let account = try? await session.account() else { return .notConnected }
        let key = environment.trialSettings.field(Self.subjectKey, for: Self.descriptor.id) ?? account
        return .connected(
            ActionAccount(
                id: key, connectorID: Self.descriptor.id, appName: String(localized: Self.name), address: account))
    }

    /// Signs in with the typed client id and secret. Without either, and while the app is not admitted, nothing is
    /// opened or sent. A sign-in that gave only some of the permissions is given back and does not connect.
    public func connect() async throws(ConnectorError) -> ConnectionStatus {
        let id = Self.descriptor.id
        // Before anything listens or opens.
        guard environment.network.mayConnect(id) else { throw .rejected(httpStatus: nil) }
        guard let clientID = environment.trialSettings.field(Self.clientIDField, for: id) else {
            throw .needsField(.googleClientID)
        }
        guard let secret = OAuthClientSecret(environment.trialSettings.field(Self.clientSecretField, for: id) ?? "")
        else { throw .needsField(.googleClientSecret) }
        let tokens = try await environment.signIn(for: Self.descriptor)
            .signIn(Self.profile(clientID: clientID), secret: secret)
        if let missing = Self.missingPermission(in: tokens.scopes) {
            try? await revocation(clientID: clientID).revoke(tokens.refresh ?? tokens.access)
            throw .needsField(missing)
        }
        let user = try await user(token: tokens.access)
        do {
            try await session.connect(
                StoredTokens(
                    access: tokens.access, refresh: tokens.refresh, expiresAt: tokens.expiresAt,
                    scopes: tokens.scopes ?? Self.scopes, account: user.email))
        } catch {
            throw error.connectorError
        }
        // The one target there is, so it is picked. A pick that cannot be written leaves every write refused.
        try? environment.trialSettings.save(fields: [Self.subjectKey: user.sub], for: id)
        try? environment.trialSettings.pick(
            Self.targets(of: user.email), title: Self.targetTitle(user.email), for: id)
        return await status()
    }

    /// The permission the user left unticked. A server that names none granted what was asked (RFC 6749, 5.1).
    static func missingPermission(in granted: [String]?) -> ActionFieldID? {
        guard let granted else { return nil }
        switch (granted.contains(GoogleAPI.gmailScope), granted.contains(GoogleAPI.calendarScope)) {
        case (true, true): return nil
        case (false, true): return .googleSending
        case (true, false): return .googleEvents
        case (false, false): return .googlePermissions
        }
    }

    public static func trialSentence(for error: ConnectorError) -> LocalizedStringResource? {
        switch error {
        case .needsField(.googleClientID):
            LocalizedStringResource(
                "connectors.google.problem.clientID", defaultValue: "Enter the client ID from Google Cloud.",
                comment: "Trial connections: Google, the client ID is empty")
        case .needsField(.googleClientSecret):
            LocalizedStringResource(
                "connectors.google.problem.clientSecret", defaultValue: "Enter the client secret from Google Cloud.",
                comment: "Trial connections: Google, the client secret is empty")
        case .needsField(.googleSending):
            LocalizedStringResource(
                "connectors.google.problem.sending",
                defaultValue: "Google did not allow sending mail. Connect again and tick both boxes.",
                comment: "Trial connections: Google, the permission to send mail was not given")
        case .needsField(.googleEvents):
            LocalizedStringResource(
                "connectors.google.problem.events",
                defaultValue: "Google did not allow calendar events. Connect again and tick both boxes.",
                comment: "Trial connections: Google, the permission for calendar events was not given")
        case .needsField(.googlePermissions):
            LocalizedStringResource(
                "connectors.google.problem.permissions",
                defaultValue: "Google allowed neither mail nor calendar events. Connect again and tick both boxes.",
                comment: "Trial connections: Google, neither permission was given")
        default: nil
        }
    }

    private func user(token: String) async throws(ConnectorError) -> GoogleAPI.User {
        let response = try await environment.transport(for: Self.descriptor)
            .send(Self.request("GET", GoogleAPI.userInfo, token: token, effect: .read))
        let user = try GoogleAPI.read(GoogleAPI.User.self, from: response, write: false)
        guard !user.sub.isEmpty, user.email.contains("@") else { throw .serverError(httpStatus: response.status) }
        return user
    }

    /// Asks Google to revoke the grant (a failure is dropped), then deletes the tokens from the Keychain, also when
    /// Google could not be told.
    public func disconnect() async {
        if let stored = try? environment.tokens.load(Self.descriptor.id) {
            let clientID = environment.trialSettings.field(Self.clientIDField, for: Self.descriptor.id) ?? ""
            try? await revocation(clientID: clientID).revoke(stored.refresh ?? stored.access)
        }
        do {
            try await session.disconnect()
        } catch {
            // The item stays and the row stays "Connected", so the user sees it and can try again.
        }
    }

    private func revocation(clientID: String) -> OAuthRevocation {
        OAuthRevocation(
            profile: Self.profile(clientID: clientID), transport: environment.transport(for: Self.descriptor))
    }

    // MARK: Targets and card

    /// What a new card may be: only what the account gave the permission for, and nothing while nothing is picked.
    public func targets() async throws(ConnectorError) -> [ConnectorTarget] {
        let id = Self.descriptor.id
        guard environment.trialSettings.targets(for: id)[.recipient] != nil,
            let granted = try? environment.tokens.load(id).scopes
        else { return [] }
        var result: [ConnectorTarget] = []
        if granted.contains(GoogleAPI.gmailScope) { result.append(.native(.mail)) }
        if granted.contains(GoogleAPI.calendarScope) { result.append(.native(.event)) }
        return result
    }

    private static func targets(of account: String) -> [TargetKey: String] {
        [.recipient: account, .calendar: primaryCalendar]
    }

    private static func targetTitle(_ account: String) -> String {
        String(
            localized: "connectors.google.target", defaultValue: "\(account), main calendar",
            comment: "Trial connections: the one target of Google; %@ is the account's address")
    }

    public func trialTargets() async throws(ConnectorError) -> [TrialTarget] {
        let account = try await connectedAccount()
        return [TrialTarget(id: account, title: Self.targetTitle(account), values: Self.targets(of: account))]
    }

    /// The calendar a card shows: the picked one, under the account it belongs to, so a card drawn before the account
    /// changed is another card (its revision) and is refused.
    private var pickedCalendar: ActionValue {
        let settings = environment.trialSettings
        let picked = settings.targets(for: Self.descriptor.id)
        guard let account = picked[.recipient], let calendar = picked[.calendar] else { return .empty }
        return .choice(
            ActionChoice(
                id: account, title: settings.pickedTitle(for: Self.descriptor.id) ?? account, value: .text(calendar)))
    }

    /// Said at the field before the click: the trial refuses every other address.
    private static let ownAddressHint = LocalizedStringResource(
        "connectors.google.ownAddress", defaultValue: "In this trial Lintel sends only to your own address",
        comment: "Actions: under the To and Guests fields of a Google card")

    public func fieldSpecs(for target: ConnectorTarget) -> [ActionFieldSpec] {
        switch target {
        case .native(.mail): mailFields
        case .native(.event): eventFields
        default: []
        }
    }

    private var mailFields: [ActionFieldSpec] {
        [
            ActionFieldSpec(
                id: .to,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.to", defaultValue: "To", comment: "Actions: who gets the email")),
                type: .people, isRequired: true, hint: Self.ownAddressHint),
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

    private var eventFields: [ActionFieldSpec] {
        [
            ActionFieldSpec(
                id: .title,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.title", defaultValue: "Title", comment: "Actions: the event's title")),
                type: .text),
            ActionFieldSpec(
                id: .when,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.when", defaultValue: "When", comment: "Actions: the event's day and time")),
                type: .timeRange, isRequired: true),
            ActionFieldSpec(
                id: .guests,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.guests", defaultValue: "Guests", comment: "Actions: who is invited")),
                type: .people, hint: Self.ownAddressHint),
            ActionFieldSpec(
                id: .details,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.description", defaultValue: "Description",
                        comment: "Actions: the event's description")),
                type: .longText),
            ActionFieldSpec(
                id: .calendar,
                label: .localized(
                    LocalizedStringResource(
                        "connectors.field.calendar", defaultValue: "Calendar",
                        comment: "Actions: the calendar the event goes to")),
                type: .choice, defaultValue: pickedCalendar, isRequired: true, isEditable: false),
        ]
    }

    public func choices(_ request: ActionChoiceRequest) async throws(ConnectorError) -> [ActionChoice] {
        guard request.field == .calendar, case .choice(let calendar) = pickedCalendar else { return [] }
        return [calendar]
    }

    // MARK: Sending

    public func execute(
        _ draft: ActionDraft, context: ActionExecutionContext
    ) async throws(ConnectorError) -> ConnectorReceipt {
        switch (draft.kind, draft.target) {
        case (.mail, .native(.mail)): try await sendMail(draft)
        case (.event, .native(.event)): try await addEvent(draft, card: context.actionID)
        default: throw .unsupported
        }
    }

    /// Every person of a field with their address. One without it is asked for: nobody is left out without a word.
    private static func addresses(_ id: ActionFieldID, of draft: ActionDraft) throws(ConnectorError) -> [String] {
        let addresses = try draft.addresses(id)
        guard addresses.count == draft.people(id).count else { throw .needsField(id) }
        return addresses
    }

    /// One request per click. Gmail has no key that would make a second one harmless, so after an answer that does not
    /// say, nothing is sent again.
    private func sendMail(_ draft: ActionDraft) async throws(ConnectorError) -> ConnectorReceipt {
        let to = try Self.addresses(.to, of: draft)
        let cc = try Self.addresses(.cc, of: draft)
        guard let first = to.first else { throw .needsField(.to) }
        // The lock first: every address of To and Cc, before anything is built.
        let permit = try environment.lock.permit(
            for: Self.descriptor.id, [.recipient: first], others: [.recipient: Array(to.dropFirst()) + cc])
        let account = try await connectedAccount()
        guard draft.account?.address == nil || draft.account?.address == account else { throw .notConnected }
        // The addresses of the message are the permit's, not the card's, and in the trial that is the account's own.
        guard let allowed = permit[.recipient], allowed == account else { throw .rejected(httpStatus: nil) }
        let message = GoogleMessage.make(
            from: allowed, to: to.map { _ in allowed }, cc: cc.map { _ in allowed }, subject: draft.text(.subject),
            body: draft.text(.body))
        let body = try GoogleAPI.body(GoogleAPI.SendBody(raw: message.base64URL))
        let response = try await session.send(as: account) { token in
            Self.request("POST", GoogleAPI.send, token: token, body: body, effect: .write, permit: permit)
        }
        let sent = try GoogleAPI.read(GoogleAPI.Sent.self, from: response, write: true)
        // No id on the receipt: it names nothing the user knows, and there is nothing to undo.
        return ConnectorReceipt(
            link: GoogleAPI.mailLink(sent.id, account: account), completedAt: environment.now())
    }

    private func addEvent(
        _ draft: ActionDraft, card: String?
    ) async throws(ConnectorError) -> ConnectorReceipt {
        guard case .timeRange(let range) = draft.value(.when), range.start < range.end else {
            throw .needsField(.when)
        }
        let guests = try Self.addresses(.guests, of: draft)
        guard case .choice(let shown) = draft.value(.calendar), case .text(let calendar) = shown.value else {
            throw .needsField(.calendar)
        }
        // The lock first: the calendar and every guest, before anything is built.
        var required: [TargetKey: String?] = [.calendar: calendar]
        if let first = guests.first { required[.recipient] = first }
        let permit = try environment.lock.permit(
            for: Self.descriptor.id, required, others: [.recipient: Array(guests.dropFirst())])
        let account = try await connectedAccount()
        // The account the card showed, and no other.
        guard shown.id == account else { throw .notConnected }
        // The calendar and the guests of the request are the permit's, not the card's.
        let allowed = permit[.recipient]
        guard let calendar = permit[.calendar], allowed == nil || allowed == account else {
            throw .rejected(httpStatus: nil)
        }
        let invited = guests.compactMap { _ in allowed }

        let title = draft.text(.title)
        let details = draft.text(.details)
        let zone = TimeZone.current
        let start = GoogleAPI.moment(range.start, in: zone)
        let end = GoogleAPI.moment(range.end, in: zone)
        // The same card again after a lost answer keeps the event's id, so it cannot become a second event. It is known
        // by its own id, whatever it says now; without one, by what it holds.
        let content = Self.fingerprint(
            [account, calendar, title, details, start.dateTime, end.dateTime] + invited)
        let mark = card.map { "card:\($0)" } ?? content
        // A card's entry outlives its success, in case the app loses the result: only Undo uses it up. A hash cannot
        // tell the same card from another with the same words, so it goes with the success.
        let kept = card == nil ? nil : mark
        // A ledger that cannot be read may hold the card's try: nothing is sent.
        var earlier = try environment.ledger.read(for: Self.descriptor.id).first {
            $0.details[Self.pendingDetail] == mark
        }
        if let pending = earlier {
            // That try went into another account's calendar, which says nothing to this one.
            guard pending.account == account else { throw .unknownOutcome }
            do throws(ConnectorError) {
                let found = try await event(pending.id, in: calendar, as: account)
                if found.status != "cancelled" {
                    return receipt(
                        found, id: pending.id, mark: kept, in: calendar, account: account,
                        guests: found.attendees?.count ?? 0, holding: pending.details[Self.contentDetail],
                        card: content, sent: pending.details[Self.madeDetail])
                }
                // Made, and deleted since: its id is spent.
                environment.ledger.forget(pending.id, for: Self.descriptor.id)
                earlier = nil
            } catch {
                // Only "not there" allows another try; without an answer nothing is sent.
                guard error == .notFound else { throw error }
            }
        }
        let eventID = earlier?.id ?? UUID().uuidString.lowercased().replacing("-", with: "")
        let body = try GoogleAPI.body(
            GoogleAPI.EventBody(
                id: eventID, summary: title, description: details.isEmpty ? nil : GoogleAPI.description(details),
                start: start, end: end,
                attendees: invited.isEmpty ? nil : invited.map { GoogleAPI.Attendee(email: $0) }))
        // Written down before it is sent; what cannot be written down is not sent.
        let sent = earlier == nil || earlier?.details[Self.contentDetail] == content ? content : "mixed"
        let now = Self.words(
            title: title, description: details.isEmpty ? "" : GoogleAPI.description(details), start: start.dateTime,
            end: end.dateTime)
        var tries = earlier?.details[Self.madeDetail]?.split(separator: ",").map(String.init) ?? []
        if let now, !tries.contains(now) { tries.append(now) }
        let made = tries.joined(separator: ",")
        do {
            try environment.ledger.record(
                CreatedItem(
                    id: eventID, account: account, targets: [.calendar: calendar],
                    details: [Self.pendingDetail: mark, Self.contentDetail: sent, Self.madeDetail: made]),
                for: Self.descriptor.id)
        } catch {
            throw .rejected(httpStatus: nil)
        }
        let url = GoogleAPI.insert(into: calendar, notifying: !invited.isEmpty)
        do throws(ConnectorError) {
            let response = try await session.send(as: account) { token in
                Self.request("POST", url, token: token, body: body, effect: .write, permit: permit)
            }
            let answer = try GoogleAPI.read(GoogleAPI.Event.self, from: response, write: true)
            // This try made it, so it holds what this try sent.
            return receipt(
                answer, id: eventID, mark: kept, in: calendar, account: account, guests: invited.count,
                holding: content, card: content, sent: now)
        } catch {
            // Asked, never sent again. A 409, the id is taken, is such an answer too: the event is there already.
            if error == .unknownOutcome, let found = try? await event(eventID, in: calendar, as: account),
                found.status != "cancelled"
            {
                return receipt(
                    found, id: eventID, mark: kept, in: calendar, account: account, guests: invited.count,
                    holding: sent, card: content, sent: made)
            }
            // Surely not made: this try leaves no trace, and an earlier one that may have made it keeps its own.
            if error != .unknownOutcome {
                if let earlier {
                    try? environment.ledger.record(earlier, for: Self.descriptor.id)
                } else {
                    environment.ledger.forget(eventID, for: Self.descriptor.id)
                }
            }
            throw error
        }
    }

    private func event(
        _ id: String, in calendar: String, as account: String
    ) async throws(ConnectorError) -> GoogleAPI.Event {
        let response = try await session.send(as: account) { token in
            Self.request("GET", GoogleAPI.event(id, in: calendar), token: token, effect: .read)
        }
        return try GoogleAPI.read(GoogleAPI.Event.self, from: response, write: false)
    }

    /// The pending entry becomes the entry of what was made, under the card's `mark` where the card has an id. The
    /// card gets the id, which is what offers Undo, only for an event that Undo may delete.
    private func receipt(
        _ event: GoogleAPI.Event, id: String, mark: String?, in calendar: String, account: String, guests: Int,
        holding: String?, card: String, sent: String?
    ) -> ConnectorReceipt {
        var details = [Self.guestsDetail: String(guests)]
        details[Self.pendingDetail] = mark
        details[Self.madeDetail] = sent
        // Without a card's mark nothing looks the entry up again, so it holds no more than Undo asks.
        details[Self.contentDetail] = mark == nil ? nil : holding
        var removable = Self.undoDeletesEvents && guests == 0
        do {
            try environment.ledger.record(
                CreatedItem(
                    id: id, account: account, targets: [.calendar: calendar],
                    details: details),
                for: Self.descriptor.id)
        } catch {
            // The pending entry stays: the event is there, and Lintel cannot undo it.
            removable = false
        }
        return ConnectorReceipt(
            remoteID: removable ? id : nil, link: GoogleAPI.eventLink(event.htmlLink), completedAt: environment.now(),
            holdsEarlierContent: holding != card)
    }

    // MARK: Undo

    /// Deletes the event, when it is one Lintel added without guests and nobody has changed it since: no guest, no
    /// attachment, the same time of change, and the words and times that were sent. The delete names the version that
    /// was read (`If-Match`), so a change in between keeps the event. An event that is gone already counts as taken
    /// back.
    public func takeBack(_ item: CreatedItem, kind: ActionKind, permit: WritePermit) async throws(ConnectorError) {
        guard Self.undoDeletesEvents, kind == .event, item.details[Self.guestsDetail] == "0" else {
            throw .unsupported
        }
        guard let calendar = permit[.calendar] else { throw .rejected(httpStatus: nil) }
        do throws(ConnectorError) {
            // Asked first: the user or a guest may have done something with it since.
            let found = try await event(item.id, in: calendar, as: item.account)
            if found.status == "cancelled" { return }
            guard found.attendees?.isEmpty ?? true, found.attachments?.isEmpty ?? true else { throw .changedSince }
            guard let isChanged = found.isChanged, let version = found.etag else {
                throw .serverError(httpStatus: 200)
            }
            // The time of change cannot tell an early change by a person from Google's finishing; the words can.
            guard !isChanged, found.hasOnlyDefaults, let read = Self.words(of: found),
                item.details[Self.madeDetail]?.split(separator: ",").contains(Substring(read)) == true
            else { throw .changedSince }
            let response = try await session.send(as: item.account) { token in
                Self.request(
                    "DELETE", GoogleAPI.delete(item.id, in: calendar), token: token, effect: .write, permit: permit,
                    ifMatch: version)
            }
            if response.status == 412 { throw .changedSince }
            try GoogleAPI.check(response, write: true)
        } catch {
            guard error == .notFound else { throw error }
        }
    }

    // MARK: Requests

    private func connectedAccount() async throws(ConnectorError) -> String {
        guard let account = try await session.account() else { throw .notConnected }
        return account
    }

    /// Stands for a card's content without keeping it.
    private static func fingerprint(_ parts: [String]) -> String {
        let data = (try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// What a person reads of an event, as one hash: the same for what was sent and for what Google reads back,
    /// however it writes a time or ends a line. `nil` when a time cannot be read.
    private static func words(title: String, description: String, start: String, end: String) -> String? {
        guard let start = GoogleAPI.instant(start), let end = GoogleAPI.instant(end) else { return nil }
        let texts = [title, description].map {
            $0.replacing("\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return fingerprint(texts + [start, end].map { String(Int($0.timeIntervalSince1970)) })
    }

    private static func words(of event: GoogleAPI.Event) -> String? {
        guard let start = event.start?.dateTime, let end = event.end?.dateTime else { return nil }
        return words(title: event.summary ?? "", description: event.description ?? "", start: start, end: end)
    }

    private static func request(
        _ method: String, _ url: URL, token: String, body: Data? = nil, effect: ConnectorRequest.Effect,
        permit: WritePermit? = nil, ifMatch: String? = nil
    ) -> ConnectorRequest {
        var headers = ["Authorization": "Bearer \(token)"]
        if body != nil { headers["Content-Type"] = "application/json" }
        if let ifMatch { headers["If-Match"] = ifMatch }
        return ConnectorRequest(
            method: method, url: url, headers: headers, body: body, effect: effect, permit: permit)
    }
}

/// What a Connect of Google can miss: the typed values and the permissions of the consent screen. The shared closed
/// error names them as fields, and `trialSentence` says which.
extension ActionFieldID {
    static let googleClientID = ActionFieldID(rawValue: "google.clientID")
    static let googleClientSecret = ActionFieldID(rawValue: "google.clientSecret")
    static let googleSending = ActionFieldID(rawValue: "google.permission.send")
    static let googleEvents = ActionFieldID(rawValue: "google.permission.events")
    static let googlePermissions = ActionFieldID(rawValue: "google.permissions")
}
