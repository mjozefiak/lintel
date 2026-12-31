import Foundation

/// What Lintel says to Google: the addresses, the bodies, the answers and what a failure means. The only addresses of
/// Google in the app are here (`GoogleConnector.descriptor` names the hosts it calls; `accounts.google.com` is the
/// sign-in page and the two link hosts are only opened by the user).
enum GoogleAPI {
    static let authorize = url("https://accounts.google.com/o/oauth2/v2/auth")
    static let token = url("https://oauth2.googleapis.com/token")
    static let revoke = url("https://oauth2.googleapis.com/revoke")
    static let userInfo = url("https://openidconnect.googleapis.com/v1/userinfo")
    static let send = url("https://gmail.googleapis.com/gmail/v1/users/me/messages/send")
    static let calendars = url("https://www.googleapis.com/calendar/v3/calendars")

    static let signInHost = "accounts.google.com"
    static let callHosts: Set<String> = [
        "oauth2.googleapis.com", "openidconnect.googleapis.com", "gmail.googleapis.com", "www.googleapis.com",
    ]

    static let gmailScope = "https://www.googleapis.com/auth/gmail.send"
    static let calendarScope = "https://www.googleapis.com/auth/calendar.events.owned"
    static let identityScopes = ["openid", "https://www.googleapis.com/auth/userinfo.email"]

    /// The URL of a constant text; one that does not parse gives an address no allowlist has.
    private static func url(_ text: String) -> URL { URL(string: text) ?? URL(filePath: "/") }

    static func events(in calendar: String) -> URL { calendars.appending(path: calendar).appending(path: "events") }

    static func event(_ id: String, in calendar: String) -> URL { events(in: calendar).appending(path: id) }

    /// `sendUpdates` is always said: Google's default mails some guests and not others.
    static func insert(into calendar: String, notifying: Bool) -> URL {
        events(in: calendar).appending(queryItems: [
            URLQueryItem(name: "sendUpdates", value: notifying ? "all" : "none")
        ])
    }

    /// Only an event without guests is ever deleted, so nobody is told.
    static func delete(_ id: String, in calendar: String) -> URL {
        event(id, in: calendar).appending(queryItems: [URLQueryItem(name: "sendUpdates", value: "none")])
    }

    // MARK: Bodies

    struct SendBody: Encodable, Redacted {
        /// The whole message, base64url.
        let raw: String
    }

    struct Moment: Encodable {
        let dateTime: String
        let timeZone: String
    }

    struct Attendee: Encodable {
        let email: String
    }

    /// What goes into an event: these fields and no others. `id` is Lintel's own, so the event can be asked about when
    /// the answer is lost.
    struct EventBody: Encodable, Redacted {
        let id: String
        let summary: String
        let description: String?
        let start: Moment
        let end: Moment
        let attendees: [Attendee]?
    }

    static func body(_ value: some Encodable) throws(ConnectorError) -> Data {
        guard let data = try? JSONEncoder().encode(value) else { throw .rejected(httpStatus: nil) }
        return data
    }

    /// A moment in a zone, with its offset: `2027-01-11T10:00:00+01:00`.
    static func moment(_ date: Date, in zone: TimeZone) -> Moment {
        var style = Date.ISO8601FormatStyle(timeZone: zone)
        style = style.year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .colon)
        // An offset of nothing is written `Z`, which Google reads too.
        return Moment(dateTime: date.formatted(style), timeZone: zone.identifier)
    }

    /// Calendar reads a description as HTML. A text with a tag in it is escaped, so it shows as the card shows it.
    static func description(_ text: String) -> String {
        guard text.contains("<") else { return text }
        return text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }

    // MARK: Answers

    struct User: Decodable, Redacted {
        /// The account's key, which never changes.
        let sub: String
        let email: String
    }

    struct Sent: Decodable, Redacted {
        let id: String
        let threadId: String?
    }

    struct Event: Decodable, Redacted {
        struct Guest: Decodable {
            let email: String?
        }
        let id: String
        /// `cancelled` for an event that was deleted.
        let status: String?
        let htmlLink: String?
        let attendees: [Guest]?
        struct Attachment: Decodable {}
        let attachments: [Attachment]?
        let created: String?
        /// The last change of the event's own data; a change of a reminder leaves it.
        let updated: String?
        /// The version that was read, for a delete of that version only.
        let etag: String?

        struct When: Decodable {
            /// Absent for an event of whole days.
            let dateTime: String?
        }
        struct Reminders: Decodable {
            struct Override: Decodable {}
            let useDefault: Bool?
            let overrides: [Override]?
        }
        let summary: String?
        let description: String?
        let location: String?
        let start: When?
        let end: When?
        let reminders: Reminders?
        let recurrence: [String]?

        /// Whether the fields Lintel never sends are still as Google leaves them: no place, no repeat, the calendar's
        /// own reminders.
        var hasOnlyDefaults: Bool {
            (location ?? "").isEmpty && (recurrence ?? []).isEmpty
                && (reminders.map { $0.useDefault == true && ($0.overrides ?? []).isEmpty } ?? true)
        }

        /// Whether the event was changed since it was made, by anybody; `nil` when the times cannot be read. Google
        /// keeps no history of an event, so only its two times say it.
        var isChanged: Bool? {
            guard let made = created.flatMap(GoogleAPI.date), let changed = updated.flatMap(GoogleAPI.date) else {
                return nil
            }
            return changed.timeIntervalSince(made) > GoogleAPI.settle
        }
    }

    /// How far the time of change of an event may be from its making and still be Google finishing it. Shorter than
    /// for a tracker's issue: with no history, a person's change in that time cannot be told apart.
    static let settle: TimeInterval = 10

    /// A time of an event, whichever way it is written: with an offset or `Z`, with or without fractions.
    static func instant(_ text: String) -> Date? {
        date(text) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle()))
    }

    /// Google's times: `2026-12-24T10:00:00.000Z`.
    static func date(_ text: String) -> Date? {
        try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private struct Failure: Decodable {
        struct Body: Decodable {
            struct Entry: Decodable { let reason: String? }
            let status: String?
            let errors: [Entry]?
            let details: [Entry]?
        }
        let error: Body
    }

    /// Why Google refused, in its own closed words; nothing else of an error leaves here.
    private static func reasons(in body: Data) -> [String] {
        guard let failure = try? JSONDecoder().decode(Failure.self, from: body).error else { return [] }
        let entries = (failure.errors ?? []) + (failure.details ?? [])
        return (entries.compactMap(\.reason) + [failure.status].compactMap { $0 }).map {
            $0.lowercased().replacing("_", with: "")
        }
    }

    /// A 403 is as often a limit as a missing permission, so the reason decides.
    private static func isLimit(_ reason: String) -> Bool {
        ["ratelimit", "quota", "dailylimit", "resourceexhausted"].contains { reason.contains($0) }
    }

    /// Returns for a 200 (and a 204). A `write` was surely not done only with one of the shared statuses
    /// (`ConnectorError.writeRefusals`); anything else does not say, and a mail must not look surely unsent.
    static func check(_ response: ConnectorResponse, write: Bool) throws(ConnectorError) {
        if response.status == 200 || response.status == 204 { return }
        if write, !ConnectorError.writeRefusals.contains(response.status) { throw .unknownOutcome }
        switch response.status {
        case 401: throw .signInExpired
        case 403: throw reasons(in: response.body).contains(where: isLimit) ? .rateLimited : .forbidden
        case 404, 410: throw .notFound
        case 429: throw .rateLimited
        case 500...: throw .serverError(httpStatus: response.status)
        default: throw .rejected(httpStatus: response.status)
        }
    }

    /// The body of a checked answer. A write that was accepted and cannot be read may have happened.
    static func read<Payload: Decodable>(
        _ type: Payload.Type, from response: ConnectorResponse, write: Bool
    ) throws(ConnectorError) -> Payload {
        try check(response, write: write)
        guard let payload = try? JSONDecoder().decode(Payload.self, from: response.body) else {
            throw write ? .unknownOutcome : .serverError(httpStatus: response.status)
        }
        return payload
    }

    // MARK: Links

    /// A help to find the mail, not a proof: the API gives no link. `authuser` asks for the account that sent it.
    static func mailLink(_ id: String, account: String) -> URL? {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        var link = URLComponents()
        link.scheme = "https"
        link.host = "mail.google.com"
        link.path = "/mail/"
        link.queryItems = [URLQueryItem(name: "authuser", value: account)]
        link.fragment = "all/\(id)"
        return link.url
    }

    /// The link Google gave for an event, only on Google's calendar pages.
    static func eventLink(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text),
            HostAllowlist(hosts: ["www.google.com", "calendar.google.com"]).allows(url)
        else { return nil }
        return url
    }
}
