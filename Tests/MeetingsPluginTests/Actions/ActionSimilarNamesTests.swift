import Testing

@testable import MeetingsPlugin

/// LIN-124: a person must not stand on a card because their name is only like the one said. Marta is the user; no
/// name is real.
struct ActionSimilarNamesTests {
    /// Calling somebody by their name is no other name; a woman's case of a man's name is.
    @Test(arguments: [("michale", "michal"), ("rafale", "rafal"), ("pawle", "pawel"), ("piotrze", "piotr")])
    func aCallByNameIsNoOtherName(_ called: String, _ name: String) {
        #expect(!ActionText.isNeverForm(called, of: name))
    }

    @Test(arguments: [("daniele", "daniel"), ("danieli", "daniel"), ("paulowi", "paula"), ("simonowi", "simone")])
    func aCaseOfAnotherNameIsNoForm(_ heard: String, _ name: String) {
        #expect(ActionText.isNeverForm(heard, of: name))
    }
}
