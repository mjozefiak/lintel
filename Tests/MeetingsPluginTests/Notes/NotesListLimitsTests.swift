import Foundation
import LintelSpeech
import Testing

@testable import MeetingsPlugin

/// The notes of a long conversation hold more decisions and tasks; a short one keeps 10 and 15, and the actions are
/// given the tasks they were given before. `NotesListsOffTests` keeps the way back.
@Suite struct NotesListLimitsTests {
    /// Lines of ten words each, by two people; line `n` says the number `n`, so a task may use it.
    private static func utterances(words: Int, gapMs: Int = 4_000) -> [NotesUtterance] {
        (0..<(words / 10)).map {
            NotesUtterance(
                startMs: $0 * gapMs, speaker: $0.isMultiple(of: 2) ? "Anna" : "Marek",
                text: "Omawiamy budżet i harmonogram projektu w tym kwartale, punkt \($0).")
        }
    }

    private static let short = utterances(words: 300)
    private static let long =
        utterances(words: 8_000)
        + [NotesUtterance(startMs: 3_300_000, speaker: "Anna", text: "Trzeba to zrobić do piątku.")]

    private static func task(_ number: Int, person: String = "-", due: String = "-") -> String {
        "TASK | ~00:10 | \(person) | \(due) | Zadanie numer \(number) o budżecie."
    }

    private static func decision(_ number: Int) -> String { "DECISION | ~00:10 | Decyzja numer \(number) o budżecie." }

    private static func number(in text: String) -> Int? {
        text.firstMatch(of: /numer (\d+)/).flatMap { Int($0.1) }
    }

    private func checked(
        _ lines: [String], _ utterances: [NotesUtterance], limits: NotesListLimits? = nil, owner: [String] = []
    ) -> NotesDraft {
        NotesFactGuard(
            utterances: utterances, limits: limits ?? .forConversation(utterances), owner: owner
        )
        .check(NotesDraftParser.parse(lines.joined(separator: "\n")).draft).draft
    }

    // MARK: The limit

    @Test func theLimitFollowsTheWordsSaid() {
        #expect(NotesListLimits.growsWithTheConversation && WholeNotesPipeline.Configuration().listsGrow)
        let short = NotesListLimits(decisions: 10, tasks: 15)
        let ceiling = NotesListLimits(decisions: 25, tasks: 40)
        #expect(NotesListLimits.forWords(0) == short)
        #expect(NotesListLimits.forWords(4_000) == short)
        #expect(NotesListLimits.forWords(5_250) == NotesListLimits(decisions: 17, tasks: 27))
        #expect(NotesListLimits.forWords(6_500) == ceiling)
        #expect(NotesListLimits.forWords(100_000) == ceiling)
        #expect(NotesListLimits.forConversation(Self.short) == short)
        #expect(NotesListLimits.forConversation(Self.long) == ceiling)
        // Words, not the clock: a long recording with little said is a short conversation.
        let silent = Self.utterances(words: 300, gapMs: 400_000)
        #expect(NotesListLimits.forConversation(silent) == short)
    }

    @Test func aLongConversationKeepsMoreAndAShortOneDoesNot() {
        let lines = (1...30).map { Self.decision($0) } + (1...50).map { Self.task($0) }
        let long = checked(lines, Self.long)
        #expect(long.decisions.compactMap { Self.number(in: $0.text) } == Array(1...25))
        #expect(long.tasks.compactMap { Self.number(in: $0.text) } == Array(1...40))
        let short = checked(Array(lines.prefix(12)) + (1...18).map { Self.task($0) }, Self.short)
        #expect(short.decisions.count == 10)
        #expect(short.tasks.compactMap { Self.number(in: $0.text) } == Array(1...15))
    }

    /// Above the ceiling the first 15 stay (what the actions are given), then the owner's, then those with a date,
    /// then the rest, and all of them in the order of the conversation.
    @Test func aCutKeepsTheOwnersTasksThenTheDatedOnes() {
        let dated: Set<Int> = [30, 31, 32, 33, 34, 46]
        let owned: Set<Int> = [50, 55, 60]
        let lines = (1...60).map {
            Self.task($0, person: owned.contains($0) ? "Marek" : "-", due: dated.contains($0) ? "do piątku" : "-")
        }
        let kept = checked(lines, Self.long, owner: ["Marek Nowak"]).tasks
        #expect(kept.compactMap { Self.number(in: $0.text) } == Array(1...36) + [46, 50, 55, 60])
    }

    /// The model writes the speaker label of the Mac's owner when it knows no name; the label is no person on the
    /// card, and the task is still the owner's when the list is cut.
    @Test func aTaskGivenToTheDefaultOwnLabelCountsAsTheOwners() {
        let lines = (1...50).map { Self.task($0, person: $0 == 50 ? "Ja" : "-") }
        let kept = checked(lines, Self.long).tasks
        #expect(kept.compactMap { Self.number(in: $0.text) } == Array(1...39) + [50])
        #expect(kept.last?.person == nil)
    }

    @Test func theOwnerIsTheNameGivenAndTheMarkedSpeakersName() {
        let lines: [(Int64?, String)] = [(PipelineFixtures.marta, "Zaczynamy.")]
        let document = PipelineFixtures.document(lines)
        #expect(NotesUtterance.ownerNames(in: document, selfName: nil) == ["Marta"])
        #expect(NotesUtterance.ownerNames(in: document, selfName: "Marta Nowak") == ["Marta Nowak", "Marta"])
        let unnamed = PipelineFixtures.document(
            lines, speakers: [.init(id: PipelineFixtures.marta, label: "Ja", isSelf: true, channel: .mic)],
            mode: .channels)
        #expect(NotesUtterance.ownerNames(in: unnamed, selfName: nil).isEmpty)
        #expect(NotesUtterance.ownerNames(in: unnamed, selfName: "Marta") == ["Marta"])
    }

    // MARK: The prompt

    private static let answer = "INTRO: Omówiono budżet.\n" + decision(1)

    private func systems(_ utterances: [NotesUtterance], budget: Int = 100_000, partTokens: Int = 40_000)
        async throws -> [String]
    {
        let generator = ScriptedGenerator.answering(Self.answer, budget: budget)
        var configuration = WholeNotesPipeline.Configuration()
        configuration.partTokens = partTokens
        _ = try await WholeNotesPipeline(generator: generator, configuration: configuration).run(utterances: utterances)
        return generator.calls.map { $0.first?.content ?? "" }
    }

    @Test func thePromptNamesTheLimitOfThisConversation() async throws {
        let short = try await systems(Self.short)
        #expect(short.count == 1)
        #expect(short[0].contains("At most 10 DECISION, 15 TASK and 5 OPEN lines"))
        let long = try await systems(Self.long)
        #expect(long.count == 1)
        #expect(long[0].contains("At most 25 DECISION, 40 TASK and 5 OPEN lines"))
    }

    /// The parts and the merge of a long meeting have the limit of the whole meeting, not of one part.
    @Test func everyPartAndTheMergeHaveTheLimitOfTheWholeMeeting() async throws {
        let systems = try await systems(Self.long, budget: 6_000, partTokens: 6_000)
        #expect(systems.count > 2)
        #expect(systems.allSatisfy { $0.contains("At most 25 DECISION, 40 TASK and 5 OPEN lines") })
    }

    // MARK: The actions

    private static let spoken: [(Int64?, String)] = [(PipelineFixtures.marta, "Wyślę ofertę do piątku.")]

    private func notes(tasks count: Int, limits: NotesListLimits) -> String {
        NotesDraftComposer.markdown(
            draft: checked((1...count).map { Self.task($0) }, Self.long, limits: limits), participants: [],
            labels: .forLanguage(.polish, fallback: .polish), durationMs: 3_300_000)
    }

    private func request(_ notes: String, provider: String?) -> [String] {
        var document = PipelineFixtures.document(Self.spoken, notes: notes)
        document.notesProvider = provider
        return PipelineFixtures.pipeline(document).messages().map(\.content)
    }

    /// Frozen condition 7: from the same answer, the longer note gives the actions byte for byte the request the
    /// note of 15 tasks gave.
    @Test func theActionsGetTheSameRequestFromALongerNote() {
        let before = notes(tasks: 30, limits: .short)
        let now = notes(tasks: 30, limits: .ceiling)
        #expect(ActionTaskLines.lines(in: before).count == 15)
        #expect(ActionTaskLines.lines(in: now).count == 30)
        #expect(request(now, provider: "claude-code") == request(before, provider: "claude-code"))
    }

    /// Notes of the model on this Mac had no such limit, so the actions read them as before.
    @Test func theActionsReadNotesOfThisMacAsBefore() {
        let now = notes(tasks: 30, limits: .ceiling)
        let sent = request(now, provider: nil).joined(separator: "\n")
        #expect(sent.contains("20. Zadanie numer 20 o budżecie."))
        #expect(!sent.contains("21. Zadanie"))
    }
}
