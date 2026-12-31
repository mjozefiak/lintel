import Foundation
import Testing

@testable import MeetingsPlugin

/// Hours and numbers as they are said, checked against what the model writes in digits (PR #411).
@Suite struct ActionSpokenValuesTests {
    private func check(_ line: String, title: String = "Plan", time: String? = nil, timePhrase: String? = nil)
        -> ActionGuard.Proposal?
    {
        let meeting = ActionGuard.Meeting(
            date: ActionTestFixtures.day(2026, 12, 3),
            speakers: [ActionTestFixtures.speaker("colin", "Colin", isSelf: true, channel: .mic)],
            utterances: [ActionTestFixtures.utterance(1, "Colin", line)])
        return ActionReviewLine.taken(
            ActionGuard(meeting: meeting).check([
                ActionGuard.Proposal(
                    kind: .event, quote: line, speaker: "Colin", title: title, time: time, timePhrase: timePhrase)
            ]).kept.first?.proposal)
    }

    struct Hour: Sendable, CustomTestStringConvertible {
        var line: String
        var phrase: String
        var model: String
        var refused: String
        var testDescription: String { line }
    }

    /// The model's hour is one the phrase can mean, or the phrase's own hour takes its place; an ambiguous phrase with
    /// another hour is left empty.
    @Test(arguments: [
        Hour(line: "Umówię demo o trzeciej.", phrase: "o trzeciej", model: "16:00", refused: ""),
        Hour(line: "I'll set up the demo at three.", phrase: "at three", model: "16:00", refused: ""),
        Hour(line: "I'll set up the demo at half past seven.", phrase: "half past seven", model: "08:30", refused: ""),
        Hour(line: "Umówię demo o czternastej.", phrase: "o czternastej", model: "16:00", refused: "14:00"),
        Hour(line: "I'll set up the demo at 4 pm.", phrase: "at 4 pm", model: "17:00", refused: "16:00"),
    ])
    func anHourThePhraseDoesNotContainIsNotAccepted(_ hour: Hour) {
        let kept = check(hour.line, time: hour.model, timePhrase: hour.phrase)
        #expect(kept?.time == (hour.refused.isEmpty ? nil : hour.refused))
    }

    @Test(arguments: [
        "Quote for 160 loaves", "Quote for a hundred and sixty loaves", "Quote: 160",
    ])
    func aHundredAndSixtyIsOneNumber(_ title: String) {
        let line = "I'll get a quote for a hundred and sixty loaves over to her."
        #expect(check(line, title: title)?.title == title)
        #expect(check(line, title: "Quote for 60 loaves") == nil)
        #expect(check(line, title: "Quote for 100 loaves") == nil)
    }

    @Test func aPolishHundredAndSixtyIsOneNumber() {
        let line = "Wyślę jej wycenę na sto sześćdziesiąt bochenków."
        #expect(check(line, title: "Wycena na 160 bochenków") != nil)
        #expect(check(line, title: "Wycena na 60 bochenków") == nil)
    }

    struct SaidTime: Sendable, CustomTestStringConvertible {
        var line: String
        var phrase: String
        var time: String
        var title: String
        var testDescription: String { "\(phrase) \(title)" }
    }

    @Test(arguments: [
        SaidTime(line: "Quarter past eight?", phrase: "Quarter past eight", time: "08:15", title: "Rota at 8:15"),
        SaidTime(line: "Let's sit down at half past seven.", phrase: "half past seven", time: "07:30", title: "7:30"),
        SaidTime(line: "I'll book it at quarter to nine.", phrase: "quarter to nine", time: "08:45", title: "8:45"),
        SaidTime(line: "Umówię to kwadrans po ósmej.", phrase: "kwadrans po ósmej", time: "08:15", title: "O 8.15"),
        SaidTime(line: "Umówię to za kwadrans ósma.", phrase: "za kwadrans ósma", time: "07:45", title: "Na 7:45"),
        SaidTime(line: "Umówię to wpół do dziewiątej.", phrase: "wpół do dziewiątej", time: "20:30", title: "20:30"),
    ])
    func aSaidClockTimeIsReadRight(_ said: SaidTime) {
        let kept = check(said.line, title: said.title, time: said.time, timePhrase: said.phrase)
        #expect(kept?.time == said.time)
        // The title that writes the said time in digits keeps the action.
        #expect(kept?.title == said.title)
    }

    @Test(arguments: [
        ("Let's meet at quarter past eight.", "Meet at 8:30"), ("Let's meet at quarter past eight.", "Meet at 9:15"),
        ("Umówię to wpół do dziewiątej.", "Spotkanie 9:30"), ("Umówię to wpół do dziewiątej.", "Spotkanie o 9.30"),
        ("Let's meet at quarter past eight in the morning.", "Order 15 chairs"),
    ])
    func anotherTimeOrNumberIsStillRefused(_ line: String, _ title: String) {
        #expect(check(line, title: title) == nil)
    }

    /// Only the said time is taken out of a title, not the same digits inside another one.
    @Test func aSaidTimeInsideAnotherNumberStaysAsItIs() {
        let line = "Let's meet at quarter past eight in the morning, one hour."
        #expect(check(line, title: "8:15 not 18:15") == nil)
        #expect(check(line, title: "18:15 or 8:15") == nil)
        #expect(check(line, title: "8:15 and 8:15") != nil)
    }

    @Test func halfPastWithoutAnHourGivesNoTime() {
        #expect(check("I'll do it at half past.", time: "08:30", timePhrase: "half past")?.time == nil)
    }
}
