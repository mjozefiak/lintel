import Foundation
import LintelKit
import LintelUI
import Testing

@testable import MeetingsPlugin

/// The consent for "Claude for actions only" against the request itself: every field of Lintel's text has one item of
/// the list, every item but `claudeProgram` has a field, and the text holds nothing else. When one of these fails,
/// change the list or the request, not the test alone. What the Claude program adds cannot run here: the runner's
/// switches are held by `ProviderProcessTests`, the rest is measured with `scripts/provider-canary`.
@Suite struct ActionsConsentTextTests {
    private typealias Item = ActionsClaudeConsent.Item

    /// One field of the request: the item that names it, a change of that field alone and the words the change puts
    /// into the request.
    private struct Field: Sendable {
        let name: String
        let item: ActionsClaudeConsent.Item
        let change: @Sendable (inout ActionsPrompt.Meeting) -> Void
        let marker: String
    }

    private static let fields: [Field] = [
        Field(
            name: "startedAt", item: .days,
            change: { $0.startedAt = Date(timeIntervalSince1970: 1_935_921_600) }, marker: "2031-05-07"),
        // The zone itself is not sent; it decides which day the meeting was.
        Field(
            name: "timeZone", item: .days,
            change: { $0.timeZone = TimeZone(identifier: "Pacific/Pago_Pago") ?? .gmt },
            marker: "2026-12-08 (Tuesday)"),
        Field(name: "speakerLabel", item: .ownName, change: { $0.speakerLabel = "Zofia" }, marker: "is \"Zofia\""),
        Field(name: "language", item: .language, change: { $0.language = .english }, marker: "Language: English"),
        Field(name: "tasks", item: .tasks, change: { $0.tasks = ["Kupić krzesła"] }, marker: "1. Kupić krzesła"),
        Field(
            name: "targets", item: .apps,
            change: { $0.targets = [ActionsFixtures.native("hubspot", "HubSpot", .task).promptTarget] },
            marker: "- hubspot — HubSpot: task"),
        Field(
            name: "utterances", item: .transcript,
            change: { $0.utterances = [NotesUtterance(startMs: 65_000, speaker: "Ola", text: "Nowe zdanie")] },
            marker: "[01:05] Ola: Nowe zdanie"),
    ]

    private static var meeting: ActionsPrompt.Meeting {
        ActionsPrompt.Meeting(
            startedAt: PipelineFixtures.started, timeZone: PipelineFixtures.warsaw, speakerLabel: "Marta",
            language: .polish, tasks: ["Zamówić krzesła"],
            targets: [ActionsFixtures.native("jira", "Jira", .task).promptTarget],
            utterances: [NotesUtterance(startMs: 0, speaker: "Tomek", text: "Wyślę ofertę")])
    }

    /// Settings → Meetings and the meeting's Actions tab: one view says what goes to Claude, and the tab has no
    /// words of its own for it. The line about the Claude program is the one of the other Claude consents.
    @Test func bothScreensShowTheOneConsent() throws {
        #expect(Item.claudeProgram.text.key == ClaudeProgramDisclosure.text.key)
        let sources = TestPaths.repoRoot.appending(path: "Sources", directoryHint: .isDirectory)
        for screen in [
            "MeetingsPlugin/UI/MeetingActionsSettings.swift", "NotesPlugin/UI/Actions/ActionsTabView.swift",
        ] {
            let text = try String(contentsOf: sources.appending(path: screen), encoding: .utf8)
            #expect(text.contains("ActionsClaudeConsent("), "\(screen)")
        }
        let catalog = try String(
            contentsOf: TestPaths.repoRoot.appending(path: "Resources/Localizable.xcstrings"), encoding: .utf8)
        for gone in ["actions.writer.consentText", "actions.writer.consentTitle", "actions.writer.weakText"] {
            #expect(!catalog.contains(gone), "a second text of the consent: \(gone)")
        }
        #expect(!catalog.contains("Your notes stay on this Mac either way"), "the tasks of the notes are sent")
    }

    @Test func everyFieldHasOneItemAndEveryItemHasAField() {
        let sent = Mirror(reflecting: Self.meeting).children.compactMap(\.label)
        #expect(Self.fields.map(\.name).sorted() == sent.sorted(), "a field without an item, or an item's field gone")
        #expect(
            Set(Self.fields.map(\.item)) == Set(Item.allCases).subtracting([.claudeProgram]),
            "an item of the list that no field stands behind")
    }

    @Test func eachFieldIsInTheRequest() {
        let base = ActionsPrompt.userText(Self.meeting)
        for field in Self.fields {
            var changed = Self.meeting
            field.change(&changed)
            #expect(!base.contains(field.marker), "\(field.name)")
            #expect(ActionsPrompt.userText(changed).contains(field.marker), "\(field.name)")
        }
    }

    /// Line for line: anything added to the request fails here, also what comes from no field of `Meeting`.
    @Test func theRequestHoldsNothingElse() throws {
        let calendar = ActionsPrompt.calendarLine(PipelineFixtures.started, in: PipelineFixtures.warsaw)
        let expected = [
            "Meeting date: 2026-12-09 (Wednesday). The user is \"Marta\". Language: Polish.",
            "Calendar: \(calendar)",
            "Tasks:", "<tasks>", "1. Zamówić krzesła", "</tasks>",
            "Targets:", "- jira — Jira: task",
            "<transcript>", "[00:00] Tomek: Wyślę ofertę", "</transcript>",
        ]
        #expect(ActionsPrompt.userText(Self.meeting) == expected.joined(separator: "\n"))
        #expect(calendar.hasPrefix("2026-12-09 Wednesday (meeting day), "))
        // Dates only: the meeting day and the days after it, each a date and its weekday.
        let days = calendar.components(separatedBy: ", ")
        #expect(days.count == ActionsPrompt.calendarDays)
        let dateOnly = /\d{4}-\d{2}-\d{2} [A-Za-z]+day( \(meeting day\))?/
        for day in days {
            #expect(try dateOnly.wholeMatch(in: day) != nil, "\(day)")
        }
        let messages = ActionsPrompt.messages(Self.meeting)
        #expect(messages.map(\.role) == ["system", "user"])
    }

    /// The other message is Lintel's own instructions; only which apps are task trackers changes it.
    @Test func theInstructionsCarryNothingOfTheMeeting() {
        let base = ActionsPrompt.messages(Self.meeting)[0].content
        for field in Self.fields where field.name != "targets" {
            var changed = Self.meeting
            field.change(&changed)
            #expect(ActionsPrompt.messages(changed)[0].content == base, "\(field.name)")
        }
    }

    @Test func atMostTwentyTasksAreSent() {
        var meeting = Self.meeting
        meeting.tasks = (1...25).map { "Zadanie \($0)" }
        let request = ActionsPrompt.userText(meeting)
        #expect(request.contains("\n20. Zadanie 20\n"))
        #expect(!request.contains("Zadanie 21"))
    }

    /// The list says "Which name in the transcript is yours": in a meeting where no voice is marked as the user's, only
    /// the words of the name that were said leave the Mac.
    @Test(arguments: [
        ("Dobrze, Marta, dzięki.", "Marta"), ("Wyślę to Marcie.", "Marta"),
        ("Marta Testowa to wyśle.", "Marta Testowa"),
        ("Marek i Martyna już wiedzą.", SpeakerLabels.me), ("Wyślę ofertę.", SpeakerLabels.me),
    ])
    func aNameThatWasNotSaidIsNotSent(_ line: String, _ sent: String) {
        let speakers = [
            MeetingDocument.Speaker(id: 1, label: "Mówca 1", isSelf: false, channel: .mic),
            MeetingDocument.Speaker(id: 2, label: "Mówca 2", isSelf: false, channel: .mic),
        ]
        let document = PipelineFixtures.document([(1, line), (2, "Super.")], speakers: speakers)
        let request = PipelineFixtures.pipeline(document, selfName: "Marta Testowa").messages()[1].content
        #expect(request.contains("The user is \"\(sent)\"."))
    }

    /// An ordinary word that is also a form of a name sends neither the name nor the surname.
    @Test(arguments: [
        ("Ale mam pytanie.", "Ala Testowa"), ("Oni mają nową wersję.", "Maja Testowa"),
        ("Oni idą z nią do klienta.", "Ola Ida"), ("Strona jest jeszcze mała.", "Piotr Mały"),
        ("Wyślę nową ofertę.", "Adam Nowy"),
    ])
    func anOrdinaryWordIsNotTheName(_ line: String, _ name: String) {
        let speakers = [
            MeetingDocument.Speaker(id: 1, label: "Mówca 1", isSelf: false, channel: .mic),
            MeetingDocument.Speaker(id: 2, label: "Mówca 2", isSelf: false, channel: .mic),
        ]
        let document = PipelineFixtures.document([(1, line), (2, "Super.")], speakers: speakers)
        let request = PipelineFixtures.pipeline(document, selfName: name).messages()[1].content
        #expect(request.contains("The user is \"\(SpeakerLabels.me)\"."))
    }

    /// The user's track is marked but stayed silent: the same rule holds for its label.
    @Test func theLabelOfASilentUserIsNotSent() {
        let document = PipelineFixtures.document([(PipelineFixtures.tomek, "Wyślę ofertę.")])
        let request = PipelineFixtures.pipeline(document, selfName: "Marta").messages().map(\.content).joined()
        #expect(!request.contains("Marta"))
    }

    /// What the line under the list says stays on this Mac. The audio is no part of a text request.
    @Test func theTitleAndTheRestOfTheNotesAreNotSent() {
        var document = PipelineFixtures.document(
            [(PipelineFixtures.marta, "Wyślę ofertę kwartalną"), (PipelineFixtures.tomek, "Dobrze.")],
            notes: "Streszczenie zostaje\n\n## Decyzje\n\n- Decyzja zostaje\n\n## Zadania\n\n- [ ] Zamówić krzesła\n")
        document.title = "Tytuł zostaje"
        let request = PipelineFixtures.pipeline(document).messages().map(\.content).joined(separator: "\n")
        #expect(request.contains("Wyślę ofertę kwartalną"))
        #expect(request.contains("1. Zamówić krzesła"))
        for kept in ["Streszczenie zostaje", "Decyzja zostaje", "Tytuł zostaje"] {
            #expect(!request.contains(kept), "\(kept)")
        }
    }

    /// The words by which each item names its field, in both languages.
    private static func words(_ item: Item, _ language: String) -> [String] {
        let later = ActionsPrompt.calendarDays - 1
        let both: [String: [String]] =
            switch item {
            case .transcript: ["en": ["transcript", "time", "speaker"], "pl": ["Transkrypt", "czasem", "mówcy"]]
            case .ownName: ["en": ["name", "yours"], "pl": ["imię", "Twoje"]]
            case .tasks:
                ["en": ["tasks", "\(ActionsPrompt.maxTasks)"], "pl": ["Zadania", "\(ActionsPrompt.maxTasks)"]]
            case .days:
                [
                    "en": ["meeting date", "next \(later) days", "nothing from your calendar"],
                    "pl": ["Data spotkania", "kolejnych \(later) dni", "nic z Twojego kalendarza"],
                ]
            case .language: ["en": ["language"], "pl": ["Język"]]
            case .apps: ["en": ["apps", "mail app", "Calendar"], "pl": ["aplikacji", "pocztowego", "Kalendarza"]]
            case .claudeProgram:
                [
                    "en": [
                        "can’t be turned off", "email", "account", "installation", "session", "version", "system",
                        "processor",
                        "older than 2.1.353", "shell", "date", "temporary folder",
                    ],
                    "pl": [
                        "nie da się", "e-mail", "konta", "instalacji", "sesji", "wersję", "system", "procesor",
                        "starsze niż 2.1.353", "powłokę", "datę", "folderu tymczasowego",
                    ],
                ]
            }
        return both[language] ?? []
    }

    @Test(arguments: ["en", "pl"]) func theListNamesEachField(_ language: String) throws {
        for item in Item.allCases {
            let text = try Self.text(item.text.key, language)
            let words = Self.words(item, language)
            #expect(!words.isEmpty)
            for word in words {
                #expect(text.contains(word), "\(language) \(item): \(word)")
            }
        }
    }

    @Test(arguments: ["en", "pl"]) func theShortTextAgreesWithTheList(_ language: String) throws {
        let summary = try Self.text(ActionsClaudeConsent.summary.key, language)
        let stays = try Self.text(ActionsClaudeConsent.staysOnThisMac.key, language)
        let named =
            language == "en"
            ? ["transcript", "speaker names", "tasks from your notes", "Anthropic", "consent"]
            : ["Transkrypt", "imiona mówców", "zadania z notatek", "Anthropic", "zgodę"]
        for word in named {
            #expect(summary.contains(word), "\(language): \(word)")
        }
        let kept = language == "en" ? ["audio", "title", "notes"] : ["dźwięk", "tytuł", "notatek"]
        for word in kept {
            #expect(stays.contains(word), "\(language): \(word)")
        }
        // The note tasks do leave, so no sentence says the notes stay.
        #expect(!summary.localizedCaseInsensitiveContains(language == "en" ? "notes stay" : "notatki zostają"))
        _ = try Self.text(ActionsClaudeConsent.title.key, language)
        _ = try Self.text(ActionsClaudeConsent.disclosure.key, language)
    }

    /// The list at the choice of Claude for the notes and the list of the actions' own consent are one source, so
    /// both say what leaves (`ActionsNotesConsentTests` holds when the notes one shows it).
    @Test func theNotesListShowsTheSameItems() throws {
        #expect(ProviderDetailsList.actionItems == Item.allCases.filter { $0 != .claudeProgram })
        let source = try String(
            contentsOf: TestPaths.repoRoot.appending(path: "Sources/MeetingsPlugin/Notes/ProviderChoiceViews.swift"),
            encoding: .utf8)
        #expect(source.contains("ForEach(Self.actionItems"))
        #expect(source.contains("resourceBullet(ClaudeProgramDisclosure.text)"))
    }

    /// The second question about a taken back promise is off and sends nothing. It asks with lines of the first request
    /// and the cards of Claude's own answer; turning it on needs both consents looked at again.
    @Test func noSecondQuestionIsAskedOfTheUsersMac() {
        #expect(!ActionWithdrawalAsk.isEnabled)
    }

    /// The sentence about the second question is in both lists only while the switch is on, with the number the code
    /// stops at (LIN-54). It says what leaves, so it is there exactly when the question can be asked.
    @Test func theSecondQuestionIsSaidOnlyWhileItIsOn() throws {
        #expect(ActionsClaudeConsent.secondQuestionPoints(isEnabled: false).isEmpty)
        let points = ActionsClaudeConsent.secondQuestionPoints(isEnabled: true).map(\.key)
        #expect(points == [ActionsClaudeConsent.secondQuestion.key])
        #expect(ActionsSecondQuestion.isEnabled == ActionWithdrawalAsk.isEnabled)
        #expect(ProviderDetailsList().sendsSecondQuestion == ActionsSecondQuestion.isEnabled)
        for language in ["en", "pl"] {
            let text = try Self.text(ActionsClaudeConsent.secondQuestion.key, language)
            #expect(text.contains(" \(ActionWithdrawalCheck.maxAsked) "), "\(language)")
        }
        for file in [
            "Sources/LintelUI/Components/ActionsClaudeConsent.swift",
            "Sources/MeetingsPlugin/Notes/ProviderChoiceViews.swift",
        ] {
            let source = try String(contentsOf: TestPaths.repoRoot.appending(path: file), encoding: .utf8)
            #expect(source.contains("secondQuestionPoints(isEnabled: "), "\(file)")
        }
    }

    /// The words are in one place: Settings shows the shared view and writes no consent of its own.
    @Test func settingsShowTheSharedView() throws {
        let source = try String(
            contentsOf: TestPaths.repoRoot.appending(path: "Sources/MeetingsPlugin/UI/MeetingActionsSettings.swift"),
            encoding: .utf8)
        #expect(source.contains("ActionsClaudeConsent("))
        #expect(!source.contains("Anthropic, "))
        #expect(!source.localizedCaseInsensitiveContains("your notes stay on this Mac"))
    }

    private static func text(_ key: String, _ language: String) throws -> String {
        let url = TestPaths.repoRoot.appending(path: "Resources/Localizable.xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let entry = (catalog?["strings"] as? [String: Any])?[key] as? [String: Any]
        let localization = (entry?["localizations"] as? [String: Any])?[language] as? [String: Any]
        return try #require((localization?["stringUnit"] as? [String: Any])?["value"] as? String, "\(key)")
    }
}
