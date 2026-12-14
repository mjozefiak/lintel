import Foundation
import Testing

@testable import MeetingsPlugin

/// Findings 4 and 13 of the review of PR #396 and the clock rows of its probe table. The model's hour is beside the
/// phrase, as the guard gets it.
@Suite struct ActionReviewClockTests {
    typealias Said = ActionReviewLine.Said

    private func time(_ said: Said) -> String {
        ActionReviewLine.check(
            said.line, time: said.model.isEmpty ? nil : said.model, timePhrase: said.phrase)?.time ?? ""
    }

    /// "Kwadrans na dziewiątą" is 8:15 (the Polish meaning), also when the model says 9:00.
    @Test(arguments: [
        Said("Spotkajmy się kwadrans na dziewiątą.", "kwadrans na dziewiątą", "08:15", model: "08:15"),
        Said("Spotkajmy się kwadrans na dziewiątą rano.", "kwadrans na dziewiątą rano", "08:15", model: "08:15"),
        Said("Spotkajmy się kwadrans na piętnastą.", "kwadrans na piętnastą", "14:15", model: "14:15"),
        Said("Spotkajmy się trzy kwadranse na dziewiątą.", "trzy kwadranse na dziewiątą", "08:45", model: "08:45"),
    ])
    func aQuarterTowardsAnHour(_ said: Said) {
        #expect(time(said) == said.meant)
    }

    @Test(arguments: [
        Said("Spotkajmy się kwadrans na dziewiątą.", "kwadrans na dziewiątą", model: "09:00"),
        Said("Spotkajmy się kwadrans na dziewiątą rano.", "kwadrans na dziewiątą rano", model: "09:00"),
    ])
    func theHourItLeadsToIsNotTaken(_ said: Said) {
        #expect(["", "08:15"].contains(time(said)))
    }

    /// A visit of a quarter of an hour at nine: the time may stay empty, and is never 8:15.
    @Test func aVisitOfAQuarterHourIsNotReadAsAQuarterTowards() {
        for model in ["08:15", "09:00"] {
            let said = Said("Wpadnę na kwadrans na dziewiątą.", "na kwadrans na dziewiątą", model: model)
            #expect(time(said) != "08:15", "\(model)")
        }
    }

    /// "N to M" in digits is a range or unknown, never minutes before the hour.
    @Test(arguments: [
        Said("I'll book 5 to 6 pm.", "5 to 6 pm", "17:00", model: "17:00"),
        Said("I'll book 10 to 11 am.", "10 to 11 am", "10:00", model: "10:00"),
        Said("I'll book 3 to 4 pm.", "3 to 4 pm", "15:00", model: "15:00"),
        Said("I'll book 3-4 pm.", "3-4 pm", "15:00", model: "15:00"),
        Said("I'll book from 3 to 4 pm.", "from 3 to 4 pm", "15:00", model: "15:00"),
        Said("Zarezerwuję salę 14 do 15.", "14 do 15", "14:00", model: "14:00"),
        Said("Zarezerwuję salę 14-15.", "14-15", "14:00", model: "14:00"),
        Said("Zarezerwuję salę od 14 do 15.", "od 14 do 15", "14:00", model: "14:00"),
        Said("Demo jest o 15, zarezerwuję 14 do 15.", "14 do 15", "14:00", model: "14:00"),
        Said("I'll book 10 to 11 tomorrow.", "10 to 11", "10:00", model: "10:00"),
    ])
    func aRangeStartsAtItsFirstHour(_ said: Said) {
        #expect(time(said) == said.meant)
    }

    @Test func aRangeInWordsIsNotReadAsMinutesBefore() {
        let said = Said("I'll book ten to eleven in the morning.", "ten to eleven in the morning", model: "10:00")
        #expect(time(said) != "10:50")
    }

    /// Minutes under ten, a duration, and "after".
    @Test(arguments: [
        Said("Umówię nas o czternastej pięć.", "o czternastej pięć", "14:05", model: "14:05"),
        Said("Umówię nas o czternastej zero pięć.", "o czternastej zero pięć", "14:05", model: "14:05"),
        Said("Umówię nas o czternastej osiem.", "o czternastej osiem", "14:08", model: "14:08"),
        Said("I'll set it for two oh five pm.", "two oh five pm", "14:05", model: "14:05"),
        Said("I'll set it up at two oh five pm.", "at two oh five pm", "14:05", model: "14:05"),
        Said("Zadzwonię na 15 minut.", "na 15 minut", model: "15:00"),
        Said("Umówię nas na 2 godziny.", "na 2 godziny", model: "14:00"),
        Said("I'll block about two hours.", "about two hours", model: "14:00"),
        Said("I'll call an hour after three pm.", "three pm", model: "15:00"),
        Said("Umówię nas godzinę przed czternastą.", "czternastą", model: "13:00"),
    ])
    func minutesAndDurations(_ said: Said) {
        #expect(["", said.meant].contains(time(said)))
    }

    /// Finding 13: a number of minutes is no second hour, and "8 rano" says its hour.
    @Test(arguments: [
        Said("Umówię nas o 10 na 30 minut.", "o 10", "10:00", model: "10:00"),
        Said("Umówię nas o 10 na 15 minut.", "o 10", "10:00", model: "10:00"),
        Said("Umówię nas jutro 8 rano.", "8 rano", "08:00", model: "08:00"),
    ])
    func timesThatWereLost(_ said: Said) {
        #expect(time(said) == said.meant)
    }

    /// The rows of the probe table that were right, and stay so.
    @Test(arguments: [
        Said("Umówię nas o ósmej rano.", "o ósmej rano", "08:00"),
        Said("Umówię nas za pięć dziewiąta.", "za pięć dziewiąta", "08:55", model: "08:55"),
        Said("Umówię nas na szesnastą trzydzieści.", "na szesnastą trzydzieści", "16:30", model: "16:30"),
        Said("Umówię nas w południe.", "w południe", "12:00", model: "12:00"),
        Said("Umówię nas o drugiej, może trzeciej.", "o drugiej", model: "14:00"),
        Said("Umówię nas o trzeciej po południu.", "o trzeciej", "15:00"),
        Said("I'll call at seven in the evening.", "at seven", "19:00", model: "19:00"),
        Said("I'll call you at 6 tonight.", "at 6", "18:00", model: "18:00"),
        Said("I'll call at noon.", "at noon", "12:00", model: "12:00"),
        Said("Umówię nas o 9.", "o 9", "09:00", model: "09:00"),
        Said("Umówię nas o 8 wieczorem.", "o 8 wieczorem", "20:00"),
        Said("Umówię nas na 14.30.", "na 14.30", "14:30"),
        Said("Umówię nas na ósmą piętnaście.", "na ósmą piętnaście", "08:15", model: "08:15"),
    ])
    func whatWasRightStaysRight(_ said: Said) {
        #expect(time(said) == said.meant)
    }

    /// Rows whose value is lost: empty is fine, another time is not.
    @Test(arguments: [
        Said("I'll call at quarter till nine.", "quarter till nine", "08:45", model: "08:45"),
        Said("I'll call at ten till nine in the morning.", "ten till nine in the morning", "08:50", model: "08:50"),
        Said("I'll call at half eight.", "half eight", "07:30", model: "07:30"),
        Said("Umówię nas o pół dziewiątej.", "o pół dziewiątej", "08:30", model: "08:30"),
        Said("Umówię nas pięć po ósmej.", "pięć po ósmej", "08:05", model: "08:05"),
        Said("I'll call five after eight.", "five after eight", "08:05", model: "08:05"),
    ])
    func aLostValueIsEmptyNotWrong(_ said: Said) {
        #expect(["", said.meant].contains(time(said)))
    }

    /// A second hour offered in place of the first leaves the time open.
    @Test(arguments: [
        Said("I'll call at 2, maybe 3.", "at 2", model: "14:00"),
        Said("I'll call at nine or ten.", "at nine", model: "09:00"),
    ])
    func anotherHourOfferedLeavesItOpen(_ said: Said) {
        #expect(time(said) == said.meant)
    }

    /// A number that counts something after the hour is neither its minutes nor another hour.
    @Test(arguments: [
        Said("Spotkanie o dziesiątej dwie osoby.", "o dziesiątej", "10:00", model: "10:00"),
        Said("I'll call at three, maybe two people join.", "at three", "15:00", model: "15:00"),
        Said("Widzimy się o 12 godzinie.", "o 12", "12:00", model: "12:00"),
    ])
    func aCountAfterTheHourIsNoMinuteAndNoHour(_ said: Said) {
        #expect(time(said) == said.meant)
    }

    /// A row the review calls debatable: as it is read now.
    @Test(arguments: [
        // Whose 3 pm is not said.
        Said("Call at 3 pm your time, 9 am mine.", "at 3 pm", "15:00", model: "15:00")
    ])
    func knownLimits(_ said: Said) {
        #expect(time(said) == said.meant)
    }

    /// "am" and "pm" words together say nothing, and an hour of the afternoon has no morning (a mutation that
    /// survived).
    @Test func morningAndAfternoonTogetherCancel() {
        #expect(ActionDateResolver.clock("o trzeciej rano i po południu") == [180, 900])
        #expect(ActionDateResolver.clock("14:00 rano") == [])
    }
}
