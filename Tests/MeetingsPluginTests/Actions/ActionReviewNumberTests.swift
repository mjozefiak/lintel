import Foundation
import Testing

@testable import MeetingsPlugin

/// Finding 5 of the review of PR #396 and the "amounts and numbers in the title" rows of its probe table. A title with
/// a number that was not said drops the action.
@Suite struct ActionReviewNumberTests {
    struct Titled: Sendable, CustomTestStringConvertible {
        var line: String
        var title: String
        var testDescription: String { "\(line) \(title)" }

        init(_ line: String, _ title: String) {
            self.line = line
            self.title = title
        }
    }

    private func isKept(_ titled: Titled) -> Bool {
        ActionReviewLine.check(titled.line, title: titled.title) != nil
    }

    /// An amount 1,000 times too large, a part of a number, and the hour inside a clock phrase.
    @Test(arguments: [
        Titled("I'll send the offer for 50 euros.", "Offer for 50k"),
        Titled("I'll send the offer for 50 euros.", "Offer for 50M EUR"),
        Titled("I'll send the offer for 50 euros.", "Offer for 50 thousand"),
        Titled("The budget is 120 euros, I'll send it.", "Budget €120k"),
        Titled("Zapłacę 50 złotych zaliczki.", "Zaliczka 50tys zł"),
        Titled("Zapłacę 50 złotych zaliczki.", "Zaliczka 50 tys. zł"),
        Titled("I'll order 5 licences.", "Order 5k licences"),
        Titled("Wyślę ofertę na dwa i pół tysiąca złotych.", "Oferta 1000 zł"),
        Titled("Wyślę ofertę na dwa i pół tysiąca złotych.", "Oferta 2000 zł"),
        Titled("Wyślę pół miliona maili.", "Wysłać 1000000 maili"),
        Titled("Order a quarter million flyers, I'll do it.", "Order 1 000 000 flyers"),
        Titled("I'll quote 1,250 euros.", "Quote 250 euros"),
        Titled("I'll quote 3.5 percent.", "Quote 5%"),
        Titled("I'll quote three point five percent.", "Quote 5%"),
        Titled("Umówię demo wpół do trzeciej.", "Demo 3:00"),
        Titled("I'll set up the demo at quarter to nine.", "Demo 9:00"),
        Titled("I'll order twenty, five of them red.", "Order 25 chairs"),
        Titled("Zamówię sto krzeseł i dwadzieścia stołów.", "Zamówić 120 mebli"),
        Titled("Wyślę wycenę na dwanaście tysięcy trzysta.", "Wycena 12 000 zł"),
        Titled("Wyślę wycenę na dwanaście tysięcy trzysta.", "Wycena 300 zł"),
        // Amounts grouped with a space or a no-break space are one number.
        Titled("Wyślę fakturę na 12 500 złotych.", "Faktura 500 zł"),
        Titled("Wyślę fakturę na 12 500 złotych.", "Faktura 12 zł"),
        Titled("Wyślę fakturę na 12 500 złotych.", "Faktura 12 tys. zł"),
        Titled("Wyślę ofertę na 25 000 zł.", "Oferta 25 zł"),
        Titled("Wyślę ofertę na 1 250 zł.", "Oferta 250 zł"),
        Titled("Wyślę ofertę na 1\u{00A0}250 zł.", "Oferta 250 zł"),
        Titled("Wyślę fakturę na 12\u{202F}500 złotych.", "Faktura 500 zł"),
    ])
    func aNumberNobodySaidDropsTheAction(_ titled: Titled) {
        #expect(!isKept(titled))
    }

    @Test(arguments: [
        Titled("Wyślę ofertę na dwa i pół tysiąca złotych.", "Oferta 2500 zł"),
        Titled("I'll send the quote for two and a half thousand.", "Quote for 2500"),
        Titled("Wyślę pół miliona maili.", "Wysłać 500000 maili"),
        Titled("Order a quarter million flyers, I'll do it.", "Order 250 000 flyers"),
        Titled("I'll send the offer for 50k.", "Offer for 50 000"),
        Titled("I'll quote 1,250 euros.", "Quote 1250 euros"),
        Titled("Wyślę ofertę na półtora tysiąca.", "Oferta 1500"),
        Titled("Wyślę wycenę na dwanaście tysięcy trzysta.", "Wycena 12 300 zł"),
        Titled("Umówię demo o trzeciej.", "Demo o 15:00"),
        Titled("Spotkajmy się kwadrans na dziewiątą.", "Spotkanie 8:15"),
        Titled("Wyślę raport za pierwszy kwartał.", "Raport za Q1"),
        Titled("I'll send the report for the first quarter.", "Q1 report"),
        Titled("Wyślę raport za czwarty kwartał.", "Raport Q4"),
        Titled("Zrobię to w ciągu półtorej godziny.", "Plan na 1,5 godziny"),
        Titled("I'll order twenty five chairs.", "Order 25 chairs"),
        Titled("Wyślę trzydzieści procent zaliczki.", "Zaliczka 30%"),
        Titled("Wyślę dwie oferty.", "Wysłać 2 oferty"),
        Titled("I'll send the offer for 2 million.", "Offer for 2M"),
        Titled("Wyślę minus pięć procent.", "Rabat 5%"),
        Titled("I'll quote three point five percent.", "Quote 3.5%"),
        Titled("Wyślę fakturę na 12 500 złotych.", "Faktura 12 500 zł"),
        // Digits with a magnitude claim their product only.
        Titled("Wyślę ofertę na 25 000 zł.", "Oferta 25 tys. zł"),
        Titled("Wyślę ofertę na 25 000 zł.", "Oferta 25k zł"),
        Titled("Wyślę ofertę na 25 000 zł.", "Oferta 25 tysięcy zł"),
        Titled("Wyślę ofertę na 1\u{00A0}250 zł.", "Oferta 1250 zł"),
        // Two numbers with a space that groups nothing are still two.
        Titled("Pokój 3 20 osób, zarezerwuję.", "Pokój 3"),
        Titled("W 2027 500 osób zaprosimy.", "Plan 2027"),
    ])
    func aSaidNumberKeepsTheAction(_ titled: Titled) {
        #expect(isKept(titled))
    }

    /// The hour of "quarter towards nine" is eight.
    @Test func theHourAQuarterLeadsToIsNoTitleTime() {
        #expect(!isKept(Titled("Spotkajmy się kwadrans na dziewiątą.", "Spotkanie 9:00")))
    }

    /// Rows that drop the whole action although the meaning is there: a question for the owner (finding 13). As they
    /// are read now.
    @Test(arguments: [
        Titled("I'll order it for nineteen ninety-nine.", "Order for 19.99"),
        Titled("I'll get a quote for one fifty.", "Quote for 150"),
        Titled("Umówię demo o drugiej po południu.", "Demo o 14"),
        Titled("I'll set up the demo at fifteen hundred.", "Demo at 3 pm"),
        Titled("I'll send a dozen samples.", "Send 12 samples"),
        Titled("Wyślę oba raporty.", "Wysłać 2 raporty"),
        Titled("I'll send ten percent.", "Send 10%"),
    ])
    func actionsStillDroppedForTheirTitle(_ titled: Titled) {
        #expect(!isKept(titled))
    }

    /// The second scrub after the cut (a mutation that survived): a title cut through the speaker's own long link keeps
    /// no half of it.
    @Test func aLinkCutByTheTitleCapIsRemoved() {
        let link = "https://firma.example/" + String(repeating: "a", count: 200)
        let title = ActionReviewLine.check("Wyślę to, tu jest \(link)", title: "x,\(link)")?.title
        #expect(title == "x,")
    }
}
