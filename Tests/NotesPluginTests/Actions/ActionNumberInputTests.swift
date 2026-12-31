import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// A number field sends what it shows: the whole text read the card's way, or no value at all.
struct ActionNumberInputTests {
    private let english = Locale(identifier: "en_GB")
    private let polish = Locale(identifier: "pl_PL")

    private func number(_ digits: String) throws -> ActionNumberInput {
        .number(try #require(Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX"))))
    }

    @Test("English: groups of three with a comma, a point before the fraction")
    func englishInput() throws {
        #expect(ActionNumberInput("48000", locale: english) == (try number("48000")))
        #expect(ActionNumberInput("4,800", locale: english) == (try number("4800")))
        #expect(ActionNumberInput("4,800.5", locale: english) == (try number("4800.5")))
        #expect(ActionNumberInput("0.25", locale: english) == (try number("0.25")))
        #expect(ActionNumberInput("-12", locale: english) == (try number("-12")))
        for text in ["12abc", "abc", "4,8", "48,00", "1,23,456", "4.8.0", "4.", ".5", "4 800", "1e3", "12 %"] {
            #expect(ActionNumberInput(text, locale: english) == .unreadable, "\(text)")
        }
    }

    @Test("Polish: groups with a space, a comma before the fraction")
    func polishInput() throws {
        #expect(ActionNumberInput("48000", locale: polish) == (try number("48000")))
        #expect(ActionNumberInput("48 000", locale: polish) == (try number("48000")))
        #expect(ActionNumberInput("48\u{00A0}000", locale: polish) == (try number("48000")))
        // A Polish comma is the decimal one, whatever it looks like in English.
        #expect(ActionNumberInput("4,800", locale: polish) == (try number("4.8")))
        #expect(ActionNumberInput("0,25", locale: polish) == (try number("0.25")))
        for text in ["12abc", "abc", "4.800", "4 80", "4,8,0", "4,", ",5", "zł 12"] {
            #expect(ActionNumberInput(text, locale: polish) == .unreadable, "\(text)")
        }
    }

    @Test("an empty field has no value, and unreadable text never keeps the old one")
    func values() throws {
        for locale in [english, polish] {
            #expect(ActionNumberInput("", locale: locale) == .empty)
            #expect(ActionNumberInput("  ", locale: locale) == .empty)
            #expect(ActionNumberInput("12abc", locale: locale).value == .empty)
            #expect(ActionNumberInput("", locale: locale).value == .empty)
            #expect(ActionNumberInput("12", locale: locale).value == .number(12))
        }
        #expect(ActionNumberInput(String(repeating: "9", count: 39), locale: english) == .unreadable)
    }

    @Test("what the card writes back reads as the same number")
    func roundTrip() throws {
        for locale in [english, polish] {
            var format = ActionFormatting()
            format.locale = locale
            for digits in ["48000", "4800.5", "0.1234567", "-3", "10000000"] {
                let expected = try number(digits)
                guard case .number(let value) = expected else { continue }
                #expect(ActionNumberInput(format.number(value), locale: locale) == expected, "\(digits)")
            }
        }
    }
}
