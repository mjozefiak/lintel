import Foundation

/// What Lintel says to Linear: the GraphQL documents, their answers and what a failure means. The only addresses of
/// Linear in the app are here (`api.linear.app` for calls, `linear.app` for the sign-in page and links).
enum LinearAPI {
    static let graphql = url("https://api.linear.app/graphql")
    static let authorize = url("https://linear.app/oauth/authorize")
    static let token = url("https://api.linear.app/oauth/token")
    static let revoke = url("https://api.linear.app/oauth/revoke")
    static let apiHost = "api.linear.app"
    static let webHost = "linear.app"

    /// The URL of a constant text; one that does not parse gives an address no allowlist has.
    private static func url(_ text: String) -> URL { URL(string: text) ?? URL(filePath: "/") }

    // MARK: Documents

    /// GraphQL's mark of a required variable. Kept out of the texts so the scan for force unwraps stays simple.
    private static let required = "\u{21}"
    /// Who signed in, and to which workspace.
    static let viewer = "query Viewer { viewer { email organization { urlKey } } }"
    static let teams = "query Teams { teams(first: 100) { nodes { id name key } } }"
    /// The team an issue goes to, read right before the issue is sent.
    static let team = "query Team($id: String\(required)) { team(id: $id) { id } }"
    static let canceledStates = """
        query CanceledStates($teamId: ID\(required)) { workflowStates(filter: { team: { id: { eq: $teamId } }, \
        type: { eq: "canceled" } }) { nodes { id position } } }
        """
    static let issueCreate = """
        mutation IssueCreate($input: IssueCreateInput\(required)) { issueCreate(input: $input) { success \
        issue { id identifier url team { id } } } }
        """
    /// Whether an issue with the id Lintel chose for it is there, after an answer that did not say.
    static let issue = "query Issue($id: String\(required)) { issue(id: $id) { id identifier url team { id } } }"
    /// The issue as it is now, read before Undo: what somebody may have added to it or changed. The names are those of
    /// Linear's published schema (`packages/sdk/src/schema.graphql`).
    static let issueChanges = """
        query IssueChanges($id: String\(required)) { issue(id: $id) { id team { id } createdAt updatedAt archivedAt trashed \
        comments(first: 1) { nodes { id } } attachments(first: 1) { nodes { id } } children(first: 1) { nodes { id } } \
        relations(first: 1) { nodes { id } } inverseRelations(first: 1) { nodes { id } } history(first: 50) { \
        nodes { createdAt actor { id } fromTitle toTitle updatedDescription fromPriority toPriority fromStateId \
        toStateId fromAssigneeId toAssigneeId fromDelegate { id } toDelegate { id } fromDueDate toDueDate \
        fromEstimate toEstimate fromTeamId toTeamId fromParentId toParentId fromProjectId toProjectId \
        fromProjectMilestone { id } toProjectMilestone { id } fromCycleId toCycleId addedLabelIds removedLabelIds \
        addedToReleaseIds removedFromReleaseIds customerNeedId toConvertedProjectId attachmentId archived trashed \
        relationChanges { identifier } } pageInfo { hasNextPage } } } }
        """
    /// Undo: the issue is moved to the team's canceled state. `issues:create` covers creating and updating issues;
    /// deleting would ask for the broad `write` scope.
    static let issueCancel = """
        mutation IssueCancel($id: String\(required), $input: IssueUpdateInput\(required)) \
        { issueUpdate(id: $id, input: $input) { success } }
        """

    /// What goes into an issue: these fields and no others. No assignee, no subscribers. `id` is a UUID v4 of
    /// Lintel's own, so the issue can be asked about when the answer is lost.
    struct IssueInput: Encodable, Redacted {
        let id: String
        let teamId: String
        let title: String
        let description: String?
        let priority: Int?
        let dueDate: String?
    }

    struct StateInput: Encodable {
        let stateId: String
    }

    struct Call<Variables: Encodable>: Encodable {
        let query: String
        let variables: Variables
    }

    struct NoVariables: Encodable {}

    static func body<Variables: Encodable>(_ query: String, _ variables: Variables) throws(ConnectorError) -> Data {
        guard let data = try? JSONEncoder().encode(Call(query: query, variables: variables)) else {
            throw .rejected(httpStatus: nil)
        }
        return data
    }

    // MARK: Answers

    struct ViewerData: Decodable, Redacted {
        struct Viewer: Decodable {
            struct Organization: Decodable { let urlKey: String }
            let email: String
            let organization: Organization
        }
        let viewer: Viewer
    }

    struct TeamsData: Decodable, Redacted {
        struct Teams: Decodable {
            struct Team: Decodable {
                let id: String
                let name: String
                let key: String
            }
            let nodes: [Team]
        }
        let teams: Teams
    }

    struct StatesData: Decodable {
        struct States: Decodable {
            struct State: Decodable {
                let id: String
                let position: Double
            }
            let nodes: [State]
        }
        let workflowStates: States
    }

    struct TeamID: Decodable {
        let id: String
    }

    struct TeamData: Decodable {
        let team: TeamID?
    }

    struct Issue: Decodable, Redacted {
        let id: String
        let identifier: String
        let url: String
        let team: TeamID
    }

    struct IssueData: Decodable, Redacted {
        let issue: Issue?
    }

    /// How long after the issue was made a change still counts as Linear finishing it: a history entry with no person
    /// behind it, and how far its time of change may be from its making.
    static let settle: TimeInterval = 60

    struct ChangesData: Decodable, Redacted {
        let issue: Snapshot?
    }

    /// A field that is missing makes the whole answer unreadable, and nothing is canceled.
    struct Snapshot: Decodable {
        struct Item: Decodable {}
        struct Items: Decodable { let nodes: [Item] }
        struct History: Decodable {
            struct Page: Decodable { let hasNextPage: Bool }
            let nodes: [Entry]
            let pageInfo: Page
        }
        let id: String
        let team: TeamID
        let createdAt: String
        let updatedAt: String
        /// `null` for an issue that is not archived or in the trash.
        let archivedAt: String?
        let trashed: Bool?
        let comments: Items
        let attachments: Items
        let children: Items
        let relations: Items
        let inverseRelations: Items
        let history: History

        /// Whether anything was done to the issue since it was made, by anybody; `nil` when a time cannot be read.
        var isTouched: Bool? {
            guard let made = LinearAPI.moment(createdAt), let updated = LinearAPI.moment(updatedAt) else { return nil }
            let added = [comments, attachments, children, relations, inverseRelations]
            if archivedAt != nil || trashed == true || added.contains(where: { !$0.nodes.isEmpty }) { return true }
            // A history that is cut short hides what it leaves out.
            if history.pageInfo.hasNextPage { return true }
            for entry in history.nodes {
                guard let at = LinearAPI.moment(entry.createdAt) else { return nil }
                // A move to another team is somebody's work, however soon and with nobody named.
                if at.timeIntervalSince(made) > LinearAPI.settle || entry.isMove
                    || (entry.actor != nil && entry.isChange)
                {
                    return true
                }
            }
            return updated.timeIntervalSince(made) > LinearAPI.settle
        }
    }

    /// One entry of an issue's history. What it changed is only asked about, never kept: any of these fields with a
    /// value is a change.
    struct Entry: Decodable {
        struct Actor: Decodable { let id: String }
        /// Stands for a value of any kind.
        struct Value: Decodable {
            let isSet: Bool

            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let flag = try? value.decode(Bool.self) {
                    isSet = flag
                } else if let list = try? value.decode([Skipped].self) {
                    isSet = !list.isEmpty
                } else {
                    isSet = !value.decodeNil()
                }
            }

            private struct Skipped: Decodable {}
        }

        let createdAt: String
        let actor: Actor?
        let isChange: Bool
        /// The entry names a team the issue was moved from or to.
        let isMove: Bool

        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: any Decoder) throws {
            let entry = try decoder.container(keyedBy: Key.self)
            var createdAt: String?
            var actor: Actor?
            var isChange = false
            var isMove = false
            for key in entry.allKeys {
                switch key.stringValue {
                case "createdAt": createdAt = try entry.decode(String.self, forKey: key)
                case "actor": actor = try entry.decodeIfPresent(Actor.self, forKey: key)
                default:
                    let isSet = try entry.decodeIfPresent(Value.self, forKey: key)?.isSet == true
                    isChange = isSet || isChange
                    if isSet, key.stringValue == "fromTeamId" || key.stringValue == "toTeamId" { isMove = true }
                }
            }
            guard let createdAt else {
                throw DecodingError.valueNotFound(
                    String.self, .init(codingPath: entry.codingPath, debugDescription: "createdAt"))
            }
            (self.createdAt, self.actor, self.isChange, self.isMove) = (createdAt, actor, isChange, isMove)
        }
    }

    /// Linear's times: `2026-12-24T10:00:00.000Z`.
    static func moment(_ text: String) -> Date? {
        try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    struct CreateData: Decodable, Redacted {
        struct Payload: Decodable {
            let success: Bool
            let issue: Issue?
        }
        let issueCreate: Payload
    }

    struct UpdateData: Decodable {
        struct Payload: Decodable { let success: Bool }
        let issueUpdate: Payload
    }

    /// The two halves of an answer are read apart: an answer with `errors` may carry data that does not decode.
    private struct Errors: Decodable {
        let errors: [Failure]?
    }

    private struct Envelope<Payload: Decodable>: Decodable {
        let data: Payload?
    }

    private struct AnyData: Decodable {
        /// Present and not `null`.
        let data: Presence?
        struct Presence: Decodable {}
    }

    private struct Failure: Decodable {
        struct Extensions: Decodable {
            let code: String?
            let type: String?
        }
        let extensions: Extensions?

        var kind: String { (extensions?.code ?? extensions?.type ?? "").lowercased() }

        /// A refusal Lintel knows: nothing was done. Bad data, no sign-in, no right to do it, or a limit; anything
        /// else, an error inside Linear above all, does not say.
        var isKnownRefusal: Bool {
            kind == "ratelimited" || kind == "forbidden" || kind.hasPrefix("authentication")
                || [extensions?.code, extensions?.type].contains {
                    LinearAPI.refusals.contains($0?.lowercased() ?? "")
                }
        }
    }

    /// Linear's own error types and codes (`LinearErrorType` of its SDK). A limit, `forbidden` and authentication are
    /// refusals too (`isKnownRefusal`).
    private static let refusals: Set<String> = [
        "invalid input", "input_error", "bad_user_input", "user error", "graphql_validation_failed",
        "graphql_parse_failed", "feature not accessible", "usage limit exceeded",
    ]

    /// The data of an answer, or what went wrong. Nothing of the server's words leaves here. A 200 may carry
    /// `errors`, and then nothing in it counts as done. A `write` was surely not done only with one of the shared
    /// statuses (`ConnectorError.writeRefusals`) or a 200, and then only when every error in the body is a known
    /// refusal and there is no data beside them. A 400 and a 200 have to say so: a body that cannot be read, or holds
    /// no error, is not a refusal. Anything else does not say: `unknownOutcome`, the issue may be there.
    static func read<Payload: Decodable>(
        _ type: Payload.Type, from response: ConnectorResponse, write: Bool
    ) throws(ConnectorError) -> Payload {
        let decoder = JSONDecoder()
        let failures = (try? decoder.decode(Errors.self, from: response.body))?.errors ?? []
        let kinds = failures.map(\.kind)
        if write {
            let status = response.status
            guard status == 200 || ConnectorError.writeRefusals.contains(status) else { throw .unknownOutcome }
            if status == 400 || !failures.isEmpty {
                let hasData = (try? decoder.decode(AnyData.self, from: response.body))?.data != nil
                guard !failures.isEmpty, !hasData, failures.allSatisfy(\.isKnownRefusal) else { throw .unknownOutcome }
            }
        }
        // Linear answers a limit with 400 and this code, or with 429.
        if response.status == 429 || kinds.contains("ratelimited") { throw .rateLimited }
        if response.status == 401 || kinds.contains(where: { $0.hasPrefix("authentication") }) {
            throw .signInExpired
        }
        if response.status == 403 || kinds.contains("forbidden") { throw .forbidden }
        if response.status >= 500 { throw .serverError(httpStatus: response.status) }
        if response.status != 200 { throw .rejected(httpStatus: response.status) }
        if !failures.isEmpty { throw .rejected(httpStatus: 200) }
        guard let data = (try? decoder.decode(Envelope<Payload>.self, from: response.body))?.data else {
            throw write ? .unknownOutcome : .serverError(httpStatus: 200)
        }
        return data
    }

    /// What `saysThereIsNone` reads of an answer.
    private struct LookupAnswer: Decodable {
        struct Failure: Decodable { let message: String? }
        struct Found: Decodable {
            /// The key is there and holds `null`.
            let isNull: Bool

            private enum Key: String, CodingKey { case issue }

            init(from decoder: any Decoder) throws {
                let data = try decoder.container(keyedBy: Key.self)
                isNull = try data.contains(.issue) && data.decodeNil(forKey: .issue)
            }
        }
        let errors: [Failure]?
        let data: Found?
    }

    /// Whether Linear answered that it has no issue with the asked id: a `null` issue, or errors that all say the
    /// entity was not found, with no issue beside them. Anything else does not say.
    static func saysThereIsNone(_ response: ConnectorResponse) -> Bool {
        guard response.status == 200 || response.status == 400,
            let answer = try? JSONDecoder().decode(LookupAnswer.self, from: response.body)
        else { return false }
        guard let errors = answer.errors, !errors.isEmpty else {
            return response.status == 200 && answer.data?.isNull == true
        }
        return errors.allSatisfy { $0.message?.hasPrefix("Entity not found") == true } && answer.data?.isNull != false
    }

    // MARK: What a card may carry

    /// In the API's Markdown the plain address of something in Linear is how a mention is written: of a profile it
    /// notifies a person, of an issue it links the two and tells its subscribers. A text with any `linear.app/`
    /// address is not sent. A `@name` alone is plain text there.
    static func mentionsSomeone(_ text: String) -> Bool {
        text.range(of: "linear.app/", options: .caseInsensitive) != nil
    }

    /// The link of a new issue, only on Linear's own site.
    static func link(_ text: String) -> URL? {
        guard let url = URL(string: text), HostAllowlist(hosts: [webHost]).allows(url) else { return nil }
        return url
    }
}
