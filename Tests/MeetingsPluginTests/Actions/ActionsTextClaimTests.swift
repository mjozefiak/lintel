import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// L0, 2026-12-18: Lintel adds no files, and the other actions of an answer are only proposals.
@Suite struct ActionsTextClaimTests {
    @Test(arguments: [
        "W załączeniu nowy cennik.", "Cennik jest w załączniku.", "Załączam cennik.", "Załączony plik ma nowe ceny.",
        "Dołączam cennik.", "Przesyłam ofertę dla Wrocławia.", "Please find the price list attached.",
        "I've attached the plan.", "The report is enclosed.", "Here is the new price list.", "Here's the offer.",
        "I'm sending the draft.",
    ])
    func aFileSaidToBeWithTheMailIsAClaim(text: String) {
        #expect(ActionTextClaim.found(in: ["", text], kind: .mail).contains(.attachment))
        #expect(ActionTextClaim.found(in: ["", text], kind: .message).contains(.attachment))
    }

    /// Forms the review of #550 found missing.
    @Test(arguments: [
        "W załącznikach znajdziesz cennik i umowę.", "Załącznik: cennik.", "Załączniki: cennik, umowa.",
        "See the attachment.", "Please see my attachments.", "Attachment: price list.", "I attach the price list.",
        "We attach the signed contract.", "We are sending the offer.", "We're attaching the plan.",
    ])
    func moreFormsOfAFileWithTheMailAreAClaim(text: String) {
        #expect(ActionTextClaim.found(in: ["", text], kind: .mail).contains(.attachment))
        #expect(ActionTextClaim.found(in: ["", text], kind: .message).contains(.attachment))
    }

    @Test(arguments: [
        "Oferta jest już wysłana.", "Zaproszenie jest wysłane.", "Umowy są przesłane.", "Ticket jest już założony.",
        "The invite was sent.", "The documents were forwarded on Monday.", "The room was already booked.",
        "We sent the invite.", "We also created the task.",
    ])
    func moreFormsOfADoneActionAreAClaim(text: String) {
        #expect(ActionTextClaim.found(in: ["", text], kind: .mail).contains(.done))
    }

    /// Near misses that stay `ready`.
    @Test(arguments: [
        "Wyślę załącznik w piątek.", "Prześlę załączniki jutro.", "Oferta jest gotowa do wysłania.",
        "Zaproszenie ma być wysłane w piątek.", "Na wtorek są zaplanowane warsztaty.",
        "I attach great importance to deadlines.", "We will send the invite.", "We can send it tomorrow.",
        "The invite will be sent.", "The office was opened in May.", "We send the report every Friday.",
        "Let's talk about attachments.",
    ])
    func theNearMissesAreNoClaim(text: String) {
        #expect(ActionTextClaim.found(in: ["", text], kind: .mail).isEmpty)
    }

    @Test(arguments: [
        "Zaproszenie na szkolenie. Dołączy cały zespół.", "Notatki, które Michał chce dołączyć do raportu.",
        "Dołączam do zespołu od marca.", "Dołączam się do prośby.", "Przesyłam pozdrowienia.",
        "Wyślę cennik w piątek.", "I'll send the price list on Friday.", "We talked about the attachment rules.",
        "I will be sending the offer.",
    ])
    func aFutureSentenceAndAWordAboutPeopleAreNoClaim(text: String) {
        #expect(ActionTextClaim.found(in: ["", text], kind: .mail).isEmpty)
    }

    /// A task names a file to work on; it carries none.
    @Test func aTaskThatSendsAFileIsNoClaim() {
        #expect(ActionTextClaim.found(in: ["Przesyłam ofertę"], kind: .task).isEmpty)
    }

    @Test(arguments: [
        "Wysłałam też zaproszenie.", "Wysłaliśmy ofertę wczoraj.", "Założyłem ticket.", "Umówiłam spotkanie.",
        "Zaproszenie zostało już wysłane.", "I've also sent you an invite.", "I filed the ticket.",
        "I have already booked the room.", "We've created the task.", "The invite has been sent.",
    ])
    func anActionSaidToBeDoneIsAClaim(text: String) {
        #expect(ActionTextClaim.found(in: ["", text], kind: .mail).contains(.done))
    }

    @Test(arguments: [
        "Wyślę też zaproszenie.", "Założę ticket.", "Tak jak się umówiliśmy, wyślę ofertę.",
        "Umówiliśmy się na piątek.", "I'll also send an invite.", "I will file the ticket.",
        "Tomek sent the report last week.", "The invite should be sent on Monday.",
    ])
    func aPlanOrAnAgreementIsNotDone(text: String) {
        #expect(!ActionTextClaim.found(in: ["", text], kind: .mail).contains(.done))
    }

    // MARK: The file's name

    private func name(_ claimed: String, _ line: String, _ quote: String) -> String? {
        let words = ActionText.tokens(line)
        let wanted = ActionText.tokens(quote)
        let position = words.indices.first { words[$0...].starts(with: wanted) } ?? 0
        return ActionAttachment.confirmed(claimed, line: line, position: position, length: wanted.count)
    }

    @Test func theNameIsTheWordsOfTheSentenceOfTheQuote() {
        let line = "Dobra. Wyślę Tomkowi Nowy Cennik jeszcze dziś. Potem raport."
        #expect(name("nowy cennik", line, "Wyślę Tomkowi") == "Nowy Cennik")
        // A word of another sentence, and words nobody said.
        #expect(name("raport", line, "Wyślę Tomkowi") == nil)
        #expect(name("oferta", line, "Wyślę Tomkowi") == nil)
        #expect(name("", line, "Wyślę Tomkowi") == nil)
    }

    @Test func aStopInsideAWordEndsNoSentence() {
        #expect(name("raport.pdf", "I'll send raport.pdf to Tomek.", "I'll send") == "raport.pdf")
        #expect(name("Tomek", "I'll send version 17.4 to Tomek.", "I'll send") == "Tomek")
    }

    @Test(arguments: [
        "https://example.com/plan", "www.example.com", "example.com", "/var/plans/plan", #"C:\plans\plan"#,
        "tomek@example.com",
    ])
    func aPathALinkOrAnAddressIsNeverAName(text: String) {
        #expect(name(text, "I'll send \(text) to Tomek.", "I'll send") == nil)
    }

    // MARK: On a card

    private typealias Fixture = PipelineFixtures

    private func outcome(
        _ lines: [String], _ actions: [[String: Any]]
    ) throws -> ActionsPipeline.Outcome {
        try Fixture.pipeline(lines.map { (Fixture.marta, $0) }).detect([Fixture.answer(actions)])
    }

    private func mail(_ quote: String, _ more: [String: Any]) -> [String: Any] {
        Fixture.action(
            "mail", "google", quote, title: "Cennik", ["to": ["Tomek"]].merging(more) { $1 })
    }

    @Test func aCardWithAClaimAsksAndIsCounted() throws {
        let outcome = try outcome(
            ["Wyślę Tomkowi cennik."],
            [mail("Wyślę Tomkowi cennik", ["text": "W załączeniu cennik. Wysłałam też zaproszenie."])])
        let card = try #require(outcome.actions.first)
        #expect(card.content.readiness == .needsYou)
        #expect(card.value("body") == .longText("W załączeniu cennik. Wysłałam też zaproszenie."))
        #expect(outcome.counts.attachmentClaims == 1 && outcome.counts.doneClaims == 1)
        #expect(outcome.counts.attachments == 0 && !card.content.flags.needsFile)
    }

    @Test func aFileWithItsNameIsOnTheCard() throws {
        let outcome = try outcome(
            ["Wyślę Tomkowi nowy cennik."], [mail("Wyślę Tomkowi nowy cennik", ["file": "nowy cennik"])])
        let card = try #require(outcome.actions.first)
        #expect(card.content.flags.needsFile && card.content.flags.fileName == "nowy cennik")
        #expect(card.content.readiness == .ready)
        #expect(outcome.counts.attachments == 1)
    }

    @Test(arguments: ["", "umowa", "https://example.com/cennik"])
    func aFileTheSentenceDoesNotNameHasNoName(claimed: String) throws {
        let outcome = try outcome(["Wyślę Tomkowi cennik."], [mail("Wyślę Tomkowi cennik", ["file": claimed])])
        let flags = try #require(outcome.actions.first).content.flags
        #expect(flags.needsFile && flags.fileName == nil)
    }

    @Test func nullAndAWrongTypeSayNoFile() throws {
        for value: Any in [NSNull(), true, 4] {
            let outcome = try outcome(["Wyślę Tomkowi cennik."], [mail("Wyślę Tomkowi cennik", ["file": value])])
            #expect(try #require(outcome.actions.first).content.flags.needsFile == false)
        }
    }

    /// Two mentions make one card: the file of the earlier one stays, with its name.
    @Test func aMergedCardKeepsTheFile() throws {
        let outcome = try outcome(
            ["Wyślę Tomkowi nowy cennik.", "Tomku, wyślę ci go w piątek."],
            [
                mail("Wyślę Tomkowi nowy cennik", ["file": "nowy cennik"]),
                mail("Tomku, wyślę ci go w piątek", ["file": ""]),
            ])
        #expect(outcome.actions.count == 1)
        #expect(try #require(outcome.actions.first).content.flags.fileName == "nowy cennik")
    }

    @Test func theFlagsReadWhatTheyStored() throws {
        let flags = ActionFlags(needsFile: true, fileName: "nowy cennik")
        #expect(try JSONDecoder().decode(ActionFlags.self, from: JSONEncoder().encode(flags)) == flags)
        let old = Data(#"{"conditional":true}"#.utf8)
        #expect(try JSONDecoder().decode(ActionFlags.self, from: old) == ActionFlags(conditional: true))
    }

    // MARK: The settings

    @Test @MainActor func theSettingsOfTheWriter() throws {
        let harness = try MeetingsHarness()
        let settings = MeetingsSettings(harness.context.settings, physicalMemory: 64 << 30)
        #expect(settings.actionsWriterChoice == .none && !settings.actionsWriterAsked)
        #expect(settings.actionsServerURL == nil && settings.actionsModel == LLMModelCatalog.actionsModel)
        #expect(settings.canRunActionsModel)
        #expect(!MeetingsSettings(harness.context.settings, physicalMemory: 32 << 30).canRunActionsModel)

        settings.setActionsWriterChoice(.server)
        #expect(harness.context.settings.string("actionsWriter") == "server")
        settings.setActionsWriterChoice(.claude)
        #expect(settings.actionsWriterChoice == .claude)
        settings.setActionsWriterChoice(.none)
        #expect(harness.context.settings.string("actionsWriter") == nil)
        harness.context.settings.set("anything", for: "actionsWriter")
        #expect(settings.actionsWriterChoice == .none)

        #expect(settings.setActionsServerURL("http://localhost:11434"))
        #expect(settings.actionsServerURL != nil)
        // A refused address changes nothing; empty text removes it.
        #expect(!settings.setActionsServerURL("https://example.com") && settings.actionsServerURL != nil)
        #expect(settings.setActionsServerURL("  ") && settings.actionsServerURL == nil)

        harness.context.settings.set("some-other-model", for: "actionsModel")
        #expect(settings.actionsModel == LLMModelCatalog.actionsModel)
        settings.setActionsWriterAsked()
        #expect(settings.actionsWriterAsked)
    }
}
