import Foundation
import LintelKit
import LintelSpeech
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// What the privacy page says in its row "what can leave" for the notes provider (claim `privacy-meeting-provider`,
/// LIN-117): when Lintel itself tries again to write the notes, the second request goes to the same provider and the
/// same model, carries the same transcript, and goes out only while that provider is still chosen. Fake process,
/// fictional sentences (`NotesFixtures.meeting()`), no network. The retry after the choice was removed is also in
/// `ProviderNotesMatrixTests.aRetryAfterTheChoiceWasRemovedGetsNoProcessAndKeepsTheEarlierNotes`.
@MainActor
@Suite struct ProviderRetryPrivacyTests {
    /// Answers that make the pipeline try once more: a reply it cannot read, and a failed run of the CLI.
    private enum FirstAttempt: String, CaseIterable, Sendable {
        case unusableAnswer
        case failedRun

        func output() -> ProviderProcessOutput {
            switch self {
            case .unusableAnswer: ProviderFixtures.output(answer: "no format at all")
            case .failedRun: ProviderFixtures.output(answer: "rate limit", isError: true)
            }
        }
    }

    private static func stdin(_ spec: ProviderProcessSpec) -> String { String(decoding: spec.stdin, as: UTF8.self) }

    /// The one thing the second attempt adds: the fixed format reminder, as one more `<user>` block (`cli1`).
    private static let reminderBlock = "\n<user>\n\(WholeNotesPrompt.reminder)\n</user>"

    @Test(arguments: FirstAttempt.allCases)
    private func theRetrySendsTheSameTranscriptToTheSameProviderAndModel(_ first: FirstAttempt) async throws {
        let process = CountingProviderProcess { call, _ in
            call == 1 ? first.output() : ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
        let rig = try NotesServiceRig(
            settings: ProviderFixtures.chosen, providerRunner: ProviderFixtures.runner(process))
        await rig.start()
        let id = try await rig.addMeeting()
        rig.library.meetingReady(id)
        #expect(await rig.settle())

        #expect(process.contentRuns == 2, "one attempt and the one retry of the track")
        let attempts = process.specs
        let (one, two) = try (#require(attempts.first), #require(attempts.last))
        // Same provider process, same model, same isolation flags, same fixed instructions.
        #expect(one.executable == two.executable)
        #expect(one.arguments == two.arguments)
        #expect(one.arguments.contains("sonnet"))
        #expect(one.environment == two.environment)
        // Same user data: each attempt carries every sentence, every speaker name and the time of the first line.
        for spec in attempts {
            let stdin = Self.stdin(spec)
            for utterance in NotesFixtures.meeting() {
                #expect(stdin.contains(utterance.text))
                #expect(stdin.contains(utterance.speaker))
            }
            #expect(stdin.contains("[00:05]"))
            let argv = spec.arguments.joined(separator: "\n")
            for utterance in NotesFixtures.meeting() { #expect(!argv.contains(utterance.text)) }
        }
        // The retry is not byte for byte the first request: it adds the fixed reminder, text of Lintel's own.
        let (stdinOne, stdinTwo) = (Self.stdin(one), Self.stdin(two))
        #expect(!stdinOne.contains(WholeNotesPrompt.reminder))
        #expect(stdinTwo.hasPrefix(stdinOne))
        #expect(String(stdinTwo.dropFirst(stdinOne.count)) == Self.reminderBlock)
        #expect(try rig.record(id).provider == "claude-code")
        #expect(rig.llm.calls.isEmpty, "the built-in model was not used")
    }

    @Test func aRetryAfterAnotherModelWasChosenGetsNoProcess() async throws {
        let holder = Mutex<MeetingsSettings?>(nil)
        // The first answer is unusable, so the track would retry; the user picked another model of the provider by then.
        let process = CountingProviderProcess { _, _ in
            holder.withLock { $0 }?.setNotesProvider(NotesProviderSelection(provider: .claudeCode, model: "opus"))
            return ProviderFixtures.output(answer: "no format at all")
        }
        let rig = try NotesServiceRig(
            settings: ProviderFixtures.chosen, providerRunner: ProviderFixtures.runner(process))
        holder.withLock { $0 = rig.settings }
        await rig.start()
        let id = try await rig.addMeeting()
        rig.library.meetingReady(id)
        #expect(await rig.settle())

        #expect(rig.settings.notesProviderSelection?.model == "opus")
        #expect(process.contentRuns == 1, "this job keeps the model it started with and sends nothing under another")
        for spec in process.specs {
            #expect(spec.arguments.contains("sonnet"))
            #expect(!spec.arguments.contains("opus"))
        }
    }

    /// The other way the service writes the notes again by itself: a speaker was renamed while the job ran, the notes
    /// were stored `stale` and the meeting is queued once more. That request is read from the library again (it has the
    /// new name) and is asked about the choice again.
    @Test(arguments: [false, true])
    private func aRewriteQueuedByTheServiceFollowsTheChoiceAsItIsThen(choiceRemovedMeanwhile: Bool) async throws {
        let hold = Flag()
        let reached = Flag()
        let holder = Mutex<MeetingsSettings?>(nil)
        hold.set()
        let process = CountingProviderProcess { call, _ in
            if call == 1 {
                reached.set()
                while hold.isSet { try await Task.sleep(for: .milliseconds(2)) }
                if choiceRemovedMeanwhile { holder.withLock { $0 }?.clearNotesProvider() }
            }
            return ProviderFixtures.output(answer: ProviderFixtures.draft)
        }
        let rig = try NotesServiceRig(
            settings: ProviderFixtures.chosen, providerRunner: ProviderFixtures.runner(process))
        holder.withLock { $0 = rig.settings }
        await rig.start()
        let id = try await rig.addMeeting()
        rig.library.meetingReady(id)
        #expect(await reached.wait("the first provider process"))
        let speaker = try rig.speakerID(of: id, named: "Marek")
        try await rig.perform { try $0.renameSpeaker(speaker, label: "Marek Kowalski") }
        hold.clear()
        #expect(await rig.settle())

        if choiceRemovedMeanwhile {
            #expect(process.contentRuns == 1, "no second request once the provider is no longer chosen")
            #expect(try rig.record(id).provider == nil)
        } else {
            #expect(process.contentRuns == 2)
            let (one, two) = try (#require(process.specs.first), #require(process.specs.last))
            #expect(one.arguments == two.arguments)
            #expect(!Self.stdin(one).contains("Marek Kowalski"))
            #expect(Self.stdin(two).contains("Marek Kowalski"), "the rewrite carries the transcript as it is now")
            #expect(try rig.record(id).provider == "claude-code")
        }
    }
}
