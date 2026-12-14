import Foundation

/// The lengths of time said in a line, in minutes: "30 minut", "trzydzieści minut", "godzinę", "półtorej godziny",
/// "an hour and a half". They confirm the length a model gave an event and never choose one, so a form that is missing
/// here only leaves the end of the event to the user. Pure.
enum ActionDuration {
    private static let minutes: Set<String> = ["minut", "minuty", "minute", "minutes", "min"]
    private static let hours: Set<String> = ["godzine", "godzina", "godziny", "godzin", "hour", "hours"]
    /// These say one hour without a number: "zajmie godzinę", "godzina wystarczy", "an hour".
    private static let oneHour: Set<String> = ["godzine", "godzina", "hour"]

    /// `words`: the folded words of one line (`ActionText.folded`).
    static func said(in words: [String]) -> Set<Int> {
        func word(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }
        /// The number that ends before `index`, with its tens: "45", "forty five".
        func number(before index: Int) -> Int? {
            guard let value = Int(word(index - 1)) ?? ActionText.cardinal(word(index - 1)), value > 0 else {
                return nil
            }
            if value < 10, let tens = ActionText.cardinal(word(index - 2)), tens >= 20, tens < 100 {
                return tens + value
            }
            return value <= 24 * 60 ? value : nil
        }

        var result: Set<Int> = []
        for index in words.indices {
            if minutes.contains(words[index]) {
                guard let count = number(before: index) else { continue }
                result.insert(count)
                // "Godzinę i 30 minut", "one hour forty five minutes".
                if let hour = [index - 2, index - 3, index - 4].first(where: { hours.contains(word($0)) }) {
                    result.insert((number(before: hour) ?? 1) * 60 + count)
                }
            } else if hours.contains(words[index]) {
                let before = word(index - 1)
                if ["pol", "half"].contains(before) || ["a", "an"].contains(before) && word(index - 2) == "half" {
                    result.insert(30)
                } else if before == "poltorej" {
                    result.insert(90)
                } else if let count = number(before: index) {
                    result.insert(count * 60)
                } else if oneHour.contains(words[index]), Int(word(index + 1)) == nil {
                    // "Godzina 15" is a time of day.
                    result.insert(60)
                    if word(index + 1) == "and", word(index + 2) == "a", word(index + 3) == "half" { result.insert(90) }
                }
            }
        }
        return result.filter { $0 <= 24 * 60 }
    }
}
