import Foundation

/// What Lintel says to Jira Cloud (REST v3): the addresses, what goes into an issue, the answers and what a failure
/// means. A token without scopes works only on the site's own host (`<name>.atlassian.net`), which the user types.
enum JiraAPI {
    static let domain = "atlassian.net"
    /// The projects the "Trial connections" page lists: each one costs two more requests.
    static let projectLimit = 20
    /// Fields of one issue type, page by page; more pages than this are not an issue type Lintel can read.
    static let fieldPageLimit = 10
    /// The issue property every create carries: a random id of this try. It shows nowhere in Jira's screens.
    static let attemptProperty = "lintel.attempt"
    static let searchPageLimit = 5

    // MARK: Addresses

    /// The host of the site the user typed, a pasted address of one of its pages included. Only `https` and only one
    /// name under `atlassian.net`: anything else is no site, and nothing is sent to it.
    static func host(from typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
            parts.percentEncodedUser == nil, parts.percentEncodedPassword == nil,
            parts.rangeOfPort == nil || parts.port == 443, let host = parts.percentEncodedHost?.lowercased(),
            !HostAllowlist.site(host, under: domain).hosts.isEmpty
        else { return nil }
        return host
    }

    /// An address on the site. One that cannot be built gives an address no allowlist has.
    static func url(_ host: String, _ path: String, query: [(String, String)] = []) -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = path
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        return parts.url ?? URL(filePath: "/")
    }

    /// The page of an issue or a project, built from the site of the write's permit or of the connected account,
    /// never from an answer. Nothing checks a card's link further on, so it passes only as `https` on that one Jira
    /// site.
    static func link(_ host: String, issue key: String) -> URL? {
        isIssueKey(key) ? page(host, "/browse/\(key)") : nil
    }

    static func link(_ host: String, project key: String) -> URL? {
        isProjectKey(key) ? page(host, "/browse/\(key)") : nil
    }

    private static func page(_ host: String, _ path: String) -> URL? {
        let page = url(host, path)
        return HostAllowlist.site(host, under: domain).allows(page) ? page : nil
    }

    // What may go into the path of an address.

    static func isProjectKey(_ text: String) -> Bool { text.wholeMatch(of: /[A-Z][A-Z0-9_]*/) != nil }
    static func isNumber(_ text: String) -> Bool { text.wholeMatch(of: /[0-9]+/) != nil }
    static func isIssueKey(_ text: String) -> Bool { text.wholeMatch(of: /[A-Z][A-Z0-9_]*-[0-9]+/) != nil }

    // MARK: What goes into an issue

    /// The fields Lintel writes and no others: nobody is assigned, and there is no reporter but the account.
    struct NewIssue: Encodable, Redacted {
        struct Fields: Encodable {
            struct Project: Encodable { let key: String }
            struct IssueType: Encodable { let id: String }
            let project: Project
            let issuetype: IssueType
            let summary: String
            let description: Document?
            let duedate: String?
        }
        struct Property: Encodable {
            let key: String
            let value: Attempt
        }
        let fields: Fields
        let properties: [Property]
    }

    struct Attempt: Codable { let attempt: String? }

    /// Atlassian Document Format, built from plain text: paragraphs and line breaks only. No Markdown is read, and no
    /// `mention` node is ever made, so an `@name` stays text.
    struct Document: Encodable, Equatable, Redacted {
        struct Node: Encodable, Equatable {
            var type: String
            var text: String?
            var content: [Node]?
        }
        let version = 1
        let type = "doc"
        let content: [Node]

        /// `nil` for a text with nothing in it: the field is then left out.
        init?(_ text: String) {
            var paragraphs: [[String]] = [[]]
            for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let clean = String(
                    String.UnicodeScalarView(
                        line.unicodeScalars.filter { $0 == "\t" || $0.properties.generalCategory != .control }))
                if clean.allSatisfy(\.isWhitespace) {
                    paragraphs.append([])
                } else {
                    paragraphs[paragraphs.count - 1].append(clean)
                }
            }
            let nodes = paragraphs.filter { !$0.isEmpty }.map { lines in
                Node(
                    type: "paragraph",
                    content: lines.enumerated().flatMap { index, line in
                        (index == 0 ? [] : [Node(type: "hardBreak")]) + [Node(type: "text", text: line)]
                    })
            }
            guard !nodes.isEmpty else { return nil }
            content = nodes
        }
    }

    // MARK: Answers

    struct Myself: Decodable { let accountId: String }

    struct Projects: Decodable, Redacted {
        struct Project: Decodable {
            let key: String
            let name: String
        }
        let values: [Project]
    }

    struct IssueTypes: Decodable, Redacted {
        struct IssueType: Decodable {
            let id: String
            let name: String
            let subtask: Bool?
            /// 0 is an ordinary issue; an epic is above it and a subtask below.
            let hierarchyLevel: Int?

            var isOrdinary: Bool { subtask != true && (hierarchyLevel ?? 0) == 0 }
        }
        let issueTypes: [IssueType]
    }

    struct Fields: Decodable, Redacted {
        struct Field: Decodable {
            let fieldId: String
            let name: String?
            let required: Bool
            let hasDefaultValue: Bool?
        }
        let fields: [Field]
        let total: Int?
    }

    struct Permissions: Decodable {
        struct Permission: Decodable { let havePermission: Bool }
        let permissions: [String: Permission]
    }

    struct Issue: Decodable, Redacted {
        let id: String
        let key: String
    }

    /// The account's newest issues of a project, each with the try's id when it has one. Jira searches by a property's
    /// value only for apps that registered it, so the values are compared here.
    struct Found: Decodable, Redacted {
        struct Result: Decodable {
            struct Fields: Decodable { let summary: String? }
            let id: String
            let key: String
            let properties: [String: Attempt]?
            let fields: Fields?

            /// Without a try's id, and with a title the card was sent with or one that cannot be seen, it may be the
            /// card's own issue.
            func mayBeUnmarked(of titles: Set<String>) -> Bool {
                guard properties?[JiraAPI.attemptProperty]?.attempt == nil else { return false }
                guard let summary = fields?.summary else { return true }
                return titles.contains(summary.trimmingCharacters(in: .whitespaces))
            }
        }
        /// Jira says here that it cut the list short.
        struct Warning: Decodable {}
        let issues: [Result]
        let nextPageToken: String?
        let isLast: Bool?
        let warnings: [Warning]?
    }

    static func search(_ host: String, _ project: String, minutes: Int, page: String?) -> URL {
        let jql =
            "project = \"\(project)\" AND creator = currentUser() AND created >= -\(minutes)m ORDER BY created DESC"
        var query = [("jql", jql), ("fields", "summary"), ("properties", attemptProperty), ("maxResults", "100")]
        if let page { query.append(("nextPageToken", page)) }
        return url(host, "/rest/api/3/search/jql", query: query)
    }

    // MARK: Before a delete

    /// How long after the issue was made a change in its history by an app still counts as Jira finishing the issue
    /// (an automation rule that sets a field), and how far its time of change may be from its making.
    static let settle: TimeInterval = 60

    /// The issue as Undo reads it. A field that is missing makes the whole answer unreadable, and nothing is deleted.
    struct State: Decodable, Redacted {
        struct Item: Decodable {}
        struct Fields: Decodable {
            struct Comments: Decodable { let total: Int }
            let created: String
            let updated: String
            let comment: Comments
            let attachment: [Item]
            let subtasks: [Item]
            let issuelinks: [Item]
        }
        struct Changelog: Decodable {
            struct History: Decodable {
                struct Author: Decodable { let accountType: String? }
                let created: String
                let author: Author?
            }
            let total: Int
            let histories: [History]
        }
        let fields: Fields
        let changelog: Changelog

        /// Whether anything was done to the issue since it was made, by anybody; `nil` when a time cannot be read.
        /// The time of change is the last word: a comment the account may not see, or one removed again, is only there.
        var isTouched: Bool? {
            guard let made = JiraAPI.moment(fields.created), let updated = JiraAPI.moment(fields.updated) else {
                return nil
            }
            if fields.comment.total > 0 || !fields.attachment.isEmpty || !fields.subtasks.isEmpty { return true }
            // A history that is cut short hides what it leaves out.
            if !fields.issuelinks.isEmpty || changelog.total > changelog.histories.count { return true }
            for history in changelog.histories {
                guard let at = JiraAPI.moment(history.created) else { return nil }
                if history.author?.accountType != "app" || at.timeIntervalSince(made) > JiraAPI.settle { return true }
            }
            return updated.timeIntervalSince(made) > JiraAPI.settle
        }
    }

    struct Worklogs: Decodable { let total: Int }

    /// Only whether there is one is asked.
    struct RemoteLink: Decodable {}

    /// Jira's times: `2026-12-24T10:00:00.000+0100`.
    static func moment(_ text: String) -> Date? {
        try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    // MARK: Failures

    /// Jira answers some calls of a token it no longer accepts as if nobody had signed in, and says so only here.
    static func refusedSignIn(_ response: ConnectorResponse) -> Bool {
        let reason = response.headers["x-seraph-loginreason"]?.uppercased() ?? ""
        return reason.contains("FAILED") || reason.contains("DENIED")
    }

    /// What an answer that is not the expected one means; nothing of the server's words leaves here. A `write` was
    /// surely not done only with one of the shared statuses (`ConnectorError.writeRefusals`), whatever a header says;
    /// anything else does not say: `unknownOutcome`, the issue may be there.
    static func failure(_ response: ConnectorResponse, write: Bool) -> ConnectorError {
        let status = response.status
        if write, !ConnectorError.writeRefusals.contains(status) { return .unknownOutcome }
        if refusedSignIn(response) { return .signInExpired }
        switch status {
        case 401: return .signInExpired
        case 403: return .forbidden
        case 404: return .notFound
        case 429: return .rateLimited
        case 408: return .timeout
        case 200..<300, 500...: return .serverError(httpStatus: status)
        default: return .rejected(httpStatus: status)
        }
    }

    /// A name Jira gave a field, for the card: one short line.
    static func shown(_ name: String) -> String {
        let words = name.unicodeScalars.split {
            $0.properties.isWhitespace || $0.properties.generalCategory == .control
        }
        return String(words.map { String($0) }.joined(separator: " ").prefix(80))
    }
}
