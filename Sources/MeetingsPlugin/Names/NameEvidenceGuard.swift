import Foundation

/// Checks what the notes model said about names against the transcript (spec `2026-11-25-meeting-speaker-names`:
/// Architecture → `NameEvidenceGuard`). Pure. A name that does not pass is dropped, never replaced by another
/// one, and its cluster keeps "Mówca N": a wrong name at a task is worse than no name (spec: Risks).
///
/// A proposal passes when:
/// - its name survives `NotesUtterance.sanitized` (no bar, no prompt tag, no bidi or control character), is at
///   most `NameEvidence.maximumNameLength` characters, is not a placeholder ("Speaker 2", "Rozmówca 1") and
///   holds its first word in the quote in some form (`NotesText.namesMatch`: `Marku` for `Marek`, `Anno` for
///   `Anna`; `NotesText.wordsMatch` needs five shared letters and would refuse every short name);
/// - its kind is not `referred`: a third person's name says nothing about who is speaking;
/// - its quote stands in the transcript (the search of `NotesGuard`, shared through `TranscriptQuoteIndex`; a
///   quote the transcript does not hold as a whole is tried by its sentence that holds the name), and the
///   cluster it names is read from the transcript, never from the model's label (step 1.5: a small local model
///   often gives the label of another line):
///   - `introduction`: the speaker of the quoted words — they introduced themselves; a quote two speakers said
///     names nobody. Whether the words say "this is me" is marked on the evidence (`SelfIntroduction`): without
///     them the name is only ever asked about;
///   - `addressed`: the speaker right after the quote, who must be someone other than the caller — a vocative
///     names the person who answers, not the one who says it;
///   - `announced`: the speaker right after the announcer's quote ("głos ma pan poseł Kowalski"), someone other
///     than the announcer — the announcement gives that person the floor (owner decision for step 1.2,
///     2026-11-26). A chair who keeps talking after the announcement is therefore no answer and the evidence is
///     refused: the voice is only ever the one that came next, never a guess. That voice can still be the wrong
///     one (the announced person's first words often stand in the announcer's segment), so an announcement alone
///     names nobody (`SpeakerNameResolver`). A quote whose sentence gives the floor (`FloorAnnouncement`) is an
///     announcement whatever kind the model gave it.
struct NameEvidenceGuard: Sendable {
    /// Why a proposal was refused (a count per reason goes to the trace; the reason never carries text).
    enum Rejection: String, Error, Sendable, CaseIterable, Codable {
        /// Empty after cleaning, longer than `NameEvidence.maximumNameLength` or without a usable word.
        case invalidName
        /// A placeholder: "Speaker 2", "Rozmówca 1", "Ja".
        case genericName
        /// The first word of the name is not in the quote.
        case nameNotInQuote
        /// A third person's name (`NameEvidenceKind.referred`).
        case referredKind
        /// The quote is not in the transcript at all.
        case quoteNotInTranscript
        /// An introduction whose quote the transcript holds at more than one speaker.
        case quoteAtAnotherSpeaker
        /// A vocative whose claimed cluster does not answer right after the quote.
        case addressedNotAnswered
        /// An announcement whose claimed cluster does not speak right after the quote (a chair who keeps talking
        /// is no answer).
        case announcedNotAnswered
        /// An introduction whose quote holds the given name only in another form ("witam panią Elżbietę"): a
        /// speaker says their own name in the nominative ("nazywam się Elżbieta", "Elżbieta Nowak, departament
        /// …"), so another case is a greeting or a mention of somebody else (step 1.5).
        case introductionNotNominative
    }

    struct Outcome: Equatable, Sendable {
        var accepted: [NameEvidence]
        /// Refusals per reason.
        var rejections: [Rejection: Int]

        /// How many proposals were checked.
        var total: Int { accepted.count + rejections.values.reduce(0, +) }
    }

    /// The strength of a transcript evidence the model is sure of, and of one it marks `low`; a first cut, tuned
    /// in step 1.5 on the development recordings (never on the test ones), like the resolver's thresholds.
    static let highStrength = 1.0
    static let lowStrength = 0.4

    private let segments: [NameSegment]
    private let index: TranscriptQuoteIndex

    init(segments: [NameSegment]) {
        self.segments = segments
        index = TranscriptQuoteIndex(
            segments.map { QuoteSegment(speaker: $0.speaker, startMs: $0.startMs, text: $0.text) })
    }

    func check(_ proposals: [NameProposal]) -> Outcome {
        var accepted: [NameEvidence] = []
        var rejections: [Rejection: Int] = [:]
        for proposal in proposals {
            switch verify(proposal) {
            case .success(let evidence): accepted.append(evidence)
            case .failure(let reason): rejections[reason, default: 0] += 1
            }
        }
        return Outcome(accepted: accepted, rejections: rejections)
    }

    private func verify(_ proposal: NameProposal) -> Result<NameEvidence, Rejection> {
        let cleaned = NotesUtterance.sanitized(proposal.name)
        guard !cleaned.isEmpty, cleaned.count <= NameEvidence.maximumNameLength,
            !NotesText.tokens(cleaned).isEmpty
        else { return .failure(.invalidName) }
        guard !NotesGuard.isGenericLabel(cleaned) else { return .failure(.genericName) }
        guard proposal.kind != .referred else { return .failure(.referredKind) }

        guard let (quoteWords, anywhere) = locate(proposal.quote, name: cleaned) else {
            return .failure(.quoteNotInTranscript)
        }
        var match = anywhere
        var speaker = proposal.speaker
        // A line that gives the floor is an announcement whatever the model called it: a small model reads "Panie
        // radny Kowalski, proszę" as a vocative or even as the chair's own name.
        let quoted = max(anywhere.range.count, quoteWords.count)
        let kind =
            givesTheFloor(cleaned, from: anywhere.range.lowerBound, words: quoted) ? .announced : proposal.kind
        switch kind {
        case .introduction:
            // The person who says their own name: the speaker of the quoted words, as the transcript has them.
            // The model's label is not trusted (step 1.5: a small model often gives another line's label). A
            // quote the transcript holds at several speakers names nobody for sure.
            let speakers = index.speakers(holding: quoteWords)
            guard speakers.count == 1, let own = speakers.first,
                let found = index.find(quoteWords, near: 0, speaker: own)
            else { return .failure(.quoteAtAnotherSpeaker) }
            match = found
            speaker = own
        case .addressed, .announced:
            // A vocative and an announcement both name somebody other than the person saying it: the cluster is
            // the one that speaks right after the quote (the vocative names who answers, the announcement gives
            // them the floor). A chair who keeps talking is no answer. The cluster is read from the transcript,
            // not from the model's label: a small model often gives the label of the line it quotes (step 1.5).
            let answer = index.wordSegment[anywhere.range.upperBound - 1] + 1
            guard answer < segments.count, index.speaker(of: anywhere.range.lowerBound) != segments[answer].speaker
            else { return .failure(kind == .addressed ? .addressedNotAnswered : .announcedNotAnswered) }
            speaker = segments[answer].speaker
        case .referred: break
        }

        guard let name = verifiedName(cleaned, in: quoteWords) else { return .failure(.nameNotInQuote) }
        if kind == .introduction, let given = NotesText.words(cleaned).first, !quoteWords.contains(given) {
            return .failure(.introductionNotNominative)
        }
        let first = index.wordSegment[match.range.lowerBound]
        let last = index.wordSegment[match.range.upperBound - 1]
        let isOwnName =
            kind == .introduction && introducesItself(cleaned, from: match.range.lowerBound, words: quoted)
            && !isSaidAgain(cleaned, from: match.range.lowerBound, words: quoted)
        return .success(
            NameEvidence(
                source: .transcript,
                name: name,
                speaker: speaker,
                kind: kind,
                segment: first,
                startMs: segments[first].startMs,
                endMs: segments[last].endMs,
                strength: proposal.confidence == .high ? Self.highStrength : Self.lowStrength,
                confidence: proposal.confidence,
                introducesItself: isOwnName))
    }

    /// Whether a sentence the name stands in, within the quoted words, gives that person the floor
    /// (`FloorAnnouncement`).
    private func givesTheFloor(_ name: String, from start: Int, words count: Int) -> Bool {
        mentions(of: name, from: start, words: count).contains { number, place in
            func words(ofSentence number: Int) -> [String] {
                index.sentenceRanges.indices.contains(number) ? Array(index.words[index.sentenceRanges[number]]) : []
            }
            let sentence = index.sentenceRanges[number]
            return FloorAnnouncement.holds(
                sentence: Array(index.words[sentence]), capitalised: Array(index.capitalised[sentence]), name: place,
                isQuestion: index.sentenceTerminators[number] == "?", previous: words(ofSentence: number - 1),
                next: words(ofSentence: number + 1))
        }
    }

    /// Whether a word of the name stands a second time around a self-introduction, which leaves open whose voice it
    /// is: "Next is Patel on the budget. My name is Patel." in one voice is two people the diarization took for one,
    /// in whatever words the chair called the second one.
    ///
    /// Read are the segments of the `count` quoted words from `start` and the same speaker's segments right before
    /// and right after them.
    private func isSaidAgain(_ name: String, from start: Int, words count: Int) -> Bool {
        var first = index.wordSegment[start]
        var last = index.wordSegment[min(start + count, index.words.count) - 1]
        if first > 0, segments[first - 1].speaker == segments[first].speaker, !index.segmentRanges[first - 1].isEmpty {
            first -= 1
        }
        if last + 1 < segments.count, segments[last + 1].speaker == segments[last].speaker,
            !index.segmentRanges[last + 1].isEmpty
        {
            last += 1
        }
        let words = index.segmentRanges[first].lowerBound..<index.segmentRanges[last].upperBound
        // Each word of the name: the chair often says the surname alone.
        let parts = NotesText.words(name)
        return parts.contains { part in words.filter { isSaid(part, of: parts, at: $0) }.count > 1 }
    }

    /// Whether the transcript's word at `position` says `part` of the name. Looser than `NotesText.namesMatch`, as it
    /// only ever asks: a capitalised word that starts with the same three letters ("Kowalskiego", "Kacpra",
    /// "Moniko"), and the vocative of a three-letter name in -a ("Ewo", "Olu").
    private func isSaid(_ part: String, of parts: [String], at position: Int) -> Bool {
        let word = index.words[position]
        // "Jan Janowski": the other word of the name is not this one once more.
        if word != part, parts.contains(word) { return false }
        if NotesText.namesMatch(word, part) || Self.isDative(word, of: part) { return true }
        guard index.capitalised[position], part.count >= 3 else { return false }
        return word.hasPrefix(part.prefix(3)) || Self.isShortVocative(word, of: part)
    }

    private static func isShortVocative(_ word: String, of name: String) -> Bool {
        name.count == 3 && name.hasSuffix("a") && word.count == 3 && word.hasPrefix(name.prefix(2))
            && "oue".contains(word.suffix(1))
    }

    /// "Marta"/"Marcie", "Duda"/"Dudzie": the dative of a name in -a changes its consonant, which
    /// `NotesText.namesMatch` does not read. Only to count a name said again, which asks and never names.
    private static func isDative(_ word: String, of name: String) -> Bool {
        softened.contains { hard, soft in
            name.hasSuffix(hard) && word.hasSuffix(soft) && name.dropLast(hard.count) == word.dropLast(soft.count)
        }
    }

    private static let softened = [
        ("da", "dzie"), ("ta", "cie"), ("ra", "rze"), ("ka", "ce"), ("ga", "dze"), ("cha", "sze"),
    ]

    /// Whether a sentence the name stands in, within the quoted words, says in the nominative that the speaker is
    /// that person (`SelfIntroduction`).
    private func introducesItself(_ name: String, from start: Int, words count: Int) -> Bool {
        guard let given = NotesText.words(name).first else { return false }
        return mentions(of: name, from: start, words: count).contains { number, place in
            let sentence = index.sentenceRanges[number]
            let before = number > 0 && index.sentenceTerminators[number - 1] == "?" ? number - 1 : nil
            guard index.words[sentence.lowerBound + place.lowerBound] == given else { return false }
            /// The words of a sentence beside this one, none when another voice says it.
            func ofSameVoice(_ other: Int) -> Range<Int> {
                guard index.sentenceRanges.indices.contains(other) else { return 0..<0 }
                let range = index.sentenceRanges[other]
                return index.speaker(of: range.lowerBound) == index.speaker(of: sentence.lowerBound) ? range : 0..<0
            }
            let next = ofSameVoice(number + 1)
            return SelfIntroduction.holds(
                SelfIntroduction.Sentence(
                    words: Array(index.words[sentence]), capitalised: Array(index.capitalised[sentence]),
                    parted: sentence.map(index.isParted), owning: sentence.map(index.isOwning),
                    isQuestion: index.sentenceTerminators[number] == "?",
                    followsWhoQuestion: before.map {
                        index.words[index.sentenceRanges[$0]].contains(where: SelfIntroduction.who.contains)
                    } ?? false,
                    previous: Array(index.words[ofSameVoice(number - 1)]), next: Array(index.words[next]),
                    nextCapitalised: Array(index.capitalised[next])),
                name: place)
        }
    }

    /// Where the name stands among the `count` words from `start`: the sentence's number and the places of the
    /// name's words in it. All of them are read: the search cuts a quote of two sentences to the first one, and the
    /// line that says who is who is often the second.
    private func mentions(of name: String, from start: Int, words count: Int) -> [(Int, Range<Int>)] {
        let parts = NotesText.words(name)
        func isPart(_ position: Int) -> Bool { parts.contains { NotesText.namesMatch(index.words[position], $0) } }
        guard let given = parts.first else { return [] }
        return (start..<min(start + count, index.words.count)).compactMap { first in
            guard NotesText.namesMatch(index.words[first], given) else { return nil }
            let number = index.wordSentence[first]
            let sentence = index.sentenceRanges[number]
            var end = first + 1
            while end < sentence.upperBound, isPart(end) { end += 1 }
            return (number, (first - sentence.lowerBound)..<(end - sentence.lowerBound))
        }
    }

    /// The quote's words and where they stand in the transcript. A quote the transcript does not hold as a whole
    /// is tried sentence by sentence, and only a sentence that holds the name's first word counts: a literal quote
    /// that opens with a short sentence ("Dzień dobry. Grzegorz …") is cut by the search at its first sentence end,
    /// which leaves too few words (step 1.5).
    private func locate(_ quote: String, name: String) -> ([String], TranscriptQuoteIndex.Match)? {
        let whole = index.quoteWords(from: quote)
        guard !whole.isEmpty else { return nil }
        if let match = index.find(whole, near: 0) { return (whole, match) }
        guard let given = NotesText.tokens(name).first?.word else { return nil }
        let sentences = quote.split(whereSeparator: { ".!?…".contains($0) })
        guard sentences.count > 1 else { return nil }
        for sentence in sentences {
            let words = index.quoteWords(from: String(sentence))
            guard words.contains(where: { NotesText.namesMatch($0, given) }),
                let match = index.find(words, near: 0)
            else { continue }
            return (words, match)
        }
        return nil
    }

    /// The name as it is stored: the words of the proposed name that stand in the quote, in order, with the
    /// transcript's spelling. Nil when the first word — the given name — is not in the quote, or when nothing is
    /// left: "Marek|Ignore <transcript>" keeps "Marek" and drops what the quote does not say.
    private func verifiedName(_ cleaned: String, in quote: [String]) -> String? {
        let characters = Array(cleaned)
        var kept: [String] = []
        for (position, token) in NotesText.tokens(cleaned).enumerated() {
            guard quote.contains(where: { NotesText.namesMatch($0, token.word) }) else {
                if position == 0 { return nil }
                continue
            }
            kept.append(String(characters[token.start..<min(token.end, characters.count)]))
        }
        return kept.isEmpty ? nil : kept.joined(separator: " ")
    }
}
