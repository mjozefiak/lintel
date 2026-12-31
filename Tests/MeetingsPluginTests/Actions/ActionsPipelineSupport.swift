import Foundation
import LintelKit

@testable import MeetingsPlugin

/// A synthetic meeting of Wednesday 2026-12-09, 10:00 in Warsaw, and the answers a writer gave to it. Marta is the
/// user, Tomek and Ola are on the other side. No name, address or sentence is real.
enum PipelineFixtures {
    static let warsaw = TimeZone(identifier: "Europe/Warsaw") ?? .gmt
    /// 2026-12-09 09:00 UTC.
    static let started = Date(timeIntervalSince1970: 1_796_806_800)
    static let marta: Int64 = 1
    static let tomek: Int64 = 2
    static let ola: Int64 = 3
    static let speakers: [MeetingDocument.Speaker] = [
        .init(id: marta, label: "Marta", isSelf: true, channel: .mic),
        .init(id: tomek, label: "Tomek", isSelf: false, channel: .system),
        .init(id: ola, label: "Ola", isSelf: false, channel: .system),
    ]

    static let google = [ActionsFixtures.native("google", "Google", .mail), .init(native: "google", "Google", .event)]
    static let jira = ActionTarget(native: "jira", "Jira", .task)
    static let hubspot = ActionTarget(native: "hubspot", "HubSpot", .task)
    static let slack = ActionTarget(native: "slack", "Slack", .message)
    static let targets = google + [jira, slack]

    /// Lines ten seconds apart, so none is joined with the next; the segment of line 1 has the id 101.
    static func document(
        _ lines: [(Int64?, String)], speakers: [MeetingDocument.Speaker] = speakers, notes: String? = nil,
        mode: SpeakerMode = .diarized, gapMs: Int = 10_000, startedAt: Date = started
    ) -> MeetingDocument {
        MeetingDocument(
            id: 1, uuid: "m-1", startedAt: startedAt, durationMs: lines.count * gapMs, title: "Sprint",
            status: .ready, speakerMode: mode, audioState: .deleted, notesMarkdown: notes, notesStatus: .ok,
            notesDroppedCount: 0, speakers: speakers,
            segments: lines.enumerated().map { index, line in
                .init(
                    id: Int64(101 + index),
                    channel: speakers.first { $0.id == line.0 }?.channel ?? .system, startMs: index * gapMs,
                    endMs: index * gapMs + 500, speakerID: line.0, text: line.1)
            })
    }

    static func pipeline(
        _ lines: [(Int64?, String)], targets: [ActionTarget] = targets, notes: String? = nil,
        guests: [ActionGuard.Guest] = []
    ) -> ActionsPipeline {
        pipeline(document(lines, notes: notes), targets: targets, guests: guests)
    }

    static func pipeline(
        _ document: MeetingDocument, targets: [ActionTarget] = targets, guests: [ActionGuard.Guest] = [],
        selfName: String? = nil, timeZone: TimeZone = warsaw, trustsNameInQuote: Bool = false
    ) -> ActionsPipeline {
        ActionsPipeline(
            .init(
                document: document, selfName: selfName, targets: targets.map(\.promptTarget), timeZone: timeZone,
                guests: guests, trustsNameInQuote: trustsNameInQuote))
    }

    /// One action as a writer answers it. What is not given is left out, as the prompt asks.
    static func action(
        _ type: String, _ target: String, _ quote: String, speaker: String = "Marta", title: String = "",
        _ more: [String: Any] = [:]
    ) -> [String: Any] {
        ["type": type, "target": target, "quote": quote, "speaker": speaker, "promised_by": speaker, "title": title]
            .merging(more) { $1 }
    }

    static func withdrawal(_ type: String, _ title: String, _ quote: String) -> [String: Any] {
        ["type": type, "title": title, "quote": quote]
    }

    /// The answer as text; the keys are sorted, so the actions come first. A mail given no `text` gets one: a writer
    /// writes it, and a mail without one asks whatever else the case is about (`ActionMailTextTests`).
    static func answer(_ actions: [[String: Any]], withdrawals: [[String: Any]] = []) -> ActionsPipeline.Answer {
        let written = actions.map { action in
            action["type"] as? String == "mail" ? ["text": "Treść."].merging(action) { $1 } : action
        }
        let object = ["actions": written, "withdrawals": withdrawals]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return .init(text: String(decoding: data, as: UTF8.self))
    }
}

extension ActionTarget {
    fileprivate init(native id: String, _ appName: String, _ kind: ActionKind) {
        self.init(connectorID: ConnectorID(rawValue: id), appName: appName, content: .native(kind))
    }
}

extension DetectedAction {
    func value(_ id: String) -> ActionValue? {
        content.fields.first { $0.id.rawValue == id }?.value
    }

    func names(_ id: String) -> [String] {
        if case .people(let people)? = value(id) { people.map(\.name) } else { [] }
    }

    var due: ActionValue? { value("due") }
}
