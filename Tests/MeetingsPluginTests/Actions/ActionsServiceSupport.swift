import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// A scripted detection. It counts its calls and what it was given, and can be held.
final class FakeDetector: ActionsDetecting {
    typealias Handler =
        @Sendable (ActionsMaterial, ActionsAuthorization) async throws(ActionsDetectionFailure) ->
        ActionsDetection

    let started = CountLatch()
    let ended = CountLatch()
    private let seen = Mutex<[(id: Int64, onMain: Bool)]>([])
    private let overlap = Mutex((now: 0, most: 0))
    private let handler: Handler

    init(_ handler: @escaping Handler = { material, _ in ActionsFixtureSet.detection(for: material) }) {
        self.handler = handler
    }

    /// Waits for `latch`; a cancelled job ends as `cancelled`, as the real request does.
    static func held(by latch: LintelTestSupport.Latch) -> FakeDetector {
        FakeDetector { material, _ throws(ActionsDetectionFailure) in
            guard await latch.wait() else { throw ActionsDetectionFailure.cancelled }
            return ActionsFixtureSet.detection(for: material)
        }
    }

    var meetings: [Int64] { seen.withLock { $0.map(\.id) } }
    var ranOnMain: Bool { seen.withLock { $0.contains(where: \.onMain) } }
    var mostAtOnce: Int { overlap.withLock { $0.most } }

    func detect(
        _ material: ActionsMaterial, authorization: ActionsAuthorization
    ) async throws(ActionsDetectionFailure) -> ActionsDetection {
        let onMain = pthread_main_np() != 0
        seen.withLock { $0.append((material.document.id, onMain)) }
        overlap.withLock {
            $0.now += 1
            $0.most = max($0.most, $0.now)
        }
        started.increment()
        defer {
            overlap.withLock { $0.now -= 1 }
            ended.increment()
        }
        return try await handler(material, authorization)
    }
}

extension ActionsAuthorization {
    /// A job of Claude, where the policy's writer is the provider chosen for notes.
    init(
        writer: ActionsWriter, isOn: @escaping @Sendable () -> Bool,
        currentSelection: @escaping @Sendable () -> NotesProviderSelection?,
        isMeetingLive: @escaping @Sendable () async -> Bool
    ) {
        self.init(
            writer: writer, isOn: isOn, currentWriter: { currentSelection().map(ActionsWriter.provider) },
            isMeetingLive: isMeetingLive)
    }
}

/// Invented meetings. The words of `private` must never reach a log, an error or a status.
enum ActionsFixtureSet {
    static let title = "Zielony Projekt"
    static let sentence = "I will send the Zielony offer"
    static let speaker = "Anna Testowa"
    static let selection = NotesProviderSelection(provider: .claudeCode, model: "sonnet")
    /// `meeting.actions_writer` of a detection by Claude: its cards ask nothing about who wrote them.
    static let claudeMark = "cli:claude-code/sonnet"
    /// The model Claude looks for actions on, spelled out here so that a change of the app's one constant shows.
    static let actionsSelection = NotesProviderSelection(provider: .claudeCode, model: "claude-sonnet-5-6")
    static let actionsMark = "cli:claude-code/claude-sonnet-5-6"

    static func detection(for material: ActionsMaterial) -> ActionsDetection {
        let segment = material.document.segments.first
        return ActionsDetection(
            actions: [
                DetectedAction(
                    content: NewActionContent(
                        kind: .mail, connector: ConnectorID(rawValue: "google"), title: "Send the Zielony offer",
                        fields: [
                            StoredActionField(
                                id: ActionFieldID(rawValue: "subject"), type: .text, value: .text("Offer"))
                        ]),
                    evidence: ActionEvidence(
                        quote: sentence, segmentID: segment?.id, speakerID: segment?.speakerID, speakerName: speaker,
                        speakerRole: .other))
            ], promptVersion: "actions1")
    }
}

/// `ActionsService` over a real (temporary, encrypted) library and a scripted detector.
@MainActor
final class ActionsRig {
    let harness: MeetingsHarness
    let library: MeetingsLibrary
    let settings: MeetingsSettings
    let detector: FakeDetector
    let bell = ChangeBell()
    let changes = Shared(0)
    let service: ActionsService
    /// When a choice made through `settings` is stored, in seconds since 1970.
    let chosenAt = Shared<Double>(1_600_000_000)

    var store: MeetingsStore { library.store! }

    init(
        _ detector: FakeDetector = FakeDetector(), settings initial: [String: SettingValue] = ProviderFixtures.chosen,
        released: Bool = true, detects: Bool = true, memory: UInt64 = 64 << 30, macModelReleased: Bool = true,
        adjust: (inout ActionsService.Dependencies) -> Void = { _ in }
    ) throws {
        harness = try MeetingsHarness(settings: initial)
        library = harness.library()
        // The Mac's memory is stated, so the writer the policy names is the same on every machine.
        // A choice made here is older than every meeting of the rig, unless a test says when it was made.
        let chosenAt = chosenAt
        settings = MeetingsSettings(
            harness.context.settings, physicalMemory: memory,
            now: { Date(timeIntervalSince1970: chosenAt.get()) })
        self.detector = detector
        library.open()
        let bell = bell
        let changes = changes
        var dependencies = ActionsService.Dependencies(
            library: library, settings: settings, detector: detects ? detector : nil, isReleased: released,
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            changed: {
                changes.update { $0 += 1 }
                bell.ring()
            })
        // The tests of the queue run with the choice of Claude for the notes as the consent (D11), so notes by Claude
        // bring a job. What the build does with that choice is `ActionsNotesConsentTests`.
        dependencies.notesConsent = .everyChoiceCoversActions
        // The tests of the queue take the model on this Mac as released, whatever the build says of it.
        dependencies.isMacModelReleased = macModelReleased
        adjust(&dependencies)
        let service = ActionsService(dependencies)
        self.service = service
        library.onWillClose = { [weak service] in service?.cancelJobs() }
    }

    /// A `ready` meeting whose notes the chosen provider wrote.
    func meeting(notes: NotesStatus = .ok, provider: String? = "claude-code") async throws -> Int64 {
        try await Self.seed(store, notes: notes, provider: provider)
    }

    /// A test that runs the whole plugin dates the meeting from now: its retention deletes an old one.
    nonisolated static func seed(
        _ store: MeetingsStore, notes: NotesStatus, provider: String?,
        startedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) async throws -> Int64 {
        let id = try store.insertMeeting(
            uuid: UUID().uuidString, startedAt: startedAt, speechModelID: "m", status: .ready)
        try store.setTitle(id, title: ActionsFixtureSet.title)
        let speaker = try store.insertSpeaker(
            meetingID: id, label: ActionsFixtureSet.speaker, isSelf: false, channel: .system)
        try store.insertSegment(
            meetingID: id, channel: .system, startMs: 4200, endMs: 6000, text: ActionsFixtureSet.sentence,
            speakerID: speaker)
        _ = try store.beginNotes(id)
        try store.finishNotes(
            id, markdown: "Notes", status: .ok, promptVersion: "1", model: nil, provider: provider,
            providerModel: "claude-sonnet-5-5", droppedCount: 0, generatedAt: Date(timeIntervalSince1970: 1))
        try store.write {
            try $0.execute(
                sql: "UPDATE meeting SET notes_status = ? WHERE id = ?", arguments: [notes.rawValue, id])
        }
        return id
    }

    func notesStored(_ id: Int64, _ selection: NotesProviderSelection = ActionsFixtureSet.selection) {
        service.notesStored(id, origin: .provider(selection))
    }

    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        await bell.wait("the actions jobs to finish", sourceLocation: sourceLocation) { !self.service.isBusy }
    }

    func status(_ id: Int64) throws -> ActionsStatus? { try store.actionsStatus(of: id) }
    func actions(_ id: Int64) throws -> [StoredAction] { try store.actions(meetingID: id) }
    func uuid(_ id: Int64) throws -> String { try #require(try store.meetingUUID(id: id)) }

    /// Everything the actions own in the database.
    static func dump(_ store: MeetingsStore) throws -> [[String: DatabaseValue]] {
        try store.read { db in
            let meetings = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, actions_status, actions_writer, actions_prompt_version, actions_seen_at FROM meeting
                    ORDER BY id
                    """)
            let actions = try Row.fetchAll(db, sql: "SELECT * FROM meeting_action ORDER BY id")
            return (meetings + actions).map { row in Dictionary(uniqueKeysWithValues: row.map { ($0.0, $0.1) }) }
        }
    }
}
