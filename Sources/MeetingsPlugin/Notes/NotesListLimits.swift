/// The most decisions and tasks the notes of one conversation hold on the whole-transcript track, which only Claude
/// writes: the model is told these numbers and `NotesFactGuard` cuts to them. The notes of the model on this Mac
/// have no such limit.
///
/// A short conversation keeps 10 and 15. Above `shortWords` spoken words both grow in a straight line, up to the
/// ceiling at `fullWords`. Words, not the clock: a recording may hold long silence.
struct NotesListLimits: Equatable, Sendable {
    var decisions: Int
    var tasks: Int

    static let short = NotesListLimits(decisions: 10, tasks: 15)
    static let ceiling = NotesListLimits(decisions: 25, tasks: 40)
    static let shortWords = 4_000
    static let fullWords = 6_500
    /// The one switch: off, every conversation gets `short` and a note is byte for byte the one of `whole2`
    /// (`NotesListsOffTests`).
    static let growsWithTheConversation = true

    static func forConversation(
        _ utterances: [NotesUtterance], grows: Bool = growsWithTheConversation
    ) -> NotesListLimits {
        forWords(utterances.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }, grows: grows)
    }

    static func forWords(_ words: Int, grows: Bool = growsWithTheConversation) -> NotesListLimits {
        guard grows else { return short }
        let span = fullWords - shortWords
        let over = min(max(words - shortWords, 0), span)
        return NotesListLimits(
            decisions: short.decisions + (ceiling.decisions - short.decisions) * over / span,
            tasks: short.tasks + (ceiling.tasks - short.tasks) * over / span)
    }
}
