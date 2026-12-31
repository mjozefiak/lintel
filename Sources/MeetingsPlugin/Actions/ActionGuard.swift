import Foundation
import LintelCore
import LintelKit

/// The field guard of post-meeting actions, in the spirit of `NotesFactGuard`. It started as a port of
/// `scripts/actions-eval/guard.py`; where the spike and the spec differ
/// (`.ai/specs/2026-12-09-post-meeting-actions.md`, "Detection guard", rules 1–9), the spec is followed.
///
/// Every proposed action is checked against the transcript before it could reach a card. What cannot be confirmed is
/// left empty for the user, never replaced by the model's guess:
/// - `quote` must be one unbroken part of ONE utterance (case, diacritics and punctuation ignored), else the action is
///   dropped. The quote that is kept is the transcript's own text, and the speaker is that line's, never the model's
///   claim.
/// - persons must be named in the transcript, in any grammatical case. An address comes only from the meeting's invite
///   (D1): the one guest whose full name is the person's, said in the meeting as one name; or the one guest with that
///   first name, when only the first name was said and nobody else in the meeting has it (owner's decision of
///   2026-12-13). The model's own addresses are never used, and no text field keeps one, however it is written
///   (`ActionContacts`).
/// - who promised is the line's speaker. When the model says that another speaker did ("Ola założy ticket" in Tomek's
///   line), the quote is no promise of the person it is taken from, and the action is dropped.
/// - the assignee is the line's speaker, unless the quote itself gives the task to somebody (`ActionAssignment`).
/// - a link is kept only when it is, whole and character for character, a link of one line whose resolved speaker is the
///   user (V5). It is never shortened or rewritten.
/// - the date and the time are computed from `datePhrase` and `timePhrase`, which must stand in the transcript. The
///   model's date is never used: a phrase with two readings ("w przyszły wtorek") gives none. The model's time only
///   chooses between the readings of its phrase ("o trzeciej" is 3:00 or 15:00); any other time, or none, leaves the
///   field empty (owner's decision of 2026-12-13).
/// - the length of an event is kept only when it was said as a length ("na godzinę", "for 30 minutes", `ActionDuration`)
///   in the quote's sentence or in that of the line that gave the hour: an hour somebody waited for a courier is no length.
/// - a condition is kept only in the words of the transcript. One the model put in its own words is not shown, but the
///   action stays and is marked conditional: the card shows the quote (owner's decision of 2026-12-13).
/// - every number in `title` and `description`, in digits or words, should be said. "640" for "six forty" is a form the
///   reader of numbers does not know, and the action and its text are as good as any (LIN-54), so the card asks: a
///   title with another number is replaced as below (`Proposal.isTitleFromQuote`), a description keeps it and the card
///   names it until the user changes or confirms the text (`Proposal.uncheckedNumbers`).
/// - a title that is nothing but an address or a link is replaced by the quote as the card shows it, cut to the title's
///   cap (owner's decision of 2026-12-13). The link rule holds there as in every title.
/// - hidden and direction-changing characters are stripped and every field is capped (rule 8). An address or a link over
///   its cap is refused whole, because half of one is another one.
///
/// Every returned text goes through the same address and link policy: titles, descriptions, conditions, source phrases
/// and all names, also those that come from the meeting's own speaker labels. The one exception is the quote. It is the
/// evidence the card shows, as it was said, stripped and capped: a link stays in it, and an address, written or spelled
/// out, is masked to "anna@…" (owner's decision of 2026-12-13). So it may differ from the transcript; its place there is
/// `Guarded.utterance`. It is never a field and must never become part of what a connector gets (`ActionDraft` has no
/// place for it).
///
/// The report counts what each rule did. Nothing here logs or stores text.
struct ActionGuard: Sendable {
    // MARK: Input

    /// One guest of the meeting's calendar invite (D1; `MeetingInviteReader`, step 2.6).
    struct Guest: Sendable, Equatable {
        var name: String
        var address: String
    }

    struct Speaker: Sendable, Equatable {
        /// The store's speaker id, so an edited name follows the speaker.
        var id: String
        var label: String
        var isSelf: Bool
        var channel: AudioChannel
    }

    struct Utterance: Sendable, Equatable {
        /// 1-based line number in the whole transcript, also when the meeting is a window of it.
        var id: Int
        var speakerID: String?
        var speaker: String
        var text: String
        /// The track the line was heard on; it finds the "Who will do it?" candidates of a line without a speaker.
        var channel: AudioChannel?
    }

    struct Meeting: Sendable {
        var date: ActionDay
        var speakerMode: SpeakerMode
        var speakers: [Speaker]
        var utterances: [Utterance]
        var inviteGuests: [Guest]
        /// The writer's name for who does a task stands when the quote says it and it can mean one participant only.
        /// `false` asks (`ActionsWriter.trustsNameInQuote`).
        var trustsNameInQuote: Bool

        init(
            date: ActionDay, speakerMode: SpeakerMode = .diarized, speakers: [Speaker] = [],
            utterances: [Utterance], inviteGuests: [Guest] = [], trustsNameInQuote: Bool = false
        ) {
            self.date = date
            self.speakerMode = speakerMode
            self.speakers = speakers
            self.utterances = utterances
            self.inviteGuests = inviteGuests
            self.trustsNameInQuote = trustsNameInQuote
        }
    }

    /// What detection proposes for one action, before the guard. The names and text are the model's; every field is
    /// checked before it reaches a card.
    struct Proposal: Sendable, Equatable {
        var kind: ActionKind
        var quote: String
        /// The model's speaker claim; the guard replaces it with the quote's line.
        var speaker: String
        var title: String
        /// `title` before the parser cut it, folded.
        var givenTitle = ""
        var description: String = ""
        var assignee: ActionPerson?
        var to: [ActionPerson] = []
        var participants: [ActionPerson] = []
        var toEmails: [String] = []
        /// The model's `date` (event) or `due` (mail, ticket); the guard computes its own from `datePhrase`.
        var date: ActionDay?
        /// The words of the transcript that give the day.
        var datePhrase: String?
        /// Set by the guard: `date` was not said, Lintel suggests it (`ActionDateResolver.endOfWeek`).
        var isDateSuggested = false
        /// The day was counted from weeks alone ("za tydzień"): it does not answer an older mention's doubt.
        var isDateFromWeeks = false
        /// A day, or words for one, was given and the transcript does not bear a day out: the card asks until the user
        /// changes the day, also to none.
        var isDateUnconfirmed = false
        /// The day such a card suggests: the model's, or the one said elsewhere.
        var unconfirmedDate: ActionDay?
        /// The day is not one to suggest on a card that asks whether its promise still stands (`ActionMerger`):
        /// nobody said it, or words from the promise on put it aside (`ActionDateResolver.replaces`).
        var isDayHeldBack = false
        /// The title is the quote because the model's had a number nobody said. The card asks about its title until
        /// the user changes or confirms it, whatever else is clear.
        var isTitleFromQuote = false
        /// The numbers of the description that nobody said, as the card names them.
        var uncheckedNumbers: [String] = []
        /// A day said in another sentence than the promise. It may be about something else, so the joined card only
        /// suggests it (`offerDayOfAnotherSentence`); until then it is a day like any other, so mentions join the same.
        var isDateFromAnotherSentence = false
        /// The model's day and the one the words give, when they are two: the card asks and neither holds nor suggests
        /// one, and no text of it names one (`withoutDisputedDays`).
        var disputedDays: Set<ActionDay> = []

        /// Nobody is known to be right about the day, so the field waits for the user with nothing in it.
        mutating func dispute(_ days: Set<ActionDay>) {
            disputedDays.formUnion(days)
            (date, unconfirmedDate) = (nil, nil)
            (isDateSuggested, isDateFromWeeks, isDateFromAnotherSentence) = (false, false, false)
            guard [.event, .task].contains(kind) else { return }
            isDateUnconfirmed = true
            unreadable.insert(.date)
        }

        /// Puts the suggested hour on the event, beside a day that is then asked about too: one answer takes both.
        mutating func offerSuggestedTime() -> Bool {
            guard kind == .event, time == nil, let hint = suggestedTime, date ?? unconfirmedDate != nil else {
                return false
            }
            time = hint
            durationMinutes = durationMinutes ?? suggestedTimeLength
            isDateUnconfirmed = true
            if date != nil { isDateSuggested = true }
            return true
        }

        mutating func offerDayOfAnotherSentence() {
            guard isDateFromAnotherSentence, let day = date else { return }
            (date, unconfirmedDate) = (nil, day)
            (isDateUnconfirmed, isDateSuggested, isDateFromWeeks) = (true, false, false)
        }
        /// The speaker the writer named for a task that is left open: offered first.
        var suggestedOwnerID: String?
        /// The model's `HH:MM`; it counts only as one of the readings of `timePhrase`.
        var time: String?
        /// The words of the transcript that give the time.
        var timePhrase: String?
        /// The model's hour that the clock did not take for said, though its words name it (LIN-124). No rule reads it
        /// as the time: the card only offers it beside the day (`offerSuggestedTime`).
        var suggestedTime: String?
        /// The length the meeting says for an event that starts at the suggested hour, and that it says one that nobody
        /// can read: neither counts until the hour is put on the card.
        var suggestedTimeLength: Int?
        var isSuggestedTimeLengthUnclear = false
        /// How many guests the quote of an event invites without naming them: a card with fewer asks whom.
        var guestsMeant = 0
        /// The length of an event.
        var durationMinutes: Int?
        var condition: String?
        /// Link values of the card; V5 keeps only those said by the user.
        var links: [String] = []
        /// The 1-based notes task this action belongs to, or `nil`.
        var task: Int?
        /// The quote's line, set by the guard.
        var sourceIndex: Int?
        /// The app the model chose for it, one of those the prompt listed (`ActionsParser`). The guard passes it on.
        var target: ConnectorID?
        /// The label of the person the model says has promised it. Only a reason to drop the action, never a name on it.
        var promisedBy: String?
        /// Fields that were given in a form nobody can read ("2026-11-31", a number for a phrase, the user as the
        /// recipient): empty here, and refused unless the transcript itself gives a value. Also the people the card is
        /// for, when the words leave it open whether it still is: then they stay, and the card asks.
        var unreadable: Set<Field> = []
        /// A guest or a recipient was given and is not on the card: the card asks about them.
        var hasUnconfirmedPerson = false
        /// People the writer named whom the guard could not confirm, and whom the card may show in their field as an
        /// unconfirmed suggestion (`hint(for:kind:quote:)`). Never in `to`, `participants` or `assignee`: no rule
        /// takes them for people of the card, and the card goes on asking.
        var suggestedPeople: [ActionPerson] = []
        /// Whom a task that asks offers under its question and never writes in its field: a voice the writer named by
        /// its label (`offeredVoice`, LIN-54).
        var offeredPeople: [ActionPerson] = []
        /// The file the mail or the message is to carry. The guard passes it on.
        var attachment: ActionAttachment?
        /// Why the card asks for whom it is, when the guard can say it; `unreadable` then has that field.
        var question: Question?
        /// The writer named the speaker ("ja", "me"), for whom there is no name to carry. Set by `ActionsAdapter`.
        var namesSpeaker = false

        init(
            kind: ActionKind, quote: String, speaker: String, title: String, description: String = "",
            assignee: ActionPerson? = nil, to: [ActionPerson] = [], participants: [ActionPerson] = [],
            toEmails: [String] = [], date: ActionDay? = nil, datePhrase: String? = nil, time: String? = nil,
            timePhrase: String? = nil, durationMinutes: Int? = nil, condition: String? = nil, links: [String] = [],
            task: Int? = nil, sourceIndex: Int? = nil, target: ConnectorID? = nil, promisedBy: String? = nil,
            unreadable: Set<Field> = []
        ) {
            self.kind = kind
            self.quote = quote
            self.speaker = speaker
            self.title = title
            self.description = description
            self.assignee = assignee
            self.to = to
            self.participants = participants
            self.toEmails = toEmails
            self.date = date
            self.datePhrase = datePhrase
            self.time = time
            self.timePhrase = timePhrase
            self.durationMinutes = durationMinutes
            self.condition = condition
            self.links = links
            self.task = task
            self.sourceIndex = sourceIndex
            self.target = target
            self.promisedBy = promisedBy
            self.unreadable = unreadable
        }
    }

    /// A field the guard looked at and left empty, as opposed to one the model did not mention.
    enum Field: Sendable, Hashable {
        case title
        case description
        case assignee
        case to
        case participants
        case date
        case time
        case duration
        case condition
        case links
    }

    /// What the user has to answer, for the card to say it in words.
    enum Question: Sendable, Hashable {
        /// A withdrawal was reported for it, so it may no longer hold.
        case withdrawalReported
    }

    /// Where a reported withdrawal stands, and the promise it takes back when the answer proves it: the numbers of the
    /// lines (`Guarded.utterance`).
    struct Reach: Sendable, Equatable {
        /// Every line with the words that took it back; empty when the transcript does not have them.
        var withdrawal: [Int] = []
        /// Every line with the words of the promise; empty when it is not proven.
        var promise: [Int] = []
    }

    /// What the words of one mention say about the people of a mail or an event, each by the words of their name.
    /// `ActionMerger` takes off the joined card who is in `against` and in no mention's `backed` (LIN-124).
    struct PeopleSaid: Sendable, Equatable {
        var against: Set<[String]> = []
        var backed: Set<[String]> = []
    }

    /// A proposal that passed: its fields, the line's speaker and role, and that line.
    struct Guarded: Sendable, Equatable {
        var proposal: Proposal
        var speaker: ActionSpeaker
        /// The quote's 1-based line.
        var utterance: Int
        /// The quote's first word in that line, to order two promises of one line, and its number of words.
        var position = 0
        var length = 1
        /// Every line that has the quote's words; empty when there are too many to look at, so it may stand anywhere.
        var places: [Int] = []
        /// The store's id of the voice that said it, when one voice did. Whether that is the user is `speaker.role`.
        var ownerID: String?
        /// Fields given and refused, or ambiguous: an earlier mention must not fill them again (`ActionMerger`).
        var refused: Set<Field> = []
        /// The quote itself says who does it: it gives the task to the assignee, or its speaker takes it over ("wezmę
        /// to sama"). `false` when the assignee is only the line's speaker by default.
        var isAssigneeNamed = false
        /// A task's quote speaks of the one who says it ("zrobię to", "leave it with me"), so a person an earlier
        /// mention names does not fill it (`ActionMerger`).
        var isOwnPromise = false
        /// The writer names the one who says the line as who does the task, so a person an earlier mention names does
        /// not stand in their place, whatever the words are (`ActionMerger`).
        var isSpeakersByWriter = false
        /// The promise depends on something. `condition` has the speaker's words for it, or is `nil` when the model gave
        /// only its own: then the quote shows it.
        var isConditional = false
        /// An address or a link was taken out of the fields.
        var hadContact = false
        /// The title as the model gave it, folded. The parser may cut one of two equal titles, and the guard may take a
        /// link out of it.
        var givenTitle = ""
        /// "Ticket dla niego", or a name two people carry: nobody is on the card, and a later mention that names
        /// nobody does not answer it (`ActionMerger`).
        var asksWhoDoesIt = false
        /// Neither the writer nor the words named anybody: the card asks until a mention of the same task says who
        /// (`ActionMerger`).
        var isNobodysYet = false
        /// A mail's or an event's people by a similar name in the quote (`similarName`).
        var similarName = PeopleSaid()
        /// The writer named somebody for it, confirmed or not (`ActionMerger`).
        var namesSomebody = false
        /// Set by `ActionMerger`: whom the words speak against, on the card or not, by the words of the name.
        var takenOffNames: [[String]] = []
        /// Set by `ActionMerger` beside a reported withdrawal: the card asks about something else too.
        var asksBesides = false
        /// The names the writer gave for the people of its card, confirmed or not (`ActionMatters`).
        var named: [ActionPerson] = []
        /// The words of the quote's sentence, and where the quote stands in them.
        var sentence: [ActionNames.Word] = []
        var quoted: Range<Int> = 0..<0

        /// A name of this mention as it is compared with those of others (`ActionSiblingNames.compared`).
        func compared(_ name: String) -> ActionSiblingNames.Read {
            guard let spoken else { return ActionSiblingNames.Read(name: ActionText.fullName(name)) }
            return ActionSiblingNames.compared(
                ActionText.fullName(name), words: sentence, quoted: quoted,
                meeting: spoken.people.map(ActionText.fullName), isEnglish: spoken.isEnglish)
        }
        /// The transcript, for what was said between two mentions of one title (`ActionMatters`).
        var spoken: ActionMatters.Spoken?
        /// Set by `ActionMerger`: the card asks whether it still holds because another card of its title may be the
        /// same matter. No answer about a withdrawal takes that question off.
        var isUnsettled = false
        /// Set by `ActionMerger` when the mentions of the card have lists of people that are not the same, so two
        /// things may have become one card: everybody they name. `nil` otherwise.
        var mergedPeople: [ActionPerson]?
        /// The word of the quote for a first name of `mergedPeople`, by that name folded.
        var mergedSaid: [String: String] = [:]

        /// The title on the card: the quote when the model gave none.
        var shownTitle: String {
            proposal.title.isEmpty ? ActionGuard.capped(proposal.quote, Caps.title) : proposal.title
        }
    }

    /// A promise taken back, with its evidence. Only `withdrawal(kind:title:quote:people:)` makes one, so `ActionMerger`
    /// never removes an action on a string the transcript does not have, or on one that takes nothing back.
    struct Withdrawal: Sendable, Equatable {
        let kind: ActionKind
        let title: String
        let ownerID: String
        let utterance: Int
        let position: Int
        /// Whose promise the model says it was, as the words of each name. It counts only when the words of the
        /// transcript name nobody.
        let people: [[String]]
        /// The folded words of the quote that takes it back.
        private let evidence: [String]
        /// The quote with the rest of its clause ("Oli | jednak nie wyślę").
        private let names: ActionNames
        /// The quote with the rest of its sentence.
        private let sentence: ActionNames
        /// Everybody of the meeting but the one who speaks, as the words of each name.
        private let others: [[String]]
        /// The number of words of the quote, as the guard finds them in the line.
        let length: Int
        /// The words of the quote's sentence, to read which of two alike names they say.
        private var words: [ActionNames.Word] = []
        private var isEnglish = false
        /// The days the words of its sentence name: `nil` when they name none, empty when they name one that cannot be
        /// read.
        fileprivate(set) var days: Set<ActionDay>?

        fileprivate init(
            kind: ActionKind, title: String, people: [[String]], ownerID: String, utterance: Int, position: Int,
            length: Int, evidence: [String], names: ActionNames, sentence: ActionNames, others: [[String]]
        ) {
            self.kind = kind
            self.title = title
            self.people = people
            self.ownerID = ownerID
            self.utterance = utterance
            self.position = position
            self.length = length
            self.evidence = evidence
            self.names = names
            self.sentence = sentence
            self.others = others
        }

        /// Its sentence names nobody of the meeting and nobody of `known`.
        func namesNobody(among known: [[String]]) -> Bool { sentence.mentioned(among: known + others).isEmpty }

        /// The promise is one of those this takes back: the same kind, voice and title, said before it.
        func takesBack(_ action: Guarded) -> Bool {
            isOfTheSameTitle(as: action)
                && (action.utterance, action.position + action.length) <= (utterance, position) && refers(to: action)
        }

        private func isOfTheSameTitle(as action: Guarded) -> Bool {
            kind == action.proposal.kind && ownerID == action.ownerID
                && ActionText.titleKey(title) == ActionText.titleKey(action.proposal.title)
        }

        /// The words are about this promise: they name what its title names, or they deny its own verb and say nothing
        /// but "it" ("Nie wyślę jej").
        func refers(to action: Guarded) -> Bool {
            ActionAssignment.refers(evidence, toTitle: action.proposal.title, quote: action.proposal.quote)
        }

        /// Those of `promised`, whom a promise was to, that this certainly takes off it: all of them, or the ones its words
        /// name. `nil` when that is not certain.
        ///
        /// The words say it, and the model's list never makes them mean fewer people: "ani Tomkowi, ani też Oli" is for
        /// both, whoever it lists. When it lists fewer than the words name, or the sentence mentions somebody else than
        /// those it is for, nobody is certain. The list counts alone only when the words name nobody.
        /// `mine`: what the mention's own words say of each of them.
        func taken(
            from promised: [[String]], among known: [[String]], mine: ([String]) -> ActionSiblingNames.Read
        ) -> Set<[String]>? {
            // What is said about one of two alike names takes nothing off the other.
            let said = promised.filter { name in
                let read = ActionSiblingNames.compared(
                    name, words: words, quoted: words.indices, meeting: others, isEnglish: isEnglish)
                return !ActionNames.areOfAPair(read.name, name) && !read.name.contains { $0.hasPrefix("?") }
                    && !read.isAnother(than: mine(name))
                    && isSaidOf(name, among: promised + known + others)
            }
            if said.count < promised.count {
                return said.isEmpty ? nil : taken(from: said, among: known, mine: mine)
            }
            let all = known + people + others
            let mentioned = sentence.mentioned(among: all).map { all[$0] }
            if promised.isEmpty || mentioned.isEmpty && people.isEmpty { return people.isEmpty ? Set(promised) : nil }
            func areAll(_ names: [[String]], in list: [[String]]) -> Bool {
                names.allSatisfy { name in list.contains { ActionNames.areSame($0, name) } }
            }
            let named = names.recipients(among: all).map { all[$0] }
            if areAll(promised, in: mentioned.isEmpty ? people : named) {
                return people.isEmpty || areAll(promised, in: people) ? Set(promised) : nil
            }
            let taken = promised.filter { areAll([$0], in: named) }
            return taken.isEmpty || !areAll(mentioned, in: named) ? nil : Set(taken)
        }

        /// A word of the sentence that names `name` or somebody alike takes them back only when it can be nobody else
        /// among `everyone`, and does not stand where the sentence says what stays. Without such a word, the other
        /// rules decide.
        private func isSaidOf(_ name: [String], among everyone: [[String]]) -> Bool {
            guard let first = name.first else { return true }
            let isEnglish = ActionSiblingNames.isInEnglish(words, meeting: isEnglish)
            let family = words.indices.filter {
                words[$0].isCapitalised && ActionSiblingNames.isOneFamily(words[$0].text, first)
            }
            guard !family.isEmpty else { return true }
            let rivals = Set(everyone.compactMap(\.first)).filter {
                $0 != first && ActionSiblingNames.isOneFamily($0, first)
            }
            let affirmed = ActionSiblingNames.affirmed(words)
            return family.contains { index in
                !affirmed.contains(index)
                    && ActionSiblingNames.mayBe(first, at: index, in: words, isEnglish: isEnglish)
                    && !rivals.contains {
                        ActionSiblingNames.mayBe($0, at: index, in: words, isEnglish: isEnglish)
                    }
            }
        }

        fileprivate mutating func read(_ words: [ActionNames.Word], isEnglish: Bool) {
            (self.words, self.isEnglish) = (words, isEnglish)
        }

        /// The model's people are others than those the words are for.
        fileprivate var isForOthers: Bool {
            let all = people + others
            let named = names.recipients(among: all).map { all[$0] }
            return !people.isEmpty && !named.isEmpty
                && !named.contains { name in people.contains { ActionNames.areSame($0, name) } }
        }
    }

    /// The length caps of rule 8, in Unicode scalars (a letter can carry any number of marks).
    enum Caps {
        static let quote = 500
        static let title = 200
        static let description = 2_000
        static let name = 100
        static let phrase = 200
        static let condition = 300
        static let link = 2_000
        /// The longest address a mail server accepts.
        static let address = 254
        static let people = 20
        static let links = 20
    }

    enum Finding: String, Sendable, CaseIterable {
        case droppedQuote = "dropped_quote"
        case quotedTitleNumber = "quoted_title_number"
        case droppedPromiser = "dropped_promiser"
        case speakerFixed = "speaker_fixed"
        case personRemoved = "person_removed"
        case emailRemoved = "email_removed"
        case linkRemoved = "link_removed"
        case dateFixed = "date_fixed"
        case dateRemoved = "date_removed"
        case timeFixed = "time_fixed"
        case timeRemoved = "time_removed"
        case durationRemoved = "duration_removed"
        case descriptionNumber = "description_number"
        case conditionUnquoted = "condition_unquoted"
    }

    struct Report: Sendable, Equatable {
        var proposed = 0
        var kept = 0
        var droppedQuote = 0
        var quotedTitleNumber = 0
        var droppedPromiser = 0
        var speakerFixed = 0
        var personRemoved = 0
        var emailRemoved = 0
        var linkRemoved = 0
        var dateFixed = 0
        var dateRemoved = 0
        var timeFixed = 0
        var timeRemoved = 0
        var durationRemoved = 0
        var descriptionNumber = 0
        var conditionUnquoted = 0

        mutating func count(_ finding: Finding) {
            switch finding {
            case .droppedQuote: droppedQuote += 1
            case .quotedTitleNumber: quotedTitleNumber += 1
            case .droppedPromiser: droppedPromiser += 1
            case .speakerFixed: speakerFixed += 1
            case .personRemoved: personRemoved += 1
            case .emailRemoved: emailRemoved += 1
            case .linkRemoved: linkRemoved += 1
            case .dateFixed: dateFixed += 1
            case .dateRemoved: dateRemoved += 1
            case .timeFixed: timeFixed += 1
            case .timeRemoved: timeRemoved += 1
            case .durationRemoved: durationRemoved += 1
            case .descriptionNumber: descriptionNumber += 1
            case .conditionUnquoted: conditionUnquoted += 1
            }
        }
    }

    let meeting: Meeting
    private let resolver: ActionDateResolver
    private let material: Material
    /// The transcript as every checked mention carries it.
    private let spoken: ActionMatters.Spoken
    /// The folded words of every reported withdrawal's quote, also of one the guard refused: a name they say is not
    /// suggested (LIN-124).
    var withdrawnWords: [[String]] = []

    /// Reads the whole transcript once; checking a proposal does not scan it again.
    init(meeting: Meeting) {
        self.meeting = meeting
        resolver = ActionDateResolver(meetingDay: meeting.date)
        let material = Material(meeting: meeting)
        self.material = material
        // A name that only begins another is taken for the same person.
        let known = (meeting.speakers.map(\.label) + meeting.inviteGuests.map(\.name))
            .filter { !NotesGuard.isGenericLabel($0) }.map { Set(ActionText.fullName($0)) }
        let people = Set(known.filter { name in !known.contains { name.isStrictSubset(of: $0) } })
        // Once each: the same person is often both a speaker and a guest.
        var unlisted = people
        spoken = ActionMatters.Spoken(
            people: (meeting.speakers.map(\.label) + meeting.inviteGuests.map(\.name))
                .filter { !NotesGuard.isGenericLabel($0) && unlisted.remove(Set(ActionText.fullName($0))) != nil },
            lists: [Array(people)],
            meetingDay: meeting.date,
            lines: Dictionary(
                material.lines.map { ($0.utterance.id, $0.text) }, uniquingKeysWith: { first, _ in first }),
            names: (meeting.speakers.map(\.label) + meeting.inviteGuests.map(\.name))
                .filter { !NotesGuard.isGenericLabel($0) }.flatMap(ActionText.fullName),
            isEnglish: material.isEnglish)
    }

    // MARK: Checking

    /// (kept actions, report, per-action findings in input order). `withdrawals`: those of the same meeting, so that a
    /// promise made again after one in the same words is found there.
    func check(
        _ proposals: [Proposal], withdrawing withdrawals: [Withdrawal] = []
    ) -> (kept: [Guarded], report: Report, findings: [[Finding]]) {
        var report = Report()
        var kept: [Guarded] = []
        var perAction: [[Finding]] = []
        let others = withdrawals.isEmpty ? [] : Self.names(in: proposals) + withdrawals.flatMap(\.people)
        for proposal in proposals {
            report.proposed += 1
            let result = checkAction(proposal, withdrawing: withdrawals, others: others)
            perAction.append(result.findings)
            for finding in result.findings { report.count(finding) }
            if let guarded = result.guarded {
                report.kept += 1
                kept.append(guarded)
            }
        }
        return (kept, report, perAction)
    }

    /// (guarded action or nil, findings). Findings name the rule, never the text. `others`: names the answer gives
    /// beside this proposal.
    func checkAction(
        _ proposal: Proposal, withdrawing withdrawals: [Withdrawal] = [], others: [[String]] = []
    ) -> (guarded: Guarded?, findings: [Finding]) {
        guard let quote = matchQuote(proposal.quote) else { return (nil, [.droppedQuote]) }
        let result = checkAction(proposal, quote: quote)
        guard !withdrawals.isEmpty, let first = result.guarded else { return result }
        let people = people(of: first).map { ActionText.fullName($0.name) }.filter { !$0.isEmpty }
        let known = people + others + material.otherNames(than: material.lines[quote.line].speaker)
        return promisedAgain(first, quote: quote, after: withdrawals, people: people, known: known)
            .map { checkAction(proposal, quote: $0) } ?? result
    }

    /// Every different name of the proposals, as its words.
    private static func names(in proposals: [Proposal]) -> [[String]] {
        Array(
            Set(
                proposals.flatMap { $0.to + $0.participants + ($0.assignee.map { [$0] } ?? []) }
                    .map { ActionText.fullName(stripped($0.name, cap: Caps.name)) })
        ).filter { !$0.isEmpty }
    }

    // MARK: Which place counts

    /// The most places of one quote that are read for whom they are for.
    private static let readPlaces = 50

    /// **Of the places where one voice says the same words, a withdrawal counts at the last one that takes the promise
    /// back (`withdrawal(kind:title:quote:people:)`), and a promise at the first one after it whose own words name one
    /// of the action's people or nobody.** An action for nobody has nobody to be mistaken for somebody else.
    private func promisedAgain(
        _ action: Guarded, quote: QuoteMatch, after withdrawals: [Withdrawal], people: [[String]], known: [[String]]
    ) -> QuoteMatch? {
        let ends = withdrawals.filter { $0.takesBack(action) }.map { ($0.utterance, $0.position + $0.length) }
        guard let end = ends.max(by: <) else { return nil }
        return quote.places.lazy
            .filter { (material.lines[$0.line].utterance.id, $0.position) >= end }
            .prefix(Self.readPlaces)
            .first { place in
                isPromise(at: place, count: quote.count)
                    && !isForSomebodyElse(
                        place, count: quote.count, than: people, known: known, kind: action.proposal.kind)
            }
            .map { quote.moved(to: $0, in: material) }
    }

    /// Somebody is named, and none of `people`.
    private static func areOthers(_ named: [[String]], than people: [[String]]) -> Bool {
        !named.isEmpty && !named.contains { name in people.contains { ActionNames.areSame($0, name) } }
    }

    /// Where whom the action is for stands.
    static func peopleField(of kind: ActionKind) -> Field {
        switch kind {
        case .event: .participants
        case .task: .assignee
        default: .to
        }
    }

    /// Whom the action is for. A ticket its speaker does is for nobody else.
    private func people(of action: Guarded) -> [ActionPerson] {
        switch action.proposal.kind {
        case .event: action.proposal.participants
        case .task: action.isAssigneeNamed ? action.proposal.assignee.map { [$0] } ?? [] : []
        default: action.proposal.to
        }
    }

    /// The promise at this place is for other people and for none of these ("Wyślę ofertę | Oli").
    private func isForSomebodyElse(
        _ place: Place, count: Int, than people: [[String]], known: [[String]], kind: ActionKind
    ) -> Bool {
        guard !people.isEmpty else { return false }
        let words = place.position..<place.position + count
        var read = material.clause(around: words, line: place.line, reach: 40)
        let end = read.upperBound
        // The clause after it may be nothing but a name ("…, ale Oli").
        if end < material.lines[place.line].folded.tokens.count, !material.isSentenceEnd(line: place.line, before: end)
        {
            read = read.lowerBound..<material.clause(around: end..<end + 1, line: place.line, reach: 10).upperBound
        }
        let names = material.names(line: place.line, words: read, kind: kind)
        let quote = words.lowerBound - read.lowerBound..<words.upperBound - read.lowerBound
        let found = names.recipients(among: known, ofPromise: quote)
        if !found.isEmpty { return Self.areOthers(found.map { known[$0] }, than: people) }
        return isBeforeAStranger(words.upperBound, line: place.line, kind: kind)
            && names.mentioned(among: known).isEmpty
    }

    /// A name nobody here has stands where the recipient does: "Wyślę ofertę | Kasi", "I'll send it | to Kate".
    private func isBeforeAStranger(_ index: Int, line: Int, kind: ActionKind) -> Bool {
        let tokens = material.lines[line].folded.tokens
        let leads: Set<String> = kind == .event ? ["z", "ze", "with"] : ["do", "dla", "to", "for"]
        var index = index
        guard index < tokens.count, !material.startsClause(line: line, index) else { return false }
        if leads.contains(tokens[index]) {
            index += 1
            guard index < tokens.count, !material.startsClause(line: line, index) else { return false }
        } else if kind == .event {
            return false
        }
        let written = material.text(line: line, words: index..<index + 1)
        // "PDF", "Monday" and "I" are no people.
        return ActionNames.isCapitalised(written) && written != written.uppercased()
            && !ActionDateResolver.belongsToDate(tokens[index]) && !ActionDateResolver.isDay(tokens[index])
    }

    /// Not when the words before deny them or put a condition ("I won't | send the report", "jeśli | wyślę ofertę"), and
    /// not in a question.
    private func isPromise(at place: Place, count: Int) -> Bool {
        let tokens = material.lines[place.line].folded.tokens
        if place.position + count <= tokens.count,
            material.gap(line: place.line, before: place.position + count).contains("?")
        {
            return false
        }
        var index = place.position
        while index > 0, place.position - index < 3,
            material.gap(line: place.line, before: index).allSatisfy({ $0.isWhitespace || "'’".contains($0) })
        {
            index -= 1
            if ["nie", "not", "t", "never", "cannot"].contains(tokens[index])
                || ActionAssignment.conditionals.contains(tokens[index])
            {
                return false
            }
        }
        return true
    }

    private func checkAction(_ proposal: Proposal, quote: QuoteMatch) -> (guarded: Guarded?, findings: [Finding]) {
        let line = material.lines[quote.line]
        let speaker = speakerInfo(for: quote)
        if speaker.role != .unsure, isPromise(ofAnotherThan: line.speaker, claim: proposal.promisedBy) {
            return (nil, [.droppedPromiser])
        }
        var findings: [Finding] = []
        var refused: Set<Field> = []
        var isConditional = false
        if proposal.speaker.trimmingCharacters(in: .whitespacesAndNewlines) != line.utterance.speaker {
            findings.append(.speakerFixed)
        }

        var action = Proposal(
            kind: proposal.kind, quote: Self.capped(Self.oneLine(shownQuote(quote)), Caps.quote), speaker: speaker.name,
            title: "", task: proposal.task.flatMap { $0 > 0 ? $0 : nil }, sourceIndex: line.utterance.id,
            target: proposal.target)
        action.attachment = proposal.attachment

        action.title = clean(proposal.title, cap: Caps.title, findings: &findings)
        if ActionContacts.isNothingElse(in: Self.stripped(proposal.title, cap: Caps.title)) {
            // The speaker's words, so there is no number to check; what is cleaned out of them is no finding about the
            // model.
            var ignored: [Finding] = []
            action.title = clean(action.quote, cap: Caps.title, findings: &ignored)
        } else if !areNumbersSaid(in: action.title) {
            findings.append(.quotedTitleNumber)
            var ignored: [Finding] = []
            action.title = clean(action.quote, cap: Caps.title, findings: &ignored)
            action.isTitleFromQuote = true
        }
        action.description = clean(
            proposal.description, cap: Caps.description, keepsLines: true, findings: &findings)
        action.uncheckedNumbers = unsaidNumbers(in: action.description)
        if !action.uncheckedNumbers.isEmpty { findings.append(.descriptionNumber) }
        if action.description.isEmpty, !Self.isBlank(proposal.description) { refused.insert(.description) }

        action.to = people(proposal.to, findings: &findings)
        if proposal.kind == .mail || proposal.kind == .message {
            action.suggestedPeople = hints(proposal.to, beside: action.to, kind: proposal.kind, quote: quote)
        }
        if action.to.isEmpty,
            !proposal.to.isEmpty || !proposal.toEmails.isEmpty || proposal.unreadable.contains(.to)
        {
            refused.insert(.to)
        }
        action.participants = people(proposal.participants, findings: &findings)
        if proposal.kind == .event {
            action.suggestedPeople = hints(
                proposal.participants, beside: action.participants, kind: proposal.kind, quote: quote)
        }
        if action.participants.isEmpty,
            !proposal.participants.isEmpty || proposal.unreadable.contains(.participants)
        {
            refused.insert(.participants)
        }
        // Also with others kept: nobody is left out without a word.
        if proposal.kind == .event,
            action.participants.count < proposal.participants.count || proposal.unreadable.contains(.participants)
        {
            action.unreadable.insert(.participants)
            action.hasUnconfirmedPerson = true
        }
        if proposal.kind == .mail || proposal.kind == .message,
            action.to.count < proposal.to.count || proposal.unreadable.contains(.to)
        {
            action.unreadable.insert(.to)
            action.hasUnconfirmedPerson = true
        }
        // An address without its person says nothing about who it is (D1).
        for email in proposal.toEmails {
            let address = action.to.compactMap(\.address).first {
                $0.lowercased() == email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            if let address, !action.toEmails.contains(address) {
                action.toEmails.append(address)
            } else if address == nil {
                findings.append(.emailRemoved)
            }
        }

        var assignee = assignee(
            proposal.assignee, isUnreadable: proposal.unreadable.contains(.assignee), kind: proposal.kind,
            quote: quote, speaker: speaker)
        let isNamesake = isNamesake(of: proposal, on: assignee.person, quote: quote)
        let isUntaken = !isNamesake && isNotTaken(proposal, by: assignee.person, quote: quote)
        // Either way the card asks and nobody is put forward.
        let putsNobody = isNamesake || isUntaken
        if putsNobody { assignee = (nil, false, true, true) }
        action.assignee = assignee.person
        if assignee.isRefused || !assignee.isNamed && proposal.unreadable.contains(.assignee) {
            findings.append(.personRemoved)
            refused.insert(.assignee)
        }
        if assignee.asks { action.unreadable.insert(.assignee) }
        // A task the writer named nobody for, not even the speaker, is never filled in: the card asks. Another person's
        // ticket the words give to somebody else is left as it was, for it is no action of theirs.
        let isAnothersForSomebody =
            speaker.role == .other && assignee.isNamed && assignee.person?.speakerID != line.speaker?.id
        let isUnnamed =
            proposal.kind == .task && !assignee.asks && !proposal.namesSpeaker && !isAnothersForSomebody
            && ActionText.fullName(proposal.assignee?.name ?? "").isEmpty
        if isUnnamed {
            action.assignee = nil
            action.unreadable.insert(.assignee)
            // Words that name somebody are no gap an earlier mention of another person may fill.
            if assignee.isNamed { refused.insert(.assignee) }
        }

        if proposal.kind == .task, !putsNobody, action.assignee == nil, action.unreadable.contains(.assignee),
            let named = proposal.assignee, let hint = hint(for: named, kind: proposal.kind, quote: quote)
        {
            action.suggestedPeople = [hint]
        }

        if action.kind == .event {
            let line = material.lines[quote.line].folded.tokens
            action.guestsMeant = ActionPersonHint.guestsMeant(
                in: line[quote.position..<quote.position + quote.count].joined(separator: " "))
        }

        action.links = links(proposal.links, findings: &findings)
        if action.links.isEmpty, !proposal.links.isEmpty { refused.insert(.links) }

        // Beside such a doubt nobody is put forward: no suggestion, and nobody moved up the list.
        if action.kind == .task, action.assignee == nil, !putsNobody {
            action.suggestedOwnerID = onlySpeaker(named: proposal.assignee)
            action.offeredPeople = offeredVoice(proposal.assignee, quote: quote).map { [$0] } ?? []
            if action.offeredPeople.isEmpty, action.suggestedPeople.isEmpty, let named = proposal.assignee {
                action.offeredPeople = offeredNames(named, quote: quote)
            }
        }
        setDate(of: &action, from: proposal, quote: quote, findings: &findings, refused: &refused)
        if let day = action.unconfirmedDate ?? action.date,
            material.lines[quote.line...].contains(where: { resolver.replaces(day, in: $0.text) })
        {
            action.isDayHeldBack = true
        }
        setTime(of: &action, from: proposal, line: quote.line, findings: &findings, refused: &refused)
        if let minutes = proposal.durationMinutes,
            isLengthSaid(
                minutes, quote: quote,
                timePhrase: (action.time ?? action.suggestedTime) == nil ? nil : proposal.timePhrase)
        {
            action.durationMinutes = minutes
        } else if proposal.durationMinutes != nil || proposal.unreadable.contains(.duration) {
            findings.append(.durationRemoved)
            refused.insert(.duration)
        } else if proposal.kind == .event, let start = action.time.flatMap(ActionDateResolver.minutes) {
            // The model gave none. One the meeting said still wins over the half hour of the card.
            switch saidLength(
                quote: quote, timePhrase: proposal.timePhrase, datePhrase: proposal.datePhrase, start: start)
            {
            case .none: break
            case .minutes(let minutes): action.durationMinutes = minutes
            case .unclear: refused.insert(.duration)
            }
        } else if proposal.kind == .event, let start = action.suggestedTime.flatMap(ActionDateResolver.minutes) {
            switch saidLength(
                quote: quote, timePhrase: proposal.timePhrase, datePhrase: proposal.datePhrase, start: start)
            {
            case .none: break
            case .minutes(let minutes): action.suggestedTimeLength = minutes
            case .unclear: action.isSuggestedTimeLengthUnclear = true
            }
        }

        if let condition = proposal.condition, !Self.isBlank(condition) {
            // In the speaker's own words or not at all: the model's paraphrase is never put on a card.
            if let said = saidPhrase(condition, cap: Caps.condition, line: quote.line) {
                let text = clean(said.text, cap: Caps.condition, findings: &findings)
                action.condition = text.isEmpty ? nil : text
            } else {
                findings.append(.conditionUnquoted)
            }
            if action.condition == nil { refused.insert(.condition) }
            isConditional = true
        }
        let sentence = material.sentence(
            around: quote.position..<quote.position + quote.count, line: quote.line, reach: 40)
        var guarded = Guarded(
            proposal: action, speaker: speaker, utterance: line.utterance.id, position: quote.position,
            length: quote.count, places: lineNumbers(of: quote) ?? [],
            ownerID: isOneVoice(quote) ? line.speaker?.id : nil, refused: refused,
            isAssigneeNamed: assignee.isNamed && !isUnnamed,
            isOwnPromise: proposal.kind == .task && isOwnPromise(quote),
            isSpeakersByWriter: proposal.kind == .task && isSpeaker(proposal, of: line.speaker),
            isConditional: isConditional,
            hadContact: findings.contains { $0 == .emailRemoved || $0 == .linkRemoved },
            givenTitle: proposal.givenTitle, asksWhoDoesIt: assignee.asks || isUnnamed && assignee.isNamed,
            isNobodysYet: isUnnamed && !assignee.isNamed,
            similarName: similarName(of: action, written: proposal, quote: quote),
            namesSomebody: proposal.namesSpeaker || !ActionText.fullName(proposal.assignee?.name ?? "").isEmpty,
            named: Self.written(proposal), spoken: spoken)
        guarded.sentence = material.words(line: quote.line, sentence)
        guarded.quoted = quote.position - sentence.lowerBound..<quote.position - sentence.lowerBound + quote.count
        return (guarded, findings)
    }

    /// Whom the writer named for the people of the card.
    private static func written(_ proposal: Proposal) -> [ActionPerson] {
        switch proposal.kind {
        case .event: proposal.participants
        case .task: proposal.assignee.map { [$0] } ?? []
        default: proposal.to
        }
    }

    /// The claim names exactly another speaker of the meeting. One that names nobody here says nothing.
    private func isPromise(ofAnotherThan speaker: Speaker?, claim: String?) -> Bool {
        guard let speaker, let claim else { return false }
        let words = Set(ActionText.fullName(Self.stripped(claim, cap: Caps.name)))
        guard !words.isEmpty, words != Set(ActionText.fullName(speaker.label)) else { return false }
        return meeting.speakers.contains { Set(ActionText.fullName($0.label)) == words }
    }

    /// A promise the meeting took back ("…jednak wyśle dział obsługi, nie ja"), when the quote is in the transcript, its
    /// speaker is certain and its words do take something back; `nil` otherwise, and the card stays for the user to
    /// dismiss. `title` is the title of the promise. Whether the words are later than a promise and about it is decided
    /// for each promise (`ActionMerger`). `people` are the names the model gave for it.
    ///
    /// Said more than once, it counts the last time it takes the promise back, so that "Nie, nie wyślę oferty" also
    /// ends what was promised again in between; words that are for others than `people` count only when there are no
    /// better ones.
    func withdrawal(kind: ActionKind, title: String, quote: String, people: [String] = []) -> Withdrawal? {
        var findings: [Finding] = []
        let title = clean(title, cap: Caps.title, findings: &findings)
        // A title without a word names no promise: "___" is refused like an empty one.
        guard !ActionText.title(title).isEmpty, let match = matchQuote(quote) else { return nil }
        guard isOneVoice(match), let speaker = material.lines[match.line].speaker else { return nil }
        let names = people.prefix(Caps.people).map { ActionText.fullName(Self.stripped($0, cap: Caps.name)) }
            .filter { !$0.isEmpty }
        let others = material.otherNames(than: speaker)
        var last: Withdrawal?
        for place in match.places.suffix(Self.readPlaces).reversed() {
            guard assignment(in: match.moved(to: place, in: material)).takesBack else { continue }
            let line = material.lines[place.line]
            let words = place.position..<place.position + match.count
            let around = material.sentence(around: words, line: place.line, reach: 40)
            var withdrawal = Withdrawal(
                kind: kind, title: title, people: names, ownerID: speaker.id, utterance: line.utterance.id,
                position: place.position, length: match.count,
                evidence: ActionText.titleKeyWords(material.text(line: place.line, words: words)),
                names: material.names(
                    line: place.line, words: material.clause(around: words, line: place.line), kind: kind),
                sentence: material.names(
                    line: place.line, words: material.sentence(around: words, line: place.line), kind: kind),
                others: others)
            withdrawal.read(material.words(line: place.line, around), isEnglish: material.isEnglish)
            withdrawal.days = namedDays(in: material.text(line: place.line, words: around))
            if !withdrawal.isForOthers { return withdrawal }
            last = last ?? withdrawal
        }
        return last
    }

    /// The forms of a day's name that the date words lack ("piątkową wycenę"), each with the day it stands for.
    private static let dayAdjectives = [
        ("poniedzia[łl]kow(?:y|a|ą|e|ego|emu|ym|ej|ymi|ych)", "poniedziałek"),
        ("wtorkow(?:y|a|ą|e|ego|emu|ym|ej|ymi|ych)", "wtorek"),
        ("[śs]rodow(?:y|a|ą|e|ego|emu|ym|ej|ymi|ych)", "środa"),
        ("czwartkow(?:y|a|ą|e|ego|emu|ym|ej|ymi|ych)", "czwartek"),
        ("pi[ąa]tkow(?:y|a|ą|e|ego|emu|ym|ej|ymi|ych)", "piątek"),
        ("sobotn(?:i|ia|ią|ie|iego|iemu|im|iej|imi|ich)", "sobota"),
        ("niedzieln(?:y|a|ą|e|ego|emu|ym|ej|ymi|ych)", "niedziela"),
        ("jutrzejsz(?:y|a|ą|e|ego|emu|ym|ej|ymi|ych)", "jutro"),
    ]

    /// `Withdrawal.days` of a sentence.
    private func namedDays(in sentence: String) -> Set<ActionDay>? {
        // "On Friday after all" is that Friday, not a day after it; "after all the meetings" stays.
        let plain = ActionRegex.replacing(
            "(?i)\\bafter all\\b(?!\\s+(?:the|of|that|those|these)\\b)", in: sentence, with: "")
        let text = Self.dayAdjectives.reduce(plain) {
            ActionRegex.replacing("(?i)\\b\($1.0)\\b", in: $0, with: $1.1)
        }
        let days = resolver.resolve(text)
        let saysADay = ActionDateResolver.clauseWords(text).words.contains(where: ActionDateResolver.isDay)
        return days.isEmpty && !saysADay ? nil : days
    }

    /// The model's `promise` is a hint. It counts only when each of its quotes is in the transcript, all of them stand
    /// before the words that take it back, and whoever says those may: who promised, or who asked for it.
    func reach(quote: String?, promise: [String]) -> Reach {
        var reach = Reach()
        guard let said = quote.flatMap(matchQuote), let withdrawal = lineNumbers(of: said) else { return reach }
        reach.withdrawal = withdrawal
        var lines: [Int] = []
        var places: [Place] = []
        for words in promise {
            guard let match = matchQuote(words), let numbers = lineNumbers(of: match) else { return reach }
            lines += numbers
            places += match.places
        }
        guard let first = withdrawal.min(), let last = lines.max(), last < first,
            places.allSatisfy({ mayTakeBack(said.places, promisedAt: $0.line) })
        else { return reach }
        reach.promise = lines
        return reach
    }

    /// Every line with these words, for the second question about a withdrawal; empty when the transcript does not have
    /// them or not every place was looked at.
    func lines(saying words: String) -> [Int] {
        matchQuote(words).flatMap(lineNumbers) ?? []
    }

    /// The voice of a line when one resolved voice said it in a meeting where the user is marked, else `nil`: the rule
    /// of a card's speaker (`speakerInfo`), for the second question about a withdrawal.
    func certainVoice(ofLine number: Int) -> String? {
        guard meeting.speakers.contains(where: \.isSelf),
            let speaker = material.lines.first(where: { $0.utterance.id == number })?.speaker,
            speaker.isSelf || !NotesGuard.isGenericLabel(speaker.label) || !mayHaveManyVoices(speaker.channel)
        else { return nil }
        return speaker.id
    }

    /// `nil` when not every place of the words was looked at, so the lines that are known prove nothing.
    private func lineNumbers(of quote: QuoteMatch) -> [Int]? {
        quote.isComplete ? quote.places.map { material.lines[$0.line].utterance.id } : nil
    }

    /// Each of `said` is in a line of the voice of line `index`, or of the last other voice in the three lines before
    /// it: who asked for it.
    private func mayTakeBack(_ said: [Place], promisedAt index: Int) -> Bool {
        let own = material.lines[index].voice
        let asker = material.lines[max(0, index - 3)..<index].last { $0.voice != own }?.voice
        return said.allSatisfy { material.lines[$0.line].voice == own || material.lines[$0.line].voice == asker }
    }

    // MARK: Text

    private static func isBlank(_ text: String) -> Bool {
        MarkdownText.strippingBidiAndControls(text).allSatisfy(\.isWhitespace)
    }

    /// Rule 8, then D1 and V5: hidden characters out, addresses and foreign links out, cut to the cap.
    private func clean(
        _ raw: String, cap: Int, keepsLines: Bool = false, findings: inout [Finding]
    ) -> String {
        let text = Self.stripped(raw, cap: cap)
        let scrubbed = ActionContacts.scrubbed(
            keepsLines ? text.trimmingCharacters(in: .whitespacesAndNewlines) : Self.oneLine(text),
            keeping: material.ownLinks)
        findings.append(contentsOf: Array(repeating: .emailRemoved, count: scrubbed.addresses))
        findings.append(contentsOf: Array(repeating: .linkRemoved, count: scrubbed.links))
        let result = Self.capped(scrubbed.text, cap)
        if result.unicodeScalars.count == scrubbed.text.unicodeScalars.count { return result }
        // The cut may have gone through the user's own link, and half of a link is another link.
        return ActionContacts.scrubbed(result, keeping: material.ownLinks).text
    }

    /// A name to show: one line, stripped and capped.
    static func cleanName(_ raw: String) -> String {
        capped(oneLine(stripped(raw, cap: Caps.name)), Caps.name)
    }

    /// A speaker's label as a name to show, under the same policy as every other text: a label can be an address taken
    /// from a calendar. Empty when nothing else is in it.
    static func displayName(_ label: String) -> String {
        ActionContacts.scrubbed(cleanName(ActionContacts.scrubbed(stripped(label, cap: Caps.name)).text)).text
    }

    /// Without bidi and control characters. Only a few caps' worth of a huge text is read at all.
    private static func stripped(_ raw: String, cap: Int) -> String {
        MarkdownText.strippingBidiAndControls(String(String.UnicodeScalarView(raw.unicodeScalars.prefix(cap * 8))))
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// At most `cap` scalars, cut at a space when there is one.
    static func capped(_ text: String, _ cap: Int) -> String {
        let scalars = text.unicodeScalars
        guard scalars.count > cap else { return text }
        let head = scalars.prefix(cap)
        let cut = head.lastIndex { $0.properties.isWhitespace } ?? head.endIndex
        return String(String.UnicodeScalarView(head[..<cut])).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A clock time in digits ("8:15", "o 8.15") is compared as a time, because "quarter past eight" says no fifteen.
    /// Every other number must be said as a number.
    private func areNumbersSaid(in text: String) -> Bool {
        unsaidNumbers(in: text).isEmpty
    }

    /// The numbers of `text` that nobody said, each once; a clock time as it is written.
    private func unsaidNumbers(in text: String) -> [String] {
        let rest = NSMutableString(string: text)
        var times: [String] = []
        let written =
            "(?i)(?<![\\d:.,])\\d{1,2}:\\d{2}(?![\\d:])"
            + "|(?<=\\b(?:o|at|na) )\\d{1,2}\\.\\d{2}(?![\\d.])"
        // From the end, so that the ranges before stay where they are.
        for match in ActionRegex.ranges(written, in: text).reversed() {
            let time = (text as NSString).substring(with: match.range).replacingOccurrences(of: ".", with: ":")
            guard let minutes = ActionDateResolver.minutes(time), material.times.contains(minutes) else {
                times.insert((text as NSString).substring(with: match.range), at: 0)
                continue
            }
            rest.replaceCharacters(in: match.range, with: " ")
        }
        let claimed = ActionText.claimedNumbers(
            Self.withoutShiftedHours(rest as String, keeping: material.times), isEnglish: material.isEnglish)
        // An ordinal in another case, a numeral for people and the noun of a number confirm only the number of a thing
        // counted: "na czwartym" is a floor, not "o 4:00", "do 4" nor "4 grudnia".
        let counted = ActionText.countedNumbers(text, isEnglish: material.isEnglish)
        var unsaid = claimed.filter {
            !(material.numbers.contains($0) || material.otherNumbers.contains($0) && counted.contains($0))
        }
        var named: [String] = []
        for time in times {
            let parts = time.split { !$0.isNumber }.compactMap { Double($0) }
            guard parts.contains(where: unsaid.contains) else { continue }
            named.append(time)
            unsaid.removeAll(where: parts.contains)
        }
        named += unsaid.map { $0 == $0.rounded() && abs($0) < 1e15 ? String(Int($0)) : String($0) }
        var seen: Set<String> = []
        return named.filter { seen.insert($0).inserted }
    }

    /// "Wpół do trzeciej" is 2:30 and says no three, so its hour word is no number. A text of the model's own that has
    /// such a phrase is left without it only when its time was said (`times`); the transcript's lines pass none.
    private static func withoutShiftedHours(_ text: String, keeping times: Set<Int>? = nil) -> String {
        let folded = ActionText.folded(text)
        let places = ActionDateResolver.shiftedHours(folded.tokens).compactMap { phrase -> Range<String.Index>? in
            var words = phrase.hour
            if let times {
                guard !phrase.readings.isDisjoint(with: times) else { return nil }
                words = phrase.words
            }
            return folded.ranges[words.lowerBound].lowerBound..<folded.ranges[words.upperBound - 1].upperBound
        }
        var result = String.UnicodeScalarView()
        var index = text.unicodeScalars.startIndex
        for place in places where place.lowerBound >= index {
            result.append(contentsOf: text.unicodeScalars[index..<place.lowerBound])
            result.append(" ")
            index = place.upperBound
        }
        result.append(contentsOf: text.unicodeScalars[index...])
        return String(result)
    }

    // MARK: Quote and phrases

    /// The utterance that holds the quote, or `nil`.
    func locateQuote(_ quote: String?) -> Utterance? {
        quote.flatMap(matchQuote).map { material.lines[$0.line].utterance }
    }

    private struct QuoteMatch {
        var line: Int
        /// The first word in the line and the number of words.
        var position: Int
        var count: Int
        var text: String
        /// Every place with these words, in the order of the meeting.
        var places: [Place]
        /// The same words were said by another speaker too, or so often that not every place was looked at, so the line
        /// does not tell who promised.
        var isSharedBySpeakers = false
        /// `places` has every one of them.
        var isComplete = true

        /// The same words at another of their places.
        func moved(to place: Place, in material: Material) -> QuoteMatch {
            var match = self
            match.line = place.line
            match.position = place.position
            match.text = material.text(line: place.line, words: place.position..<place.position + count)
            return match
        }
    }

    private func matchQuote(_ quote: String) -> QuoteMatch? {
        var text = Self.stripped(quote, cap: Caps.quote).trimmingCharacters(in: .whitespacesAndNewlines)
        if let label = material.labels.first(where: { !$0.isEmpty && text.hasPrefix($0 + ":") }) {
            text = String(text.dropFirst(label.count + 1))
        }
        let words = ActionText.tokens(text)
        let (places, isComplete) = material.places(of: words)
        guard let first = places.first else { return nil }
        let voice = material.lines[first.line].voice
        return QuoteMatch(
            line: first.line, position: first.position, count: words.count,
            text: material.text(line: first.line, words: first.position..<first.position + words.count), places: places,
            isSharedBySpeakers: !isComplete || places.contains { material.lines[$0.line].voice != voice },
            isComplete: isComplete)
    }

    /// The quote for the card: the transcript's own text, with its addresses masked.
    private func shownQuote(_ quote: QuoteMatch) -> String {
        let line = material.lines[quote.line]
        let ranges = line.folded.ranges[quote.position..<quote.position + quote.count]
        guard !line.masks.isEmpty, let first = ranges.first, let last = ranges.last else { return quote.text }
        return ActionContacts.masked(line.text, part: first.lowerBound..<last.upperBound, masks: line.masks)
    }

    /// A source phrase where the transcript says it.
    private struct Said {
        var text: String
        var places: [Place]
        var count: Int
        /// Every place was looked at. Without that the phrase may mean something else somewhere.
        var isComplete: Bool
    }

    /// A source phrase as the transcript says it, and where. The quote's own line comes first: the other lines count
    /// only when it does not hold the phrase.
    private func saidPhrase(_ phrase: String?, cap: Int, line: Int) -> Said? {
        guard let phrase else { return nil }
        let words = ActionText.tokens(Self.stripped(phrase, cap: cap))
        let own = material.places(of: words, inLine: line)
        let (places, isComplete) = own.places.isEmpty ? material.places(of: words) : own
        guard let first = places.first else { return nil }
        let text = material.text(line: first.line, words: first.position..<first.position + words.count)
        return Said(
            text: Self.capped(Self.oneLine(text), cap), places: places, count: words.count, isComplete: isComplete)
    }

    /// What the phrase is read as at each place, together with the neighbours that belong to it, so that a phrase cut
    /// short ("wtorek" out of "w przyszły wtorek", "Friday" out of "Friday or Monday") does not hide a second reading.
    /// `isReading` is a word of the kind the phrase is looked for; it belongs only after an "or".
    /// Empty when the places are too many to be evidence of one reading.
    private func contexts(
        of phrase: Said, belongs: (String) -> Bool, isReading: (String) -> Bool = { _ in false },
        takesNext: (String) -> Bool = { _ in false }, takesPrevious: (String) -> Bool = { _ in false }
    ) -> Set<String> {
        guard phrase.isComplete else { return [] }
        let reach = 7
        var result: Set<String> = []
        for place in phrase.places {
            let line = material.lines[place.line]
            let tokens = line.folded.tokens
            var low = place.position
            var high = place.position + phrase.count
            func joins(_ word: String, _ hasAlternative: inout Bool) -> Bool {
                guard belongs(word) || (hasAlternative && isReading(word)) else { return false }
                if ActionDateResolver.alternatives.contains(word) { hasAlternative = true }
                return true
            }
            var hasAlternative = false
            while low > 0, place.position - low < reach, !material.isSentenceEnd(line: place.line, before: low),
                // "Nie, w piątek" answers a question; "nie w piątek" denies the day.
                !(["nie", "not", "no"].contains(tokens[low - 1])
                    && material.gap(line: place.line, before: low).contains(",")),
                joins(tokens[low - 1], &hasAlternative)
            {
                low -= 1
            }
            hasAlternative = false
            while high < tokens.count, high - place.position - phrase.count < reach,
                !material.isSentenceEnd(line: place.line, before: high), joins(tokens[high], &hasAlternative)
            {
                high += 1
            }
            // One or two more words, when nothing but a space or a hyphen stands before each: "after the release".
            for _ in 0..<2 {
                guard high > 0, high < tokens.count, takesNext(tokens[high - 1]),
                    material.gap(line: place.line, before: high).allSatisfy({ $0.isWhitespace || $0 == "-" })
                else { break }
                high += 1
            }
            if low > 0, takesPrevious(tokens[low]),
                material.gap(line: place.line, before: low).allSatisfy(\.isWhitespace)
            {
                low -= 1
            }
            result.insert(material.text(line: place.line, words: low..<high))
            // A phrase said in this many ways ("w") is no evidence of one day.
            if result.count > 24 { return [] }
        }
        return result
    }

    /// The sentences that hold the phrase, as they were said; of a line without punctuation, the words around it.
    /// With `joiningHalves` the dots of "2 p.m. to 3 p.m." end none.
    private func sentences(of phrase: Said, joiningHalves: Bool = false) -> Set<String> {
        let reach = 40
        func ends(_ line: Int, before word: Int) -> Bool {
            guard material.isSentenceEnd(line: line, before: word) else { return false }
            return !joiningHalves || !material.lines[line].isInHalfOfDay(before: word)
        }
        return Set(
            phrase.places.map { place in
                let end = material.lines[place.line].folded.tokens.count
                var low = place.position
                var high = place.position + phrase.count
                while low > 0, place.position - low < reach, !ends(place.line, before: low) {
                    low -= 1
                }
                while high < end, high - place.position < reach, !ends(place.line, before: high) {
                    high += 1
                }
                return material.text(line: place.line, words: low..<high)
            })
    }

    /// The sentence of the same line right after each one that holds the phrase: what the same speaker says next.
    private func sentences(after phrase: Said) -> [String] {
        phrase.places.compactMap { place in
            let line = material.lines[place.line]
            let end = line.folded.tokens.count
            func ends(before word: Int) -> Bool {
                material.isSentenceEnd(line: place.line, before: word) && !line.isInHalfOfDay(before: word)
            }
            var low = place.position + phrase.count
            while low < end, !ends(before: low) { low += 1 }
            guard low < end else { return nil }
            var high = low + 1
            while high < end, high - low < 40, !ends(before: high) { high += 1 }
            return material.text(line: place.line, words: low..<high)
        }
    }

    private func setDate(
        of action: inout Proposal, from proposal: Proposal, quote: QuoteMatch, findings: inout [Finding],
        refused: inout Set<Field>
    ) {
        let phrase = saidPhrase(proposal.datePhrase, cap: Caps.phrase, line: quote.line)
        // A mail or a message has no field for a day, so no doubt about one makes it ask.
        let hasDayField = [.event, .task].contains(action.kind)
        // "Za tydzień w piontek": the weekday cannot be read, so the day is unknown and the card asks. The quote is
        // read too, because the model may give the name it meant, which was not said.
        let heard = [action.quote] + (phrase.map { Array(sentences(of: $0)) } ?? [])
        let isGarbled =
            hasDayField && heard.contains(where: ActionDateResolver.saysGarbledWeekday)
        if isGarbled {
            action.unreadable.insert(.date)
            action.isDateUnconfirmed = true
            action.unconfirmedDate = proposal.date
        }
        if let said = phrase, !ActionContacts.isPresent(in: said.text) {
            action.datePhrase = said.text
            let phrases = contexts(
                of: said, belongs: ActionDateResolver.belongsToDate, isReading: ActionDateResolver.isDay,
                takesNext: ActionDateResolver.isReadWithTheNextWord,
                // "Wersję 2.1" is no date, and only the word before the number says it.
                takesPrevious: { ActionRegex.fullMatch("\\d{1,2}\\.\\d{1,2}", $0) != nil }
            )
            let readings = phrases.map(resolver.resolve)
            let days = readings.reduce(into: Set<ActionDay>()) { $0.formUnion($1) }
            // A place where the neighbours leave the day open ("nie w piątek") makes it open.
            if isGarbled {
                action.date = nil
            } else if days.count == 1, !readings.contains([]), let day = days.first,
                !sentences(of: said).contains(where: { resolver.isDoubted(day, by: $0) })
            {
                action.date = day
            } else if let end = endOfWeek(phrases, readAs: days),
                !sentences(of: said).contains(where: {
                    resolver.isDoubted(end.friday, by: $0)
                        // "Do końca tygodnia, a właściwie do czwartku": no Friday is suggested beside another day.
                        || end.isSuggestion && resolver.namesAnotherDay(than: end.friday, in: $0)
                }),
                // Nor before one: "… by the end of the week. I mean Sunday."
                !(end.isSuggestion
                    && sentences(after: said).contains { resolver.namesAnotherDay(than: end.friday, in: $0) })
            {
                action.date = end.friday
                action.isDateSuggested = end.isSuggestion
            }
            // The words and the model give two days: neither wins (LIN-124). Beside a suggested Friday the model's Sunday
            // of that week is the same answer. A day said in another line is only suggested below, unless it was counted
            // in weeks alone.
            if hasDayField, let date = action.date, let given = proposal.date, date != given,
                !(action.isDateSuggested && given == date.adding(days: 2)),
                said.places.contains(where: { $0.line == quote.line })
                    || phrases.contains(where: resolver.countsWeeksAlone)
            {
                action.dispute([date, given])
            }
            action.isDateFromWeeks = action.date != nil && phrases.contains(where: resolver.countsWeeksAlone)
            // "A fortnight today, so that's Tuesday the 26th": the two are a day apart, so neither is taken.
            if action.date != nil,
                ([quote.line] + said.places.map(\.line)).contains(where: {
                    resolver.saysCountAgainstDate(material.lines[$0].text)
                })
            {
                action.date = nil
                action.isDateSuggested = false
                action.isDateFromWeeks = false
            }
            // A day said elsewhere may be about something else ("umówię przegląd na sobotę"): it is only suggested.
            if let day = action.date, !said.places.contains(where: { $0.line == quote.line }) {
                action.date = nil
                action.isDateSuggested = false
                action.isDateFromWeeks = false
                action.isDateUnconfirmed = hasDayField
                action.unconfirmedDate = hasDayField ? day : nil
                refused.insert(.date)
                findings.append(.dateRemoved)
                return
            }
            // Another sentence of the line too, even its only deadline: "Wyślę ankietę. Fakturę dam do środy".
            action.isDateFromAnotherSentence = hasDayField && action.date != nil && !isBeside(said, quote)
        }
        if action.date == nil {
            let hasGiven = proposal.date != nil || proposal.unreadable.contains(.date)
            if hasGiven { findings.append(.dateRemoved) }
            if hasGiven || proposal.datePhrase.map(Self.isBlank) == false {
                refused.insert(.date)
                if hasDayField {
                    action.isDateUnconfirmed = true
                    action.unconfirmedDate = action.disputedDays.isEmpty ? proposal.date : nil
                    // The model's own day, with no words of the transcript for it, was not said.
                    if phrase == nil, !isGarbled { action.isDayHeldBack = true }
                }
            }
        } else if action.date != proposal.date {
            findings.append(.dateFixed)
        }
    }

    /// The card of a disputed day without a title or a description that names one of the two: the writer's words would
    /// say as certain what the card asks about. Done to the joined card, whose texts may come from several mentions.
    func withoutDisputedDays(_ action: Guarded) -> Guarded {
        var action = action
        let days = action.proposal.disputedDays
        guard !days.isEmpty else { return action }
        if resolver.names(oneOf: days, in: action.proposal.title) { action.proposal.title = "" }
        if resolver.names(oneOf: days, in: action.proposal.description) { action.proposal.description = "" }
        return action
    }

    /// Whether the phrase was said in the quote or in a sentence of it.
    private func isBeside(_ phrase: Said, _ quote: QuoteMatch) -> Bool {
        let quoted = quote.position..<quote.position + quote.count
        return phrase.places.contains { place in
            guard place.line == quote.line else { return false }
            let said = place.position..<place.position + phrase.count
            // The words between the two: no sentence ends among them.
            let low = min(said.upperBound, quoted.upperBound)
            let high = max(said.lowerBound, quoted.lowerBound)
            return low > high || !(low...high).contains { material.isSentenceEnd(line: place.line, before: $0) }
        }
    }

    /// The Friday of "do końca tygodnia" (`ActionDateResolver.endOfWeek`), when every place the phrase was said at
    /// reads so and nothing else gives a day.
    private func endOfWeek(_ phrases: Set<String>, readAs days: Set<ActionDay>) -> (
        friday: ActionDay, isSuggestion: Bool
    )? {
        let ends = phrases.compactMap(resolver.endOfWeek)
        guard let friday = ends.first?.friday, ends.count == phrases.count, days == [friday, friday.adding(days: 2)]
        else { return nil }
        return (friday, ends.allSatisfy(\.isSuggestion))
    }

    private func setTime(
        of action: inout Proposal, from proposal: Proposal, line: Int, findings: inout [Finding],
        refused: inout Set<Field>
    ) {
        let given = proposal.time.flatMap { ActionDateResolver.minutes(Self.stripped($0, cap: Caps.phrase)) }
        let hasGiven = proposal.time.map(Self.isBlank) == false || proposal.unreadable.contains(.time)
        if let said = saidPhrase(proposal.timePhrase, cap: Caps.phrase, line: line),
            !ActionContacts.isPresent(in: said.text)
        {
            action.timePhrase = said.text
            let saysHalfHours = said.places.allSatisfy { material.lines[$0.line].saysHalfHours }
            func read(_ words: String) -> String {
                saysHalfHours ? ActionDateResolver.writingOutHalfHours(words) : words
            }
            // What a number after the hour counts says whether it is minutes: "o dziesiątej dwie osoby".
            let around = contexts(
                of: said, belongs: ActionDateResolver.belongsToClock,
                takesNext: { $0.allSatisfy(\.isNumber) || ActionText.cardinal($0) != nil }
            ).map { ActionDateResolver.clock(read($0)) }
            if !around.isEmpty {
                let readings = around.reduce(ActionDateResolver.clock(read(said.text))) { $0.intersection($1) }
                if readings.count == 1 {
                    action.time = readings.first.map(ActionDateResolver.time)
                } else if let given, readings.contains(given) {
                    // "O trzeciej" is 3:00 or 15:00: the model may say which of them, and nothing else.
                    action.time = ActionDateResolver.time(given)
                }
            }
            // "From 2 to 3 pm" for 15:00: the model read the other end of what was said, so nothing says which.
            if let given, let time = action.time.flatMap(ActionDateResolver.minutes), time % 720 != given % 720,
                ActionDateResolver.saidTimes(read(said.text), rangeEnds: true).contains(given)
            {
                action.time = nil
            }
            // A sentence that moves a meeting says the old time too.
            if let time = action.time.flatMap(ActionDateResolver.minutes),
                sentences(of: said, joiningHalves: true).contains(where: {
                    ActionDateResolver.isOldTime(time, in: read($0))
                })
            {
                action.time = nil
            }
        }
        if action.time == nil {
            if hasGiven { findings.append(.timeRemoved) }
            if hasGiven || proposal.timePhrase.map(Self.isBlank) == false { refused.insert(.time) }
        } else if given.map(ActionDateResolver.time) != action.time {
            findings.append(.timeFixed)
        }
        if action.time == nil, action.kind == .event, let given,
            let said = saidPhrase(proposal.timePhrase, cap: Caps.phrase, line: line),
            !ActionContacts.isPresent(in: said.text), maySuggest(given, said: said)
        {
            action.suggestedTime = ActionDateResolver.time(given)
        }
    }

    /// The words name this hour, their neighbours do not make it another one, and nothing calls it off (LIN-124).
    private func maySuggest(_ minutes: Int, said: Said) -> Bool {
        guard ActionTimeHint.times(in: said.text).contains(minutes) else { return false }
        let around = contexts(
            of: said, belongs: ActionDateResolver.belongsToClock,
            takesNext: { $0.allSatisfy(\.isNumber) || ActionText.cardinal($0) != nil }
        )
        let isAnotherHour = around.contains { context in
            let all = ActionTimeHint.times(in: context, rangeEnds: true)
            if all.isEmpty { return false }
            return !all.contains(minutes) || ActionTimeHint.isRangeEnd(minutes, in: context)
        }
        guard !isAnotherHour, let first = said.places.map(\.line).min(),
            !sentences(of: said, joiningHalves: true).contains(where: { ActionTimeHint.isRefused(minutes, in: $0) })
        else { return false }
        // Whatever is said later can take the hour back too: "przesuńmy z 10 30 na 12".
        return !material.lines[first...].contains { ActionTimeHint.isRefused(minutes, in: $0.text) }
    }

    /// The length was said where the event was: in the quote's sentence, or in that of the one line that gave the hour.
    private func isLengthSaid(_ minutes: Int, quote: QuoteMatch, timePhrase: String?) -> Bool {
        func isSaid(around words: Range<Int>, line: Int) -> Bool {
            let sentence = material.sentence(around: words, line: line)
            return ActionDuration.said(in: Array(material.lines[line].folded.tokens[sentence])).contains(minutes)
        }
        if isSaid(around: quote.position..<quote.position + quote.count, line: quote.line) { return true }
        guard let said = saidPhrase(timePhrase, cap: Caps.phrase, line: quote.line), said.isComplete,
            Set(said.places.map(\.line)).count == 1
        else { return false }
        return said.places.contains { isSaid(around: $0.position..<$0.position + said.count, line: $0.line) }
    }

    private enum SaidLength {
        case none
        case minutes(Int)
        case unclear
    }

    /// The length the turn of the promise says, in words or as a range of hours from the card's start. Taken only when
    /// it stands in the sentence of the promise or of its time and is the only one of the turn; else the card asks. It
    /// asks also when that sentence says anything else of how long, or another hour, that no length is read from.
    private func saidLength(quote: QuoteMatch, timePhrase: String?, datePhrase: String?, start: Int) -> SaidLength {
        let tokens = material.lines[quote.line].folded.tokens
        var near = [material.sentence(around: quote.position..<quote.position + quote.count, line: quote.line)]
        if let said = saidPhrase(timePhrase, cap: Caps.phrase, line: quote.line) {
            near += said.places.filter { $0.line == quote.line }.map {
                material.sentence(around: $0.position..<$0.position + said.count, line: $0.line)
            }
        }
        func lengths(_ words: Range<Int>) -> (read: Set<Int>, isOpen: Bool) {
            let ranges = hourRanges(line: quote.line, in: words, start: start)
            return (
                ActionDuration.said(in: Array(tokens[words])).union(ranges.compactMap { $0 }), ranges.contains(nil)
            )
        }
        let close = near.reduce(into: Set<Int>()) { $0.formUnion(lengths($1).read) }
        let turn = lengths(0..<tokens.count)
        // "Wpół do trzeciej" and "quarter past two" say when, not how long.
        let time = timeWords(timePhrase, line: quote.line, start: start)
        let others = tokens.indices.map { time.contains($0) ? "" : tokens[$0] }
        guard !turn.isOpen, !ActionDuration.isVague(others), turn.read.isSubset(of: close), close.count <= 1 else {
            return .unclear
        }
        if let minutes = close.first { return .minutes(minutes) }
        var day: Set<Int> = []
        if let said = saidPhrase(datePhrase, cap: Caps.phrase, line: quote.line) {
            for place in said.places where place.line == quote.line {
                day.formUnion(place.position..<place.position + said.count)
            }
        }
        let isSpokenOf = near.contains { words in
            words.contains { index in
                let previous = index > 0 ? tokens[index - 1] : ""
                let next = index + 1 < tokens.count ? tokens[index + 1] : ""
                if time.contains(index) { return false }
                if !day.contains(index), ActionDuration.speaksOfLength(tokens[index], after: previous, before: next) {
                    return true
                }
                // Another hour than the card's: "do 15:30", "między 14 a 16", "until 4".
                let isAfterHour = previous == "to" && index > 1 && isAfterNumber(tokens[index - 2])
                guard tokens[index].contains(":") || Self.beforeAnHour.contains(previous) || isAfterHour else {
                    return false
                }
                let readings = clock(line: quote.line, index..<index + 1)
                return !readings.isEmpty && !readings.contains(start)
            }
        }
        return isSpokenOf ? .unclear : .none
    }

    /// The words that say the card's own time: the shortest runs of the time's phrase that read as `start`.
    private func timeWords(_ timePhrase: String?, line: Int, start: Int) -> Set<Int> {
        guard let said = saidPhrase(timePhrase, cap: Caps.phrase, line: line) else { return [] }
        var result: Set<Int> = []
        for place in said.places where place.line == line {
            var runs: [Range<Int>] = []
            for length in 1...max(1, said.count) {
                for first in place.position..<max(place.position, place.position + said.count - length + 1) {
                    let run = first..<first + length
                    if !runs.contains(where: run.contains), clock(line: line, run).contains(start) { runs.append(run) }
                }
            }
            for run in runs { result.formUnion(run) }
        }
        return result
    }

    private static let beforeAnHour: Set<String> = [
        "o", "od", "do", "miedzy", "at", "from", "until", "till", "between",
    ]

    private func isAfterNumber(_ word: String) -> Bool { word.first?.isNumber == true || word == "am" || word == "pm" }

    /// The readings of these words as a time; a bare number is read as one after "o".
    private func clock(line: Int, _ words: Range<Int>) -> Set<Int> {
        guard !words.isEmpty, words.upperBound <= material.lines[line].folded.tokens.count else { return [] }
        var said = material.text(line: line, words: words)
        if material.lines[line].saysHalfHours { said = ActionDateResolver.writingOutHalfHours(said) }
        let readings = ActionDateResolver.clock(said)
        return readings.isEmpty ? ActionDateResolver.clock("o " + said) : readings
    }

    /// The minutes of each range of hours in these words ("od 14 do 15:30", "from 2 to 3", "14:00-14:45"); `nil` for one
    /// that does not start at `start` or whose end has no one reading after it.
    private func hourRanges(line: Int, in words: Range<Int>, start: Int) -> [Int?] {
        let tokens = material.lines[line].folded.tokens
        func clock(_ range: Range<Int>) -> Set<Int> {
            range.upperBound <= words.upperBound ? self.clock(line: line, range) : []
        }
        func isDash(before index: Int) -> Bool {
            index > words.lowerBound && index < words.upperBound
                && material.gap(line: line, before: index).contains { "-–—".contains($0) }
        }
        /// "14", "14:30".
        func isHour(_ index: Int) -> Bool {
            let parts = tokens[index].split(separator: ":", omittingEmptySubsequences: false)
            return parts.count <= 2 && parts.allSatisfy { !$0.isEmpty && $0.count <= 2 && $0.allSatisfy(\.isNumber) }
        }
        func length(_ first: Set<Int>, _ last: Set<Int>) -> Int? {
            let ends = last.filter { $0 > start && $0 - start <= 12 * 60 }
            return first.contains(start) && ends.count == 1 ? ends.first.map { $0 - start } : nil
        }
        var result: [Int?] = []
        for index in words {
            if ["od", "from", "between", "miedzy"].contains(tokens[index]) {
                let joins: Set<String> =
                    switch tokens[index] {
                    case "between": ["and"]
                    case "miedzy": ["a", "i"]
                    default: ["do", "to", "till", "until"]
                    }
                let reach = index + 2..<max(index + 2, min(index + 6, words.upperBound))
                guard let join = reach.first(where: { joins.contains(tokens[$0]) }), !clock(index..<join).isEmpty
                else { continue }
                // "Od poniedziałku do piątku" is no range of hours: the word after it has to be a number or a time.
                let end = (1...3).reversed().lazy.map { clock(join + 1..<join + 1 + $0) }.first { !$0.isEmpty }
                guard let end else { continue }
                result.append(length(clock(index..<join), end))
            } else if isDash(before: index), isHour(index), isHour(index - 1) {
                // A date ("14-12-2026") is no range of hours.
                if isDash(before: index - 1) || isDash(before: index + 1) { continue }
                result.append(length(clock(index - 1..<index), clock(index..<index + 1)))
            }
        }
        return result
    }

    // MARK: Links

    /// V5: only a whole link of the user's own line, character for character, or nothing.
    private func links(_ proposed: [String], findings: inout [Finding]) -> [String] {
        var kept: [String] = []
        for link in proposed {
            let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
            if material.ownLinks.contains(text), kept.count < Caps.links {
                if !kept.contains(text) { kept.append(text) }
            } else {
                findings.append(.linkRemoved)
            }
        }
        return kept
    }

    // MARK: Persons and addresses

    private func people(_ proposed: [ActionPerson], findings: inout [Finding]) -> [ActionPerson] {
        var kept: [ActionPerson] = []
        for person in proposed {
            if kept.count < Caps.people, let name = supportedName(person.name) {
                kept.append(self.person(named: name))
            } else {
                findings.append(.personRemoved)
            }
        }
        return kept
    }

    // MARK: A name the card may only suggest (LIN-124)

    /// Of the people the writer named for this card, those the guard refused and may still be offered.
    private func hints(
        _ proposed: [ActionPerson], beside kept: [ActionPerson], kind: ActionKind, quote: QuoteMatch
    ) -> [ActionPerson] {
        var found: [ActionPerson] = []
        var taken = Set(kept.map { Set(ActionText.fullName($0.name)) })
        for person in proposed where supportedName(person.name) == nil {
            guard kept.count + found.count < Caps.people, let hint = hint(for: person, kind: kind, quote: quote),
                taken.insert(Set(ActionText.fullName(hint.name))).inserted
            else { continue }
            found.append(hint)
        }
        return found
    }

    /// The writer's name as a suggestion: only when it means one person of the meeting, or its words are in the quote
    /// in a form that can be recognised (`ActionPersonHint`). Never for two people of alike names, never for somebody
    /// the conversation excludes. It has an address only when it is the whole name of one guest.
    /// With `isSaidNear` (LIN-54, `offeredNames`) a name said at the quote is enough, though nobody confirms it and
    /// the speaker promises something.
    private func hint(
        for proposed: ActionPerson, kind: ActionKind, quote: QuoteMatch, isSaidNear: Bool = false
    ) -> ActionPerson? {
        let name = Self.cleanName(proposed.name)
        let claimed = ActionText.fullName(name)
        guard (1...3).contains(claimed.count), !ActionContacts.isPresent(in: name),
            !claimed.contains(where: { $0.contains(where: \.isNumber) })
        else { return nil }
        let everybody = attendees()
        func isMeant(_ attendee: Attendee) -> Bool {
            attendee.names.contains {
                ActionText.couldName(claimed, $0) && (kind != .task || isWritersName(claimed, of: $0))
            }
        }
        let meant = everybody.filter(isMeant)
        let isAlikeSomebody = everybody.contains { other in
            !isMeant(other)
                && other.names.joined().contains { word in claimed.contains { Self.isAlike($0, word) } }
        }
        let tokens = material.lines[quote.line].folded.tokens
        let quoted = quote.position..<quote.position + quote.count
        let isSaid = claimed.allSatisfy { !places(of: $0, line: quote.line, in: quoted).isEmpty }
        guard meant.count <= 1, !isAlikeSomebody, meant.count == 1 || isSaid || isSaidNear, !isExcluded(claimed),
            !isWithdrawn(claimed)
        else {
            return nil
        }
        // The user writes to and invites others, not themselves.
        if kind != .task, meant.first?.isSelf == true { return nil }
        // A guest who did not speak and whom nobody names comes from the writer alone: neither them nor their address.
        if let guest = meant.first, guest.speakerID == nil, !isNamedInMeeting(claimed) { return nil }
        if kind == .task {
            // A task is also left open by what the words say of it. A name is offered only where the name itself could
            // not be read: nobody confirms it, or the quote has it only as speech recognition wrote it.
            let isUnread = supportedName(name) == nil || isSaid && heardNames(claimed, in: quote).isEmpty
            guard isSaidNear && meant.isEmpty || isUnread else { return nil }
            // Words that name somebody else, or that the speaker does it, speak against the writer's person.
            let voice = material.lines[quote.line].speaker
            let isAnothers = everybody.contains { other in
                !isMeant(other) && (other.speakerID.map { $0 != voice?.id } ?? true)
                    && other.names.joined().contains { word in
                        quoted.contains { tokens.indices.contains($0) && material.isHeard(tokens[$0], as: word) }
                    }
            }
            let isSpeakers = meant.first?.speakerID.map { $0 == voice?.id } ?? false
            let words = assignment(in: quote)
            // "Zrobię to" with no other name in it is the speaker's own.
            let isHeard = isSaid || isSaidNear
            guard !isAnothers, isSpeakers || !words.speakerTakesOver && (isHeard || !words.speakerPromises) else {
                return nil
            }
        }
        var person = ActionPerson(name: name)
        guard let only = meant.first else { return person }
        let words = Set(claimed)
        if only.names.contains(where: { Set($0) == words }) { person.speakerID = only.speakerID }
        let guests = meeting.inviteGuests.filter { Set(ActionText.fullName($0.name)) == words }
        let addresses = Set(guests.map { $0.address.trimmingCharacters(in: .whitespaces).lowercased() })
        if addresses.count == 1, let address = guests.first?.address.trimmingCharacters(in: .whitespaces),
            Material.isPlainAddress(address)
        {
            person.address = address
        }
        return person
    }

    /// A speaker or a guest, with each full name they have here.
    private struct Attendee {
        var names: [[String]]
        var speakerID: String?
        var isSelf = false
    }

    /// The speakers with a real name and the guests. A guest who alone holds the name of one speaker is that speaker.
    private func attendees() -> [Attendee] {
        var result = material.namedSpeakers.map {
            Attendee(names: [ActionText.fullName($0.label)], speakerID: $0.id, isSelf: $0.isSelf)
        }
        let speakers = result.map { Set($0.names[0]) }
        // The same guest listed twice is still one.
        var listed: Set<[String]> = []
        let guests = meeting.inviteGuests.map { ActionText.fullName($0.name) }
            .filter { !$0.isEmpty && listed.insert($0.sorted()).inserted }
        for guest in guests {
            let held = speakers.indices.filter { !speakers[$0].isEmpty && speakers[$0].isSubset(of: guest) }
            if held.count == 1, guests.count(where: { speakers[held[0]].isSubset(of: $0) }) == 1 {
                result[held[0]].names.append(guest)
            } else {
                result.append(Attendee(names: [guest]))
            }
        }
        return result.filter { !$0.names[0].isEmpty }
    }

    /// Where these words of a line say the name, as it is or in a recognisable form, one word or one cut in two
    /// ("Lubo mirem"). Written with a capital letter, as a name is.
    private func places(of name: String, line: Int, in range: Range<Int>) -> [Range<Int>] {
        let said = material.lines[line]
        let tokens = said.folded.tokens
        return range.clamped(to: tokens.indices).flatMap { start -> [Range<Int>] in
            var found: [Range<Int>] = []
            // Two words that together are the name need no capital: "do ger trudy" is Gertruda.
            if said.isCapitalised(start),
                ActionPersonHint.isRecognisable(tokens[start], as: name, isEnglish: material.isEnglish)
            {
                found.append(start..<start + 1)
            }
            let next = start + 1
            if next < range.upperBound, next < tokens.count,
                material.gap(line: line, before: next).allSatisfy({ $0.isWhitespace || $0 == "-" }),
                ActionPersonHint.isRecognisable(
                    tokens[start] + tokens[next], as: name, isEnglish: material.isEnglish)
            {
                found.append(start..<next + 1)
            }
            return found
        }
    }

    /// Every word of the name stands somewhere in the conversation, as it is or in a recognisable form.
    private func isNamedInMeeting(_ claimed: [String]) -> Bool {
        claimed.allSatisfy { name in
            material.lines.indices.contains {
                !places(of: name, line: $0, in: material.lines[$0].folded.tokens.indices).isEmpty
            }
        }
    }

    /// A word of the name, whole or cut in two, stands where something is taken back.
    private func isWithdrawn(_ claimed: [String]) -> Bool {
        withdrawnWords.contains { words in
            let heard = words + zip(words, words.dropFirst()).map { $0 + $1 }
            return claimed.contains { name in
                heard.contains { ActionPersonHint.isRecognisable($0, as: name, isEnglish: material.isEnglish) }
            }
        }
    }

    /// Somewhere the conversation says it is not this person: "Marcelowi, nie Marcelinie", "not to Mark".
    private func isExcluded(_ claimed: [String]) -> Bool {
        material.lines.indices.contains { line in
            let tokens = material.lines[line].folded.tokens
            return claimed.contains { name in
                places(of: name, line: line, in: tokens.indices).contains { place in
                    if ActionPersonHint.isRefusal(clause(before: place.lowerBound, line: line)) { return true }
                    var index = place.lowerBound
                    while index > 0,
                        material.gap(line: line, before: index).allSatisfy({ $0.isWhitespace || "'’".contains($0) })
                    {
                        index -= 1
                        if ActionPersonHint.excluding.contains(tokens[index]) { return true }
                        guard ActionPersonHint.beforeName.contains(tokens[index]) else { return false }
                    }
                    return false
                }
            }
        }
    }

    /// The words from the last comma or full stop up to this one.
    private func clause(before word: Int, line: Int) -> String {
        var start = word
        while start > 0, material.gap(line: line, before: start).allSatisfy({ $0.isWhitespace || "'’".contains($0) }) {
            start -= 1
        }
        return material.lines[line].folded.tokens[start..<word].joined(separator: " ")
    }

    /// The name when it was said in the meeting and is nothing but a name. A number in it ("Mówca 2", or a phone
    /// number) must have been said as well.
    private func supportedName(_ raw: String) -> String? {
        let name = Self.cleanName(raw)
        guard !ActionContacts.isPresent(in: name), material.isNamed(name),
            ActionText.tokens(name).allSatisfy({ !$0.contains(where: \.isNumber) || material.words.contains($0) })
        else { return nil }
        return name
    }

    /// The person from nothing but a name: the address D1 allows and the speaker that name is the label of.
    private func person(named name: String) -> ActionPerson {
        let words = ActionText.fullName(name)
        return ActionPerson(
            name: name, address: material.guestAddresses[words.sorted()] ?? material.address(ofFirstName: words),
            speakerID: Self.onlyMatch(words, in: material.namedSpeakers) { $0.label }?.id)
    }

    /// The one entry whose full name is `words`, when no other entry could be meant by them.
    private static func onlyMatch<Entry>(
        _ words: [String], in entries: [Entry], name: (Entry) -> String
    ) -> Entry? {
        let wanted = Set(words)
        guard !wanted.isEmpty else { return nil }
        let possible = entries.filter { wanted.isSubset(of: ActionText.fullName(name($0))) }
        guard possible.count == 1, let only = possible.first, Set(ActionText.fullName(name(only))) == wanted else {
            return nil
        }
        return only
    }

    /// The writer's name is this person's, not one that is only like it ("Simon" for Simone, "Paul" for Paula, "Kat"
    /// for Kate): every word of the shorter name is a word of the longer one, in Polish in a case that is not the other
    /// name's. Only a task asks this; it takes a person off, never puts one on.
    private func isWritersName(_ claimed: [String], of name: [String]) -> Bool {
        let (short, long) = claimed.count <= name.count ? (claimed, name) : (name, claimed)
        return short.allSatisfy { word in
            long.contains { other in
                let written = claimed.count <= name.count ? word : other
                let part = claimed.count <= name.count ? other : word
                return written == part
                    || !material.isEnglish && ActionText.isForm(written, of: part)
                        && !ActionText.isNeverForm(written, of: part)
                        && !ActionSiblingNames.isWoman(written, of: part)
            }
        }
    }

    /// The word at `index` reads as a case of `part` but is another name: "Daniel" beside Daniela, "Paul" beside
    /// Paula, "Daniela" beside Daniel where no preposition makes it his own genitive, and "Danielą".
    private func isAnotherName(_ index: Int, line: Int, than part: String) -> Bool {
        let tokens = material.lines[line].folded.tokens
        let heard = tokens[index]
        guard !material.isEnglish, heard != part, ActionText.isForm(heard, of: part) else { return false }
        if ActionText.isNeverForm(heard, of: part) { return true }
        if !part.hasSuffix("a"), material.text(line: line, words: index..<index + 1).hasSuffix("ą") { return true }
        let takesGenitive = ["na", "od", "dla", "u", "do", "z", "ze", "o", "po", "pod", "za", "bez"]
        return ActionSiblingNames.isWoman(heard, of: part) && !(index > 0 && takesGenitive.contains(tokens[index - 1]))
    }

    /// A voice whose name differs from the writer's only by a final "-a" after a consonant ("Mirek" and "Mirka",
    /// "Dan" and "Dana"): a case of the one name and the nominative of the other, so the voice is not taken for it. The
    /// names alone are compared, not the sentences.
    private func isAnotherByFinalA(_ person: ActionPerson, proposed: ActionPerson?) -> Bool {
        guard person.speakerID != nil else { return false }
        let names = ActionText.fullName(person.name)
        let claimed = ActionText.fullName(Self.stripped(proposed?.name ?? "", cap: Caps.name))
        return claimed.contains { word in
            !names.contains(word) && names.contains { Self.addsFinalA($0, to: word) || Self.addsFinalA(word, to: $0) }
        }
    }

    /// `long` is `short`, which ends in a consonant, with "-a" after it; an "e" before that consonant may drop.
    private static func addsFinalA(_ long: String, to short: String) -> Bool {
        guard let last = short.last, !"aeiouy".contains(last) else { return false }
        if long == short + "a" { return true }
        return short.count > 3 && "klrc".contains(last) && short.dropLast().last == "e"
            && long == String(short.dropLast(2)) + String(last) + "a"
    }

    /// Somebody is on the task only by a name that is like theirs: the writer's, or, for another than the speaker, the
    /// only word of the sentence that reads like their name.
    private func isOnlyLike(_ person: ActionPerson, proposed: ActionPerson?, quote: QuoteMatch) -> Bool {
        let names = ActionText.fullName(person.name)
        let claimed = ActionText.fullName(Self.stripped(proposed?.name ?? "", cap: Caps.name))
        if !claimed.isEmpty, ActionNames.areSame(claimed, names), !isWritersName(claimed, of: names) { return true }
        guard person.speakerID != material.lines[quote.line].speaker?.id || person.speakerID == nil else {
            return false
        }
        let tokens = material.lines[quote.line].folded.tokens
        let quoted = quote.position..<quote.position + quote.count
        let sentence = material.sentence(around: quoted, line: quote.line, reach: 40)
        var isOther = false
        for index in sentence where material.lines[quote.line].isCapitalised(index) {
            for part in names where material.isHeard(tokens[index], as: part) {
                if !isAnotherName(index, line: quote.line, than: part) { return false }
                isOther = isOther || quoted.contains(index)
            }
        }
        return isOther
    }

    /// The quote speaks of the one who says it: "ja", "mine", or a verb in the first person, whatever the verb is. A
    /// promise to file the ticket or to have a look is left out: the task stays whose it was.
    private func isOwnPromise(_ quote: QuoteMatch) -> Bool {
        let words = quote.position..<quote.position + quote.count
        let tokens = material.lines[quote.line].folded.tokens[words]
        let filing = ["ticket", "tiket", "issue", "zaloz", "zaklad", "wpisz", "dodam", "zglosz", "utworz", "okiem"]
        let filingWords: Set<String> = ["file", "log", "open", "raise", "create", "add", "look"]
        let isFiling = tokens.contains { word in
            filingWords.contains(word) || filing.contains { word.hasPrefix($0) }
        }
        return !isFiling && words.contains { isFirstPerson($0, line: quote.line) }
    }

    /// The word is in the first person: a pronoun of the speaker's own, or in Polish the ending of "zamówię",
    /// "zamówiłem", "sprawdzam". A noun that ends the same way ("ofertę") passes too: in `ActionMerger` that costs a
    /// question, but it proves no promise, so `isNotTaken` does not read this.
    private func isFirstPerson(_ index: Int, line: Int) -> Bool {
        let folded = material.lines[line].folded.tokens[index]
        guard !material.isEnglish else { return ["i", "me", "my", "mine", "myself"].contains(folded) }
        if ["ja", "mnie", "mi", "mna", "sam", "sama", "moj", "moja", "moje", "moim", "mojej"].contains(folded) {
            return true
        }
        let written = material.text(line: line, words: index..<index + 1).lowercased()
        // Who wishes for it or waits for it does not take it.
        return !["się", "tę", "tam", "program", "chcę", "proszę", "czekam", "potrzebuję"].contains(written)
            && ["ę", "łem", "łam", "am"].contains { written.hasSuffix($0) }
    }

    /// The writer's "ja", or a name that is surely the speaker's.
    private func isSpeaker(_ proposal: Proposal, of voice: Speaker?) -> Bool {
        guard let voice else { return false }
        if proposal.namesSpeaker { return true }
        let claimed = ActionText.fullName(Self.stripped(proposal.assignee?.name ?? "", cap: Caps.name))
        return !claimed.isEmpty && somebodyElse(than: voice, in: proposal.assignee) == nil
    }

    /// The one speaker the writer's name can mean, to be offered first where the card asks.
    private func onlySpeaker(named proposed: ActionPerson?) -> String? {
        let claimed = ActionText.fullName(Self.stripped(proposed?.name ?? "", cap: Caps.name))
        guard !claimed.isEmpty else { return nil }
        let meant = material.namedSpeakers.filter { ActionText.couldName(claimed, ActionText.fullName($0.label)) }
        guard meant.count == 1, let only = meant.first,
            isWritersName(claimed, of: ActionText.fullName(only.label))
        else { return nil }
        return only.id
    }

    /// The voice the writer named by its label ("Mówca 2"), when one voice of the meeting has it (LIN-54). Only Claude's
    /// label, and not another voice where the words say the speaker takes it.
    private func offeredVoice(_ named: ActionPerson?, quote: QuoteMatch) -> ActionPerson? {
        guard meeting.trustsNameInQuote, let label = named?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        let voices = meeting.speakers.filter { $0.label == label }
        guard voices.count == 1, let voice = voices.first, !voice.isSelf, NotesGuard.isGenericLabel(voice.label),
            !assignment(in: quote).speakerTakesOver || voice.id == material.lines[quote.line].speaker?.id
        else { return nil }
        return ActionPerson(name: voice.label, speakerID: voice.id)
    }

    /// Whom a ticket suggests by a name said at its quote while a voice has no name (LIN-54): in the quote, in the
    /// three lines before it or the one after it. Never written in the field. Another the same words could mean comes
    /// with it, in the order the conversation says them, and none is offered where that one cannot (`rival(of:)`).
    private func offeredNames(_ proposed: ActionPerson, quote: QuoteMatch) -> [ActionPerson] {
        let claimed = ActionText.fullName(Self.cleanName(proposed.name))
        let near = max(0, quote.line - 3)...min(material.lines.count - 1, quote.line + 1)
        func isSaidNear(_ word: String) -> Bool {
            near.contains { !places(of: word, line: $0, in: material.lines[$0].folded.tokens.indices).isEmpty }
        }
        guard meeting.trustsNameInQuote,
            meeting.speakers.contains(where: { !$0.isSelf && NotesGuard.isGenericLabel($0.label) }),
            !claimed.isEmpty, claimed.allSatisfy(isSaidNear),
            let person = hint(for: proposed, kind: .task, quote: quote, isSaidNear: true),
            let rivals = rival(of: person.name)
        else { return [] }
        guard let other = rivals else { return [person] }
        let isEarlier =
            material.lines.indices.lazy.flatMap { line in
                places(of: claimed[0], line: line, in: material.lines[line].folded.tokens.indices)
                    .map { (line, $0.lowerBound) }
            }.first.map { $0 < (other.line, other.word) } ?? true
        let second = ActionPerson(name: other.name)
        return isEarlier ? [person, second] : [second, person]
    }

    /// A ticket's bare first name fits one named voice while another voice of the meeting has no name: that one may
    /// carry the name too, so the card asks (LIN-54). Not where the named voice says the quote and, by its own words,
    /// takes the task, and those words do not say the name: "I'll ask Nick" is about another Nick.
    private func isNamesake(of proposal: Proposal, on person: ActionPerson?, quote: QuoteMatch) -> Bool {
        guard proposal.kind == .task, meeting.trustsNameInQuote,
            proposal.target.map(MeetingActionMapping.writesPeopleAsText.contains) == true,
            meeting.speakers.contains(where: { !$0.isSelf && NotesGuard.isGenericLabel($0.label) }),
            let person, let named = proposal.assignee
        else { return false }
        let claimed = saidName(ActionText.fullName(Self.cleanName(named.name)))
        let meant = material.namedSpeakers.filter { ActionText.couldName(claimed, ActionText.fullName($0.label)) }
        guard claimed.count == 1, meant.count == 1, let voice = meant.first,
            person.speakerID == voice.id
                || ActionNames.areSame(ActionText.fullName(person.name), ActionText.fullName(voice.label))
        else { return false }
        let names = claimed + ActionText.fullName(voice.label).prefix(1)
        guard material.lines[quote.line].speaker?.id == voice.id, !names.contains(where: { isSaid($0, in: quote) })
        else { return true }
        let words = assignment(in: quote)
        // A promise to file the ticket is no promise to do it.
        return !(words.speakerTakesOver || words.speakerPromises && isOwnPromise(quote))
    }

    /// The writer gave the ticket to the one who says the quote. It is theirs only where the quote itself has their
    /// promise or takeover and speaks of nobody else (LIN-54): a bare "sure" promises nothing the guard can read.
    /// Both readings of that promise have to find it, the wide one and `speakerTakesTask`, so the narrow one can only
    /// make a card ask.
    private func isNotTaken(_ proposal: Proposal, by person: ActionPerson?, quote: QuoteMatch) -> Bool {
        guard proposal.kind == .task, meeting.trustsNameInQuote,
            proposal.target.map(MeetingActionMapping.writesPeopleAsText.contains) == true,
            proposal.namesSpeaker || !ActionText.fullName(proposal.assignee?.name ?? "").isEmpty,
            let person, let voice = material.lines[quote.line].speaker,
            person.speakerID == voice.id
                || ActionNames.areSame(ActionText.fullName(person.name), ActionText.fullName(voice.label))
        else { return false }
        var words = assignment(in: quote)
        guard words.speakerTakesOver || words.speakerPromises || isOwnPromise(quote) else { return true }
        words.denied = denied(in: quote, offset: words.offset)
        guard words.speakerTakesTask else { return true }
        let quoted = quote.position..<quote.position + quote.count
        return material.lines[quote.line].folded.tokens[quoted].contains(where: Self.addresseeWords.contains)
            || isFiledForStranger(quote)
            || mentions(in: quoted, line: quote.line).contains { $0.people.contains { $0?.speakerID != voice.id } }
    }

    /// The places, counted from `offset`, of the words up to the quote's end that "nie", "not" or "n't" stands before
    /// in their sentence, however far back. One thing ends that: the speaker's own flat promise (`isFlatPromise`).
    private func denied(in quote: QuoteMatch, offset: Int) -> Set<Int> {
        let tokens = material.lines[quote.line].folded.tokens
        var places: Set<Int> = []
        var isDenied = false
        for index in 0..<quote.position + quote.count {
            if material.startsSentence(line: quote.line, index) || isFlatPromise(at: index, line: quote.line) {
                isDenied = false
            }
            if isDenied { places.insert(index - offset) }
            if ["nie", "not", "cannot"].contains(tokens[index])
                || tokens[index] == "t" && index > 0 && !material.startsClause(line: quote.line, index)
            {
                isDenied = true
            }
        }
        return places
    }

    /// An English "I'll" or "I will" right after a comma, with no "if" or "unless" in what is left of its sentence
    /// and, before the comma in it, no word of the speaker or their team and no refusal that names nobody
    /// (`isBareRefusal`): "Kate will not be there, I'll file the ticket", not "I'm not sure, I'll take it if nobody
    /// else does", "That's not ours, I'll send it to the backend team" nor "Yeah, can't do this one, I'll send it on".
    private func isFlatPromise(at index: Int, line: Int) -> Bool {
        let tokens = material.lines[line].folded.tokens
        guard material.isEnglish, tokens[index] == "i", index + 1 < tokens.count,
            ["ll", "will"].contains(tokens[index + 1]), material.gap(line: line, before: index).contains(",")
        else { return false }
        let sentence = material.sentence(around: index..<index + 1, line: line)
        let before = sentence.lowerBound..<index
        let refuses = before.contains { place in
            Self.ownWords.contains(tokens[place])
                || (place == before.lowerBound || material.startsClause(line: line, place))
                    && Self.isBareRefusal(tokens[place..<index])
        }
        return !refuses && !tokens[index..<sentence.upperBound].contains { ["if", "unless"].contains($0) }
    }

    /// "Can't do this one", "Sorry, won't have time", "Not today": a clause that opens with its "not", so whoever
    /// says it may be the one who refuses. "Not a problem" and "Don't worry" refuse nothing.
    private static func isBareRefusal(_ clause: ArraySlice<String>) -> Bool {
        let words = Array(clause.drop { leadIns.contains($0) })
        guard let first = words.first else { return false }
        let second = words.count > 1 ? words[1] : ""
        let isNegated =
            ["not", "cannot"].contains(first) || second == "t"
            || second == "not" && ["am", "are", "can", "could", "do", "have", "is", "will", "would"].contains(first)
        return isNegated && !harmless.contains { words.starts(with: $0) }
    }

    private static let leadIns: Set<String> = [
        "actually", "and", "but", "definitely", "honestly", "just", "no", "oh", "ok", "okay", "probably", "really",
        "so", "sorry", "still", "unfortunately", "well", "yeah", "yep", "yes",
    ]
    private static let harmless = [
        ["not", "a", "problem"], ["not", "to", "worry"], ["don", "t", "worry"], ["do", "not", "worry"],
    ]

    /// The speaker, alone or with their team.
    private static let ownWords: Set<String> = ["i", "my", "mine", "me", "we", "us", "our", "ours"]

    /// "I'll log one for Priyanka", "założę ticket dla Priyanki": a verb of filing in the quote and, in its clause,
    /// "for" or "dla" with a name nobody here has.
    private func isFiledForStranger(_ quote: QuoteMatch) -> Bool {
        let tokens = material.lines[quote.line].folded.tokens
        return (quote.position..<quote.position + quote.count).contains { verb in
            let written = material.text(line: quote.line, words: verb..<verb + 1).lowercased()
            // "I'm adding" files; "the logging for Safari" does not.
            let isDoing = verb > 0 && ["m", "am", "just", "also", "actually", "now", "then"].contains(tokens[verb - 1])
            let forms = [written] + (isDoing ? ActionAssignment.plainForms(of: written) : [])
            guard forms.contains(where: Self.filingVerbs.contains) else { return false }
            var next = verb + 1
            while next + 1 < tokens.count, !material.startsClause(line: quote.line, next) {
                if ["for", "dla"].contains(tokens[next]), !material.startsClause(line: quote.line, next + 1),
                    isStranger(next + 1, line: quote.line)
                {
                    return true
                }
                next += 1
            }
            return false
        }
    }

    private static let filingVerbs: Set<String> = [
        "file", "log", "open", "raise", "create", "add", "post", "submit", "założę", "zakładam", "dodam", "dodaję",
        "dorzucę", "wpiszę", "wpisuję", "zgłoszę", "zgłaszam", "utworzę",
    ]

    /// "Wpiszę ci to", "I'll put it on her": the quote speaks to or of the one who gets it.
    private static let addresseeWords: Set<String> = [
        "ci", "cie", "tobie", "ciebie", "jej", "mu", "jemu", "niego", "niej", "you", "her", "him", "them",
    ]

    /// The first name alone, when the conversation never says the rest of the writer's name: the writer took it from
    /// the meeting's labels, so it says no more than the first name does.
    private func saidName(_ claimed: [String]) -> [String] {
        guard let first = claimed.first, claimed.count > 1,
            !claimed.dropFirst().contains(where: { isSaidInMeeting($0, after: first) })
        else { return claimed }
        return [first]
    }

    /// A surname said anywhere, in any case or cut in two. An initial only right after its first name, written as one:
    /// "a" and "I" stand in any sentence.
    private func isSaidInMeeting(_ word: String, after first: String) -> Bool {
        material.lines.contains { line in
            let tokens = line.folded.tokens
            return tokens.indices.contains { index in
                if word.count == 1 {
                    return index > 0 && tokens[index] == word && line.isCapitalised(index)
                        && material.isHeard(tokens[index - 1], as: first)
                }
                return material.isHeard(tokens[index], as: word)
                    || index + 1 < tokens.count && material.isHeard(tokens[index] + tokens[index + 1], as: word)
            }
        }
    }

    /// The quote says this name in some form: in a case, as speech recognition cut it, or in a word written like a
    /// name that begins as it does ("Mareczek", "Nicky"). A word too many only costs a question.
    private func isSaid(_ name: String, in quote: QuoteMatch) -> Bool {
        let line = material.lines[quote.line]
        let quoted = quote.position..<quote.position + quote.count
        return !places(of: name, line: quote.line, in: quoted).isEmpty
            || quoted.contains { index in
                let word = line.folded.tokens[index]
                return material.isHeard(word, as: name)
                    || word.count > 3 && line.isCapitalised(index) && Self.isAlike(word, name)
            }
    }

    /// The one other person the writer's name could mean: this first name with a surname the writer left out, or a name
    /// alike it, with where it is first said. `.some(nil)` for nobody else. `nil` where nothing can be suggested: two
    /// carry the name ("both Chrises"), more than one other, or the other cannot be given as a name in its base form (a
    /// case of a name, the same name spelled another way, an ordinary word written with a capital).
    private func rival(of name: String) -> (name: String, line: Int, word: Int)?? {
        let claimed = ActionText.fullName(name)
        guard let first = claimed.first, let written = name.split(whereSeparator: \.isWhitespace).first,
            isBaseForm(String(written), isWriters: true)
        else { return nil }
        var small: Set<String> = []
        var split: Set<String> = []
        let start = max(4, first.count - 1)
        for said in material.lines {
            let tokens = said.folded.tokens
            guard !tokens.contains(where: { $0 == first + "s" || $0 == first + "es" }) else { return nil }
            for index in tokens.indices {
                if !said.isCapitalised(index) { small.insert(tokens[index]) }
                // Speech recognition cuts a name in two ("Joel Elle"): neither half is another person.
                let next = index + 1
                if tokens[index].count < first.count, tokens.indices.contains(next),
                    Self.spelled(tokens[index] + tokens[next]).hasPrefix(Self.spelled(first).prefix(start))
                {
                    split.insert(tokens[index])
                }
            }
        }
        var found: [Substring: (name: String, line: Int, word: Int)?] = [:]
        func note(_ key: String, _ name: String?, _ line: Int, _ word: Int) {
            let key = key.prefix(4)
            if case .some(.some) = found[key] { return }
            found.updateValue(name.map { ($0, line, word) }, forKey: key)
        }
        for (line, said) in material.lines.enumerated() {
            let tokens = said.folded.tokens
            for index in tokens.indices where said.isCapitalised(index) {
                let token = tokens[index]
                let word = material.text(line: line, words: index..<index + 1)
                if token == first || material.isHeard(token, as: first) {
                    let next = index + 1
                    guard claimed.count == 1, tokens.indices.contains(next), said.isCapitalised(next),
                        tokens[next].count > 1, !small.contains(tokens[next]),
                        !material.startsClause(line: line, next), !ActionDateResolver.isDay(tokens[next])
                    else { continue }
                    // Beside the first name as the writer has it, a surname stands in its base form too.
                    let isBase =
                        word.lowercased() == written.lowercased()
                        && !(Self.isAlike(tokens[next], first) && tokens[next].count <= first.count)
                    let full = "\(word) \(material.text(line: line, words: next..<next + 1))"
                    note(tokens[next], isBase ? full : nil, line, index)
                } else if !material.startsSentence(line: line, index), token.count >= 3, Self.isAlike(token, first),
                    !ActionDateResolver.isDay(token), !ActionDateResolver.belongsToDate(token),
                    !small.contains(token), !split.contains(token)
                {
                    let isName =
                        Self.spelled(token) != Self.spelled(first) && !Self.capitalisedWords.contains(token)
                        && isBaseForm(word)
                    note(token, isName ? word : nil, line, index)
                }
            }
        }
        guard found.count <= 1 else { return nil }
        guard let only = found.values.first else { return .some(nil) }
        return only.map { .some($0) }
    }

    /// English words speech recognition writes with a capital inside a sentence and that begin like a name.
    private static let capitalisedWords: Set<String> = [
        "all", "and", "are", "but", "call", "can", "car", "could", "did", "yeah", "yes", "let", "not", "now", "the",
        "then", "this", "that", "they", "there", "was", "well", "what", "when", "who", "will",
    ]

    /// A name without what only its spelling tells apart: "Femmy" is "Femi", "Thomas" is "Tomas".
    private static func spelled(_ name: String) -> String {
        let plain = name.replacingOccurrences(of: "th", with: "t").replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "ck", with: "k").replacingOccurrences(of: "y", with: "i")
        return plain.reduce(into: "") { if $0.last != $1 { $0.append($1) } }
    }

    /// A word that can be shown as a name as it stands. An English name does not change with the case. In Polish: one
    /// that ends in a consonant, but not in "-em", or in "a" where the meeting has no form that makes it a man's name
    /// in another case ("Marka" beside "Marek", "Adriana" beside "Adrian"). Anything else is a case or may be one.
    /// The writer gives a name in its base form as a rule, so theirs may end in another vowel ("Jerzy", "Antoni").
    private func isBaseForm(_ word: String, isWriters: Bool = false) -> Bool {
        let written = word.lowercased()
        // "Nikosia" is "Nikoś" in another case, also where the talk is mostly English.
        if written.hasSuffix("ia"), written.count > 3 {
            let stem = String(written.dropLast(3))
            let soft = Set(["ś", "ć", "ń", "ź"].map { stem + $0 })
            let isCaseOfAnother = material.lines.indices.contains { line in
                material.lines[line].folded.tokens.indices.contains {
                    soft.contains(material.text(line: line, words: $0..<$0 + 1).lowercased())
                }
            }
            if isCaseOfAnother { return false }
        }
        if material.isEnglish { return true }
        guard let last = written.last else { return false }
        guard last == "a" else {
            let endings = isWriters ? "ąęu" : "ąeęioóuy"
            return !endings.contains(last) && !written.hasSuffix("em") && !written.hasSuffix("owi")
        }
        let stem = String(ActionText.fold(written).dropLast())
        var others = [stem + "owi", stem + "em", stem + "iem"]
        // Not for "-ia": "Kasi" is Kasia herself in another case.
        if !stem.hasSuffix("i") { others.append(stem) }
        if stem.hasSuffix("k") { others.append(stem.dropLast() + "ek") }
        return !material.lines.contains { line in line.folded.tokens.contains { others.contains($0) } }
    }

    /// LIN-124: a mail or an event must not go to somebody whose name is only like the one said. Against one: a word
    /// of the quote is certainly the other name of their pair, said as whom it is for (`ActionSiblingNames`:
    /// "Simonowi" beside Simone), and nobody else's here. Backed: the sentence says their name, or a name of somebody
    /// they could be ("Marka" from the writer, for Marek). Any doubt keeps them.
    private func similarName(of proposal: Proposal, written: Proposal, quote: QuoteMatch) -> PeopleSaid {
        var result = PeopleSaid()
        // Whom the writer named too: one the card neither has nor suggests would still be named as left out.
        let people: [ActionPerson] =
            switch proposal.kind {
            case .mail: proposal.to + proposal.suggestedPeople + written.to
            case .event: proposal.participants + proposal.suggestedPeople + written.participants
            default: []
            }
        guard !people.isEmpty else { return result }
        let line = material.lines[quote.line]
        let quoted = quote.position..<quote.position + quote.count
        let sentence = material.sentence(around: quoted, line: quote.line, reach: 40)
        let words = material.words(line: quote.line, sentence)
        let isEnglish = material.names(line: quote.line, words: sentence, kind: proposal.kind).isEnglish
        let named = sentence.filter {
            let word = line.folded.tokens[$0]
            return line.isCapitalised($0) && !ActionDateResolver.isDay(word) && !ActionDateResolver.belongsToDate(word)
        }
        func says(_ word: String, _ name: String) -> Bool {
            word == name
                || !isEnglish && ActionText.isForm(word, of: name) && !ActionText.isNeverForm(word, of: name)
        }
        let everybody = attendees()
        let known = Set(everybody.flatMap(\.names).joined())
        for person in people {
            let full = ActionText.fullName(person.name)
            guard let first = full.first else { continue }
            func couldBe(_ attendee: Attendee) -> Bool {
                attendee.names.contains { ActionText.couldName(full, $0) }
            }
            let others = named.filter { index in
                quoted.contains(index)
                    && ActionSiblingNames.isOtherAddressee(
                        index - sentence.lowerBound, in: words, beside: first, kind: proposal.kind,
                        isEnglish: isEnglish)
            }
            let theirs = full + everybody.filter(couldBe).flatMap(\.names).joined()
            // "Danielą" reads like Daniel's own name once folded.
            let isBacked = named.contains { index in
                theirs.contains { says(line.folded.tokens[index], $0) && !($0 == first && others.contains(index)) }
            }
            if isBacked {
                result.backed.insert(full)
                continue
            }
            let elses = everybody.filter { !couldBe($0) }.flatMap(\.names).joined()
            // A name in "-a" that nobody here has may be the writer's genitive of a man's ("Daniela").
            guard isEnglish || first.last != "a" || known.contains(first) else { continue }
            if others.contains(where: { index in !elses.contains { says(line.folded.tokens[index], $0) } }) {
                result.against.insert(full)
            }
        }
        return result
    }

    /// Who does it (rule 4). **Whom the writer names stands on the card, or the card asks**: when the words do not bear
    /// that person out, the speaker is never written in for them. The card also asks when somebody else's words give the
    /// user the task, and when the writer gave two people or something that cannot be read and the words name nobody. A
    /// trusted writer's name is borne out by the quote saying it (`participant`).
    private func assignee(
        _ proposed: ActionPerson?, isUnreadable: Bool, kind: ActionKind, quote: QuoteMatch, speaker: ActionSpeaker
    ) -> (person: ActionPerson?, isNamed: Bool, isRefused: Bool, asks: Bool) {
        let found = assigneeBorneOut(
            proposed, isUnreadable: isUnreadable, kind: kind, quote: quote, speaker: speaker)
        if kind == .task, let person = found.person,
            isOnlyLike(person, proposed: proposed, quote: quote) || asksAnotherParticipant(than: person, quote: quote)
                || isAnotherByFinalA(person, proposed: proposed)
        {
            return (nil, false, true, true)
        }
        return found
    }

    private func assigneeBorneOut(
        _ proposed: ActionPerson?, isUnreadable: Bool, kind: ActionKind, quote: QuoteMatch, speaker: ActionSpeaker
    ) -> (person: ActionPerson?, isNamed: Bool, isRefused: Bool, asks: Bool) {
        let read = assigneeInWords(proposed, kind: kind, quote: quote, speaker: speaker)
        guard kind == .task else { return read }
        let voice = material.lines[quote.line].speaker
        /// The user's own task from somebody else's words stays a question.
        func isGivenToTheUser(_ person: ActionPerson?) -> Bool {
            voice?.isSelf == false && meeting.speakers.contains { $0.isSelf && $0.id == person?.speakerID }
        }
        let claimed = somebodyElse(than: voice, in: proposed)
        // Also where the words only leave the task open; not where they name somebody.
        if meeting.trustsNameInQuote, !isUnreadable, !read.isNamed, let claimed,
            let person = participant(claimed, saidIn: quote), !isGivenToTheUser(person)
        {
            return (person, true, false, false)
        }
        guard !read.asks else { return read }
        var asks = isGivenToTheUser(read.person) || isUnreadable && !read.isNamed
        if let claimed {
            // Only a person the words name bears the writer out; the speaker by default bears out nobody.
            let isNamedSo = read.person.map { ActionNames.areSame(claimed, ActionText.fullName($0.name)) } ?? false
            asks = asks || !(read.isNamed && isNamedSo)
        }
        return asks ? (nil, false, true, true) : read
    }

    /// The participant the writer's name means, when the quote says that name, written as a name, and it can mean nobody
    /// else: not two people of one name or of alike names ("Ola" and "Olek"), nobody from outside the meeting, and not
    /// where the quote names a second person or asks ("czy weźmie").
    private func participant(_ claimed: [String], saidIn quote: QuoteMatch) -> ActionPerson? {
        let tokens = material.lines[quote.line].folded.tokens
        let isSaid = heardNames(claimed, in: quote).contains { places in
            places.allSatisfy {
                tokens[$0] != "ale"
                    && ActionNames.isCapitalised(material.text(line: quote.line, words: $0..<$0 + 1))
            }
        }
        guard isSaid else { return nil }
        let speakers = material.namedSpeakers.map { (name: $0.label, id: Optional($0.id)) }
        let labels = Set(speakers.map { Set(ActionText.fullName($0.name)) })
        let guests = meeting.inviteGuests.filter { !labels.contains(Set(ActionText.fullName($0.name))) }
        let everybody = speakers + guests.map { (name: $0.name, id: String?.none) }
        let meant = everybody.indices.filter { ActionText.couldName(claimed, ActionText.fullName(everybody[$0].name)) }
        guard meant.count == 1, let only = meant.first else { return nil }
        let isAlikeSomebody = everybody.indices.contains { other in
            other != only
                && ActionText.fullName(everybody[other].name).contains { word in
                    claimed.contains { Self.isAlike($0, word) }
                }
        }
        guard !isAlikeSomebody else { return nil }
        // Not where the quote names a second person, or puts the name in a question.
        let quoted = quote.position..<quote.position + quote.count
        let evidence = assignment(in: quote)
        let isUnsure = mentions(in: quoted, line: quote.line).contains { mention in
            evidence.doubts(mention.words)
                || mention.people.contains {
                    $0.map { !ActionNames.areSame(claimed, ActionText.fullName($0.name)) } ?? true
                }
        }
        guard !isUnsure, !namesAnOutsidersTask(quote, writer: claimed) else { return nil }
        let id = everybody[only].id
        let name = id == nil ? supportedName(everybody[only].name) : Self.displayName(everybody[only].name)
        guard let name, !name.isEmpty else { return nil }
        var person = person(named: name)
        person.speakerID = id
        return person
    }

    /// Two names that begin the same way, up to the last letter of the shorter one: "Ola" and "Olek", "Julia" and
    /// "Julian", "Ola" and "Ola".
    private static func isAlike(_ first: String, _ second: String) -> Bool {
        let shared = zip(first, second).prefix { $0 == $1 }.count
        return shared >= max(2, min(first.count, second.count) - 1)
    }

    /// The words of the writer's name for who does it, when that is not surely the one who says the line: "Ola" of "Ola
    /// Kwiat" beside an "Ola Bąk" may be the other one.
    private func somebodyElse(than voice: Speaker?, in proposed: ActionPerson?) -> [String]? {
        let claimed = ActionText.fullName(Self.stripped(proposed?.name ?? "", cap: Caps.name))
        guard !claimed.isEmpty else { return nil }
        let own = voice.map { ActionText.fullName($0.label) } ?? []
        guard !own.isEmpty, ActionNames.areSame(claimed, own) else { return claimed }
        let isShared = meeting.speakers.contains {
            $0.id != voice?.id && ActionNames.areSame(claimed, ActionText.fullName($0.label))
        }
        return isShared && Set(claimed) != Set(own) ? claimed : nil
    }

    /// Whom the words give it to. Words that hand a task to somebody else than the one who speaks come first
    /// (`handedOff`): then it is the one person they are sure of, or nobody and the card asks. Else what the words say of
    /// an assignment or a takeover (`statedAssignee`), else whom the speaker's ticket is for (`ticketFor`), else the
    /// line's speaker, and nobody when the speaker is not certain.
    private func assigneeInWords(
        _ proposed: ActionPerson?, kind: ActionKind, quote: QuoteMatch, speaker: ActionSpeaker
    ) -> (person: ActionPerson?, isNamed: Bool, isRefused: Bool, asks: Bool) {
        let stated = statedAssignee(proposed, kind: kind, quote: quote, speaker: speaker)
        if kind == .task {
            switch handedOff(proposed, quote: quote, speaker: speaker) {
            case .person(let person): return (person, true, false, false)
            case .unclear: return (nil, false, true, true)
            // The words give it to whom the writer names, and that is nobody who can be told apart here.
            case nil where stated.isGivenAway: return (nil, false, true, true)
            case nil: break
            }
        }
        if kind == .task, !stated.isNamed {
            switch ticketFor(quote) {
            case .person(let person): return (person, true, false, false)
            case .unclear: return (nil, false, true, true)
            case nil: break
            }
        }
        return (stated.person, stated.isNamed, stated.isRefused, false)
    }

    /// The person the quote gives the task to, when that is the full name of exactly one participant; else the line's
    /// speaker. A person the quote only mentions ("Ola o to prosiła") does not get the task.
    private func statedAssignee(
        _ proposed: ActionPerson?, kind: ActionKind, quote: QuoteMatch, speaker: ActionSpeaker
    ) -> (person: ActionPerson?, isNamed: Bool, isRefused: Bool, isGivenAway: Bool) {
        let row = material.lines[quote.line].speaker
        var own: ActionPerson?
        if kind == .task, speaker.role != .unsure, let row {
            let label = Self.displayName(material.lines[quote.line].utterance.speaker)
            if !label.isEmpty { own = person(named: label) }
            own?.speakerID = row.id
        }
        let evidence = assignment(in: quote)
        let takesOver = own != nil && evidence.speakerTakesOver
        guard let proposed, !Self.isBlank(proposed.name) else {
            return (own, takesOver, proposed?.address != nil, false)
        }
        let words = ActionText.fullName(Self.stripped(proposed.name, cap: Caps.name))
        if let row, Set(words) == Set(ActionText.fullName(row.label)), own != nil {
            return (own, takesOver, false, false)
        }
        let heard = heardNames(words, in: quote).filter { evidence.assigns(to: $0) }
        guard !heard.isEmpty else { return (own, takesOver, true, false) }
        /// Somebody else these words could name just as well ("Anna" is Ann's name in another case too).
        func isShared(with names: [[String]]) -> Bool {
            names.contains { name in
                name.sorted() != words.sorted()
                    && heard.contains {
                        ActionText.couldName(Array(material.lines[quote.line].folded.tokens[$0]), name)
                    }
            }
        }
        let speakerNames = material.namedSpeakers.map { ActionText.fullName($0.label) }
        if let participant = Self.onlyMatch(words, in: material.namedSpeakers, name: { $0.label }) {
            let name = Self.displayName(participant.label)
            guard !name.isEmpty, !isShared(with: speakerNames) else { return (own, takesOver, true, !takesOver) }
            var person = person(named: name)
            person.speakerID = participant.id
            return (person, true, false, false)
        }
        // A guest of the invite who was never heard, unless the name could also be one of the speakers.
        let couldBeSpeaker = speakerNames.contains { !Set(words).isDisjoint(with: $0) }
        if !couldBeSpeaker, let guest = Self.onlyMatch(words, in: meeting.inviteGuests, name: { $0.name }),
            !isShared(with: speakerNames + meeting.inviteGuests.map { ActionText.fullName($0.name) }),
            let name = supportedName(guest.name)
        {
            return (person(named: name), true, false, false)
        }
        return (own, takesOver, true, !takesOver)
    }

    private enum HandOff {
        case person(ActionPerson)
        /// The words give the task away and nobody can tell to whom: the card asks.
        case unclear
    }

    /// Somebody a sentence names: the words of the line, and everybody they can be.
    private struct Mention {
        var words: Range<Int>
        var people: [ActionPerson?]
    }

    /// Words of the quote's sentence that give the task away (`ActionHandOff`, and `ActionAssignment` for a name).
    /// `nil` when they do not. The one person is sure when the words name them, when the sentence calls one participant
    /// ("Ola, przypiszę to tobie"), or, spoken to "you", when the meeting has two people and the speaker is certain.
    private func handedOff(_ proposed: ActionPerson?, quote: QuoteMatch, speaker: ActionSpeaker) -> HandOff? {
        let line = material.lines[quote.line]
        let quoted = quote.position..<quote.position + quote.count
        let sentence = material.sentence(around: quoted, line: quote.line, reach: 40)
        let words = handOffWords(of: quote, in: sentence)
        var whole = quote
        (whole.position, whole.count) = (sentence.lowerBound, sentence.count)
        let evidence = assignment(in: quote)
        let wide = assignment(in: whole)

        let found = words.found
        var isSomebody = found.isSomebody
        var targets: [[ActionPerson?]] = []
        var called: [ActionPerson?] = []
        for mention in mentions(in: sentence, line: quote.line) {
            let name = mention.words.lowerBound - sentence.lowerBound..<mention.words.upperBound - sentence.lowerBound
            // "Ola, przypiszę to tobie": the call is in the sentence that says "tobie".
            if words.isAddressed(name), found.listenerAt.contains(where: { words.isInOneSentence($0, name.lowerBound) })
            {
                called += mention.people
            }
            let isNominative = mention.people.contains { person in
                person.map {
                    ActionText.fullName($0.name).starts(with: line.folded.tokens[mention.words])
                } ?? false
            }
            if quoted.contains(mention.words.lowerBound) {
                // "Czy Ola to zrobi" gives nobody anything.
                if evidence.doubts(mention.words) { continue }
                // Beside the speaker's own promise "zrobi to Ola" may be about another thing than the card.
                let isBehindVerb = isNominative && words.isDoneBeforeTheName(name)
                let isSaid = words.isSaidToDo(name, isNominative: isNominative)
                if evidence.assigns(to: mention.words) || words.gives(to: name, isNominative: isNominative)
                    || (isSaid || isBehindVerb) && !evidence.speakerPromises
                {
                    targets.append(mention.people)
                } else if isSaid || words.takesOver(name) || isBehindVerb && words.refersBack(beside: name.lowerBound) {
                    isSomebody = true
                }
            } else if words.refersBack(beside: name.lowerBound), wide.assigns(to: mention.words) {
                // A name outside the quote may belong to another task of the sentence, so it is never written in.
                isSomebody = true
            }
        }
        // Somebody who is not in the meeting gets or does the task.
        let writer = ActionText.fullName(Self.stripped(proposed?.name ?? "", cap: Caps.name))
        if quoted.contains(where: {
            isOutsidersTask($0, writer: writer, quote: quote, sentence: sentence, words: words)
        }) {
            isSomebody = true
        }

        guard found.isListener || isSomebody || !targets.isEmpty else { return nil }
        if isSomebody || evidence.speakerTakesOver { return .unclear }
        var named: [ActionPerson] = []
        for people in targets {
            guard people.count == 1, let person = people[0] else { return .unclear }
            if !named.contains(person) { named.append(person) }
        }
        var addressed: [ActionPerson?] = []
        for person in called where !addressed.contains(person) { addressed.append(person) }

        var person: ActionPerson?
        if !found.isListener {
            person = named.count == 1 ? named[0] : nil
        } else if let target = named.first {
            person = named.count == 1 && addressed == [target] ? target : nil
        } else if !addressed.isEmpty {
            person = addressed.count == 1 ? addressed[0] : nil
        } else if !(found.isListenerTold && isAsked(found.listenerAt, in: sentence, line: quote.line)) {
            person = theOtherOne(of: line, speaker: speaker)
        }
        guard let person else { return .unclear }
        return .person(person)
    }

    private func handOffWords(of quote: QuoteMatch, in sentence: Range<Int>) -> ActionHandOff {
        let line = material.lines[quote.line]
        let quoted = quote.position..<quote.position + quote.count
        let low = max(0, quoted.lowerBound - sentence.lowerBound)
        let inSentence = low..<max(low, min(sentence.count, quoted.upperBound - sentence.lowerBound))
        return ActionHandOff(
            words: sentence.map { index in
                ActionHandOff.Word(
                    folded: line.folded.tokens[index],
                    written: material.text(line: quote.line, words: index..<index + 1).lowercased(),
                    startsClause: index == sentence.lowerBound || material.startsClause(line: quote.line, index),
                    startsSentence: index == sentence.lowerBound || material.startsSentence(line: quote.line, index))
            }, quote: inSentence, isEnglish: material.isEnglish)
    }

    /// The quote says that somebody who is not in the meeting gets or does the task, whoever else it names.
    private func namesAnOutsidersTask(_ quote: QuoteMatch, writer: [String]) -> Bool {
        let quoted = quote.position..<quote.position + quote.count
        let sentence = material.sentence(around: quoted, line: quote.line, reach: 40)
        let words = handOffWords(of: quote, in: sentence)
        return quoted.contains {
            isOutsidersTask($0, writer: writer, quote: quote, sentence: sentence, words: words)
        }
    }

    /// The word at `index` is a name nobody here has, where the one who gets the task stands ("dam Kubie", "assign it
    /// to Kate"), is asked for it ("poprosił Kasię o", "asked Kate to file it") or does it ("Kasia założy ticket",
    /// "Kate takes it").
    private func isOutsidersTask(
        _ index: Int, writer: [String], quote: QuoteMatch, sentence: Range<Int>, words: ActionHandOff
    ) -> Bool {
        guard isStranger(index, line: quote.line) else { return false }
        let line = material.lines[quote.line]
        let evidence = assignment(in: quote)
        let word = index..<index + 1
        if index > sentence.lowerBound, evidence.gives(to: word) { return true }
        let heard = line.folded.tokens[index]
        // The first word of a sentence is written with a capital whatever it is: a verb or a thing too.
        let isFirst = index == sentence.lowerBound || material.startsSentence(line: quote.line, index)
        let isOrdinary =
            isFirst
            && (Self.isVerbForm(heard, written: material.text(line: quote.line, words: word))
                || !material.isEnglish && ["enie", "anie", "osc", "cja", "sja"].contains { heard.hasSuffix($0) })
        // "Kasię poprosiłem" ends like a verb and is who is asked.
        let isAsked = isAskedToDo(index, line: quote.line) || isToldTo(index, line: quote.line)
        guard isAsked || !isOrdinary, !Self.isNoName(heard), !evidence.doubts(word) else { return false }
        let name = index - sentence.lowerBound..<index - sentence.lowerBound + 1
        // "Kubie to przypiszę": only a word with the ending of a dative is read as whom it is given to.
        let isDative = ["owi", "ie", "i", "y", "u"].contains { heard.hasSuffix($0) }
        // "Tell you what I'll file it": the verb that follows is not this word's.
        let isFollowedByAnother = ["i", "you", "we", "me"].contains(
            line.folded.tokens.indices.contains(index + 1) ? line.folded.tokens[index + 1] : "")
        // Called by name in the sentence that speaks to "you": the listener is this person, not the other one here.
        let isCalled =
            words.isAddressed(name) && words.found.listenerAt.contains { words.isInOneSentence($0, name.lowerBound) }
        if isCalled || evidence.gives(to: word) || words.gives(to: name, isNominative: !isDative) { return true }
        if isAsked { return true }
        if isOnlyAsking(index, line: quote.line) { return false }
        if isSubjectOfAVerb(index, line: quote.line), !isTakenByAnother(writer, than: index, quote: quote) {
            return true
        }
        return !isToldOfNoOne(after: index, line: quote.line)
            && (!evidence.speakerPromises && evidence.saysDoes(word) || words.isSaidToDo(name, isNominative: true)
                || !isFollowedByAnother && words.takesOver(name)
                || words.isDoneBeforeTheName(name)
                    && (!evidence.speakerPromises || words.refersBack(beside: name.lowerBound)))
    }

    /// The name stands as the one who does something, whatever the verb is: "Kasia wymieni", "wymieni Kasia", "Kate
    /// will swap", "Kate deploys". Read from the shape of the words, so a thing that reads so asks too.
    private func isSubjectOfAVerb(_ index: Int, line: Int) -> Bool {
        let tokens = material.lines[line].folded.tokens
        func token(_ at: Int) -> String { tokens.indices.contains(at) ? tokens[at] : "" }
        // "CSV" and "API" are no names, and neither is "Przy".
        guard material.text(line: line, words: index..<index + 1).dropFirst().contains(where: \.isLowercase),
            !Self.englishBeforeNoSubject.union(Self.polishPrepositions).contains(token(index))
        else { return false }
        let clause = material.clause(around: index..<index + 1, line: line)
        let before = index > clause.lowerBound ? token(index - 1) : ""
        if material.isEnglish {
            // "That Kate orders": before a name "that" opens a sentence of its own.
            guard before == "that" || !Self.englishBeforeNoSubject.contains(before) else { return false }
            var next = index + 1
            while Self.adverbs.contains(token(next)) { next += 1 }
            guard next < clause.upperBound else { return false }
            let word = token(next)
            func isDone(_ at: Int) -> Bool {
                var verb = at
                while Self.adverbs.contains(token(verb)) { verb += 1 }
                guard verb < clause.upperBound, !["not", "never", "t"].contains(token(verb)) else { return false }
                // "Will be filed" is done to them or to a thing.
                return token(verb) != "be" || !["ed", "en"].contains { token(verb + 1).hasSuffix($0) }
            }
            if ["will", "ll", "would", "should", "must", "shall", "can", "could", "might", "may"].contains(word) {
                return isDone(next + 1)
            }
            if ["has", "needs"].contains(word) { return token(next + 1) == "to" && isDone(next + 2) }
            if ["is", "s"].contains(word) {
                return ["going", "gonna"].contains(token(next + 1)) || token(next + 1).hasSuffix("ing")
            }
            // "Allergy cards are": before "are" the word is a thing, not a verb.
            return word.count > 3 && word.hasSuffix("s") && !material.lines[line].isCapitalised(next)
                && !["this", "thus", "always", "perhaps", "sometimes", "thanks", "does"].contains(word)
                && !["are", "were", "is", "was", "have", "will"].contains(token(next + 1))
        }
        let name = material.text(line: line, words: index..<index + 1).lowercased()
        // Without its dots "że" reads like "ze", and it is no preposition.
        func isPreposition(_ at: Int) -> Bool {
            Self.polishPrepositions.contains(token(at))
                && material.text(line: line, words: at..<at + 1).lowercased() != "że"
        }
        // Nor is a past form that begins the sentence: "Została", "Dostałam".
        guard index == clause.lowerBound || !isPreposition(index - 1),
            !["ę", "ą", "owi", "em", "ła", "ło", "łam"].contains(where: name.hasSuffix)
        else { return false }
        var next = index + 1
        while next < clause.upperBound, next - index < 6 {
            let word = token(next)
            if word == "nie" { return false }
            if isPreposition(next) {
                // "W trzeciej klatce": an adjective and its noun, and "nad tym" is no adjective.
                let isAdjective =
                    !Self.smallWords.contains(token(next + 1))
                    && ["ej", "ym", "im", "ich", "ych"].contains(where: token(next + 1).hasSuffix)
                next += isAdjective ? 3 : 2
            } else if ["ma", "musi", "moze", "bedzie", "powinien", "powinna"].contains(word) {
                // "Ma być w piątek" says how a thing is to be.
                return (next + 1..<min(next + 5, clause.upperBound)).contains {
                    material.text(line: line, words: $0..<$0 + 1).hasSuffix("ć")
                        && !["byc", "zostac"].contains(token($0))
                }
            } else if Self.isNoName(word) || Self.smallWords.contains(word) {
                next += 1
            } else if isThirdPerson(next, line: line) {
                return true
            } else {
                break
            }
        }
        // "Czujnik wymieni Kasia": the name ends the clause, behind the verb.
        var verb = index - 1
        while verb > clause.lowerBound, Self.smallWords.contains(token(verb)) { verb -= 1 }
        // "Wymieni to Kasia": the verb that opens the sentence has its capital.
        guard index + 1 >= clause.upperBound, verb >= clause.lowerBound else { return false }
        return isThirdPerson(verb, line: line, opens: verb == 0 || material.startsSentence(line: line, verb))
    }

    /// Written like "wymieni", "zamówi", "kupi się", "wgra": a verb of one person who is neither "I" nor "you", or a
    /// noun that ends the same way.
    private func isThirdPerson(_ index: Int, line: Int, opens: Bool = false) -> Bool {
        let written = material.text(line: line, words: index..<index + 1)
        return written.count > 2 && (opens || !material.lines[line].isCapitalised(index))
            && ["y", "i", "e", "a"].contains { written.hasSuffix($0) }
            && !["ła", "ło", "ły", "ne", "ny", "te", "ty", "ami", "emi", "imi", "ymi"].contains {
                written.hasSuffix($0)
            }
    }

    /// Whom the card would stand on, the writer's person or the speaker, takes "it" up in other words of the quote
    /// ("Serwer pada, Tomek to sprawdzi", "naprawię to"): what read as somebody's name may be the thing.
    private func isTakenByAnother(_ writer: [String], than index: Int, quote: QuoteMatch) -> Bool {
        let line = material.lines[quote.line]
        let quoted = quote.position..<quote.position + quote.count
        let own = line.speaker.map { ActionText.fullName($0.label) } ?? []
        let isSpeaker = writer.isEmpty || ActionNames.areSame(writer, own)
        // Only a word that opens its sentence is written with a capital whatever it is.
        guard index == 0 || material.startsSentence(line: quote.line, index) else { return false }
        let name = material.clause(around: index..<index + 1, line: quote.line)
        let people = mentions(in: quoted, line: quote.line)
        return quoted.contains { word in
            guard !name.contains(word) else { return false }
            var part = quote
            let clause = material.clause(around: word..<word + 1, line: quote.line).clamped(to: quoted)
            (part.position, part.count) = (clause.lowerBound, clause.count)
            guard clause.contains(where: { Self.takenUp.contains(line.folded.tokens[$0]) }) else { return false }
            let evidence = assignment(in: part)
            guard !isSpeaker else { return evidence.speakerPromises }
            return people.contains { mention in
                clause.contains(mention.words.lowerBound) && evidence.saysDoes(mention.words)
                    && mention.people.contains {
                        $0.map { ActionNames.areSame(writer, ActionText.fullName($0.name)) } ?? false
                    }
            }
        }
    }

    private static let takenUp: Set<String> = ["to", "go", "ja", "je", "it", "this", "that", "them"]

    /// "Powiem Kasi, żeby wymieniła", "chciał, żeby Kasia wymieniła", "asked Kate to swap", "have Kate swap":
    /// somebody is to do something, whatever it is.
    private func isToldTo(_ index: Int, line: Int) -> Bool {
        let tokens = material.lines[line].folded.tokens
        func token(_ at: Int) -> String { tokens.indices.contains(at) ? tokens[at] : "" }
        if material.isEnglish {
            let asking = [
                "ask", "asks", "asked", "tell", "tells", "told", "want", "wants", "wanted", "need", "needs", "get",
                "gets", "got", "have", "has", "like",
            ]
            if asking.contains(token(index - 1)), token(index + 1) == "to" { return true }
            return token(index - 1) == "have" && ["s", "ll", "will", "should", "to"].contains(token(index - 2))
                && !Self.englishBeforeNoSubject.contains(token(index + 1)) && token(index + 1) != "s"
        }
        let after = ["zeby", "aby"].contains(token(index + 1)) ? index + 2 : nil
        // "Żeby to Kasia wdrożyła" too.
        let wish = token(index - 1) == "to" ? index - 2 : index - 1
        guard let from = after ?? (["zeby", "aby"].contains(token(wish)) ? index + 1 : nil) else { return false }
        return (from..<max(from, min(from + 4, tokens.count))).contains { next in
            let written = material.text(line: line, words: next..<next + 1).lowercased()
            return ["ła", "ł", "li", "ły"].contains { written.hasSuffix($0) }
        }
    }

    /// Before a name these make it something else than who does it, and after it they open words that say nothing of
    /// a verb.
    private static let polishPrepositions: Set<String> = [
        "dla", "z", "ze", "od", "do", "u", "o", "na", "po", "przez", "przed", "w", "we", "przy", "bez", "jak", "niz",
        "za", "pod", "nad", "miedzy",
    ]
    private static let englishBeforeNoSubject: Set<String> = [
        "for", "with", "from", "to", "of", "by", "about", "at", "on", "than", "like", "the", "a", "an", "this", "that",
        "these", "those", "our", "your", "my", "their", "his", "her", "its",
    ]
    private static let smallWords: Set<String> = [
        "sie", "to", "go", "ja", "je", "tym", "tez", "sama", "sam", "mu", "jej", "mi", "ci", "nam", "wam", "im",
        "szybko", "jednak", "rano", "wieczorem", "siebie",
    ]
    private static let adverbs: Set<String> = [
        "also", "then", "just", "probably", "actually", "definitely", "still", "now", "really", "already",
    ]

    /// "Kasia prosiła", "Tom is waiting", "Kasia zgłosiła": who asks, reports or waits does not do it.
    private func isOnlyAsking(_ index: Int, line: Int) -> Bool {
        let tokens = material.lines[line].folded.tokens
        func token(_ at: Int) -> String { tokens.indices.contains(at) ? tokens[at] : "" }
        func written(_ at: Int) -> String {
            tokens.indices.contains(at) ? material.text(line: line, words: at..<at + 1).lowercased() : ""
        }
        var next = index + 1
        if material.isEnglish {
            while ["is", "has", "was", "had"].contains(token(next)) { next += 1 }
            return Self.askingVerbs.contains(token(next))
        }
        // "Kasię poprosiłem" asks her.
        guard !written(index).hasSuffix("ę"), !written(index).hasSuffix("ą") else { return false }
        while ["o", "to", "tym", "tez", "juz", "na"].contains(token(next)) { next += 1 }
        return ["prosi", "popros", "wspomn", "wspomin", "czeka", "pyta"].contains { token(next).hasPrefix($0) }
            || token(next).hasPrefix("zglos") && ["ł", "ła"].contains { written(next).hasSuffix($0) }
    }

    private static let askingVerbs: Set<String> = [
        "asks", "asked", "told", "tells", "wants", "wanted", "reported", "reports", "mentioned", "mentions", "waits",
        "waiting", "requested", "flagged",
    ]

    /// A participant of the quote is asked to do it, and the card stands on somebody else.
    private func asksAnotherParticipant(than person: ActionPerson, quote: QuoteMatch) -> Bool {
        let names = ActionText.fullName(person.name)
        return mentions(in: quote.position..<quote.position + quote.count, line: quote.line).contains { mention in
            isAskedToDo(mention.words.lowerBound, line: quote.line)
                && !mention.people.contains { other in
                    other.map { ActionNames.areSame(names, ActionText.fullName($0.name)) } ?? false
                }
        }
    }

    /// "Asked Kate to file it", "poprosił Kasię o założenie", "żeby Kasia założyła".
    private func isAskedToDo(_ index: Int, line: Int) -> Bool {
        let tokens = material.lines[line].folded.tokens
        func token(_ at: Int) -> String { tokens.indices.contains(at) ? tokens[at] : "" }
        if material.isEnglish {
            return ["ask", "asks", "asked", "tell", "tells", "told", "want", "wants", "wanted", "needs"].contains(
                token(index - 1)) && token(index + 1) == "to" && ActionAssignment.isEnglishTaskVerb(token(index + 2))
        }
        let isRequested =
            [token(index - 1), token(index - 2)].contains { $0.hasPrefix("popros") || $0.hasPrefix("prosi") }
            && [token(index + 1), token(index + 2)].contains { ["o", "zeby", "aby"].contains($0) }
        if isRequested { return true }
        // "Kasię prosi Tomek", "Tomka poprosiłem": the name before the verb is who is asked, when its ending or the
        // first person of the verb says so.
        let name = material.text(line: line, words: index..<index + 1)
        let isObject = name.hasSuffix("ę") || name.hasSuffix("ą")
        for next in index + 1..<max(index + 1, min(index + 3, tokens.count)) {
            if material.startsClause(line: line, next) { break }
            guard tokens[next].hasPrefix("popros") || tokens[next].hasPrefix("pros") else { continue }
            let written = material.text(line: line, words: next..<next + 1).lowercased()
            // "Bardzo proszę" asks nobody: "proszę" counts after a man's object form too ("Tomka proszę").
            if isObject || written.hasSuffix("łem") || written.hasSuffix("łam")
                || next == index + 1 && written.hasSuffix("szę") && name.hasSuffix("a")
            {
                return true
            }
        }
        // The past form after "żeby" is what this person is to do; an infinitive is done to them.
        guard ["zeby", "aby"].contains(token(index - 1)) else { return false }
        return (index + 1..<max(index + 1, min(index + 4, tokens.count))).contains { next in
            let written = material.text(line: line, words: next..<next + 1).lowercased()
            return ActionAssignment.isTaskVerb(tokens[next])
                && ["ł", "ła", "ło", "li", "ły"].contains { written.hasSuffix($0) }
        }
    }

    /// One of the sentences with these words (places within `range`) is a question.
    private func isAsked(_ words: [Int], in range: Range<Int>, line: Int) -> Bool {
        words.contains { word in
            let end =
                (range.lowerBound + word + 1..<range.upperBound).first { material.startsSentence(line: line, $0) }
                ?? range.upperBound
            return material.gap(line: line, before: end).contains("?")
        }
    }

    /// The participants and guests the sentence names, without the one who speaks. A first and a last name side by side
    /// are one mention.
    private func mentions(in sentence: Range<Int>, line: Int) -> [Mention] {
        let speakerID = material.lines[line].speaker?.id
        var mentions: [Mention] = []
        for index in sentence where material.lines[line].isCapitalised(index) {
            let heard = material.lines[line].folded.tokens[index]
            // "Ale" begins many sentences and is a form of "Ala".
            guard heard != "ale" else { continue }
            let people = participants(named: [heard])
            guard !people.isEmpty else { continue }
            if let last = mentions.last, last.words.upperBound == index {
                let both = last.people.filter(people.contains)
                if !both.isEmpty {
                    mentions[mentions.count - 1] = Mention(words: last.words.lowerBound..<index + 1, people: both)
                    continue
                }
            }
            mentions.append(Mention(words: index..<index + 1, people: people))
        }
        return mentions.filter { mention in
            !(mention.people.count == 1 && mention.people[0]?.speakerID.map { $0 == speakerID } == true)
        }
    }

    /// "Tobie" is written with a capital letter and is no name.
    private static let pronouns: Set<String> = [
        "ty", "tobie", "ciebie", "ci", "cie", "mi", "mnie", "sobie", "siebie", "wam", "was", "mu", "jej", "im", "you",
        "me", "myself", "him", "her", "them", "us", "komus", "someone", "somebody",
    ]

    /// The task verb that follows says nothing of one person doing it: "Zdjęcia zrobione", "Kiedyś zrobimy".
    private func isToldOfNoOne(after index: Int, line: Int) -> Bool {
        guard !material.isEnglish else { return false }
        let tokens = material.lines[line].folded.tokens
        let following = index + 1..<max(index + 1, min(index + 5, tokens.count))
        guard let verb = following.first(where: { ActionAssignment.isTaskVerb(tokens[$0]) }) else { return false }
        return ["my", "cie", "ny", "ne", "na", "ni", "te", "ty", "ta"].contains { tokens[verb].hasSuffix($0) }
    }

    /// An ordinary word that may begin a sentence ("Potem założę", "Ticket założy Tomek"), so it is nobody's name.
    private static func isNoName(_ word: String) -> Bool {
        NotesRelevance.emptyWords.contains(word) || sentenceStarts.contains(word) || ActionHandOff.isTaskNoun(word)
    }

    /// "Załóż", "Widzę", "Przypiszę": a verb said to or by somebody, and no name.
    private static func isVerbForm(_ word: String, written: String) -> Bool {
        written.hasSuffix("ę") || ActionAssignment.isTaskVerb(word) || ActionAssignment.isImperative(word)
            || ActionAssignment.giveVerbs.contains(word) || ActionAssignment.isAssignVerb(word)
    }

    private static let sentenceStarts: Set<String> = [
        "dobra", "dobrze", "okej", "jasne", "super", "hej", "czesc", "sluchaj", "spoko", "swietnie", "dzieki",
        "dziekuje", "aha", "czyli", "zatem", "oraz", "albo", "lub", "tez", "takze", "rowniez", "chyba", "pewnie",
        "raczej", "wlasnie", "moze", "gdy", "jesli", "jezeli", "ale", "warto", "niech", "mozesz", "musisz", "jutro",
        "dzis", "dzisiaj", "wtedy", "pozniej", "zaraz", "rano", "pojutrze", "ktos", "nikt", "kazdy", "wszyscy",
        "reszta", "zapisane", "potem", "thanks", "hey", "yeah", "well", "great", "perfect", "alright", "cool",
        "please", "maybe", "also", "just", "probably", "actually", "but", "because", "let", "need", "needs", "gonna",
        "everyone", "everybody", "anyone", "nobody", "whoever", "later", "tomorrow", "today", "once", "after",
        "before", "first", "finally", "lastly", "all", "both", "each", "another", "every", "our", "my", "his", "her",
        "their", "someone", "somebody", "action", "card", "point", "follow", "rest", "item", "najlepiej", "znowu",
        "zawsze", "nigdy", "kiedys", "prawie", "jedno", "zero", "nice", "wait", "question", "anything",
    ]

    /// A word written like a name that is nobody's here, and no day.
    private func isStranger(_ index: Int, line: Int) -> Bool {
        let heard = material.lines[line].folded.tokens[index]
        return material.lines[line].isCapitalised(index) && heard.count > 1 && heard != "ale"
            && !Self.pronouns.contains(heard)
            && isNobodysName(index, line: line) && !ActionDateResolver.belongsToDate(heard)
            && !ActionDateResolver.isDay(heard)
    }

    /// No speaker or guest is called this: who only has a name like it is somebody else.
    private func isNobodysName(_ index: Int, line: Int) -> Bool {
        let heard = material.lines[line].folded.tokens[index]
        return participants(named: [heard]).allSatisfy { person in
            guard let person else { return false }
            let parts = ActionText.fullName(person.name).filter { material.isHeard(heard, as: $0) }
            return !parts.isEmpty && parts.allSatisfy { isAnotherName(index, line: line, than: $0) }
        }
    }

    /// The other of the two people of a meeting. Only where every voice has its own speaker, the one who speaks is
    /// certain, the other has a name and the invite lists nobody else.
    private func theOtherOne(of line: Material.Line, speaker: ActionSpeaker) -> ActionPerson? {
        guard speaker.role != .unsure, meeting.speakerMode == .diarized, meeting.speakers.count == 2,
            let row = line.speaker, let other = meeting.speakers.first(where: { $0.id != row.id }),
            other.isSelf || !NotesGuard.isGenericLabel(other.label)
        else { return nil }
        let names = meeting.speakers.map { Set(ActionText.fullName($0.label)) }.filter { !$0.isEmpty }
        let isAnyoneElseInvited = meeting.inviteGuests.contains { guest in
            !names.contains { $0.isSubset(of: ActionText.fullName(guest.name)) }
        }
        let name = Self.displayName(other.label)
        guard !isAnyoneElseInvited, !name.isEmpty else { return nil }
        var person = person(named: name)
        person.speakerID = other.id
        return person
    }

    private enum TicketOwner {
        case person(ActionPerson)
        /// Nobody can tell who: the card asks.
        case unclear
    }

    /// "Założę ticket dla Marka" (`ActionTicketFor`): the one participant or guest the ticket is for. `nil` when the
    /// words say nothing about it or name the speaker. Unclear for a name that is nobody's here or two people's, for
    /// "dla niego", for two names, and when the sentence also names somebody else or hands the task on.
    private func ticketFor(_ quote: QuoteMatch) -> TicketOwner? {
        let line = material.lines[quote.line]
        let quoted = quote.position..<quote.position + quote.count
        let sentence = material.sentence(around: quoted, line: quote.line, reach: 40)
        let words = sentence.map { index in
            // The dot of "17.4" ends no clause.
            let isInNumber =
                index > 0 && material.gap(line: quote.line, before: index) == "."
                && line.folded.tokens[index].allSatisfy(\.isNumber)
                && line.folded.tokens[index - 1].allSatisfy(\.isNumber)
            return ActionTicketFor.Word(
                folded: line.folded.tokens[index], written: material.text(line: quote.line, words: index..<index + 1),
                startsClause: !isInNumber && material.startsClause(line: quote.line, index))
        }
        let targets = ActionTicketFor.targets(
            in: words, overlapping: quoted.lowerBound - sentence.lowerBound..<quoted.upperBound - sentence.lowerBound)
        var found: [ActionPerson] = []
        var named: Set<Int> = []
        var isUnclear = false
        /// A name that may belong to something else than the ticket.
        var isDoubtful = false
        for target in targets {
            let range: Range<Int>
            var isForTheTicket = true
            switch target {
            case .name(let name): range = name
            case .doubtfulName(let name): (range, isForTheTicket) = (name, false)
            case .somebody:
                isUnclear = true
                continue
            }
            named.formUnion(range)
            let heard = words[range].map(\.folded)
            let people = participants(named: heard)
            // "For Friday" and "for May" name a day, unless somebody is called that.
            if people.isEmpty, heard.allSatisfy(Self.isDayName) { continue }
            guard people.count == 1, let person = people[0], canBeSaid(heard, of: person, at: range, in: words) else {
                isUnclear = true
                continue
            }
            if !isForTheTicket { isDoubtful = true }
            if !found.contains(person) { found.append(person) }
        }
        guard isUnclear || !found.isEmpty else { return nil }
        if isUnclear || found.count > 1 || isAlsoSomebodyElses(words, beside: named, than: found, line: quote.line) {
            return .unclear
        }
        let isSpeaker = found[0].speakerID.map { $0 == line.speaker?.id } ?? false
        if isSpeaker { return nil }
        // Somebody else's ticket for the user is not dropped as their promise: the card asks (an assumption of
        // 2026-12-23, spec "Detection guard", rule 4).
        let isForTheUser = meeting.speakers.contains { $0.isSelf && $0.id == found[0].speakerID }
        return isDoubtful || isForTheUser && line.speaker?.isSelf == false ? .unclear : .person(found[0])
    }

    /// The case fits the person. "Dla" takes the genitive: a woman's name in "-a" ends in "-y" or "-i" there ("dla
    /// Kamili"), and a man's in "-a" ("dla Kamila"), so a name in the other form is somebody else. After "for you," and
    /// "dla ciebie," the name is called out, and only its gender is read.
    private func canBeSaid(
        _ heard: [String], of person: ActionPerson, at range: Range<Int>, in words: [ActionTicketFor.Word]
    ) -> Bool {
        let before = words[..<range.lowerBound]
        guard let preposition = before.lastIndex(where: { $0.folded == "dla" || $0.folded == "for" }),
            words[preposition].folded == "dla"
        else { return true }
        let isCalled = before[(preposition + 1)...].contains { ["ciebie", "cie"].contains($0.folded) }
        func fits(_ word: String, _ name: String) -> Bool {
            if isCalled {
                let last = word.last.map(String.init) ?? ""
                return word == name
                    || (name.hasSuffix("a") ? ["a", "o", "u", "i"].contains(last) : !["a", "o"].contains(last))
            }
            if name.hasSuffix("a") { return word.hasSuffix("y") || word.hasSuffix("i") || word.hasSuffix("ej") }
            return word == name || word.hasSuffix("a") || word.hasSuffix("go")
        }
        let names = ActionText.fullName(person.name)
        return heard.allSatisfy { word in names.contains { material.isHeard(word, as: $0) && fits(word, $0) } }
    }

    private static func isDayName(_ word: String) -> Bool {
        ActionDateResolver.isWeekday(word) || ActionDateResolver.isMonthName(word)
            || ["christmas", "easter"].contains(word)
    }

    /// The speakers and guests these words can name; `nil` for one with no name that can stand on a card. A guest whose
    /// name is the only one that holds a speaker's name is that speaker.
    private func participants(named heard: [String]) -> [ActionPerson?] {
        func isNamed(_ label: String) -> Bool {
            let name = ActionText.fullName(label)
            return heard.allSatisfy { word in name.contains { material.isHeard(word, as: $0) } }
        }
        let speakers = material.namedSpeakers.filter { isNamed($0.label) }
        var guests = meeting.inviteGuests.filter { isNamed($0.name) }
        for speaker in speakers {
            let own = Set(ActionText.fullName(speaker.label))
            let holding = guests.indices.filter { own.isSubset(of: ActionText.fullName(guests[$0].name)) }
            if holding.count == 1 { guests.remove(at: holding[0]) }
        }
        return speakers.map { speaker in
            let name = Self.displayName(speaker.label)
            guard !name.isEmpty else { return nil }
            var person = person(named: name)
            person.speakerID = speaker.id
            return person
        }
            + guests.map { guest in
                // A surname nobody said is not put on a card: the words of the name heard here stand on it then.
                let said = guest.name.split(whereSeparator: \.isWhitespace)
                    .map { $0.trimmingCharacters(in: .punctuationCharacters) }
                    .filter { part in
                        heard.contains { word in ActionText.fullName(part).contains { material.isHeard(word, as: $0) } }
                    }
                return (supportedName(guest.name) ?? supportedName(said.joined(separator: " "))).map(person(named:))
            }
    }

    /// The sentence also names another participant, or assigns or gives the task away ("…i przypiszę komuś").
    private func isAlsoSomebodyElses(
        _ words: [ActionTicketFor.Word], beside named: Set<Int>, than found: [ActionPerson], line: Int
    ) -> Bool {
        let own = material.lines[line].speaker.map { Set(ActionText.fullName($0.label)) } ?? []
        let others = (material.namedSpeakers.map(\.label) + meeting.inviteGuests.map(\.name))
            .map { Set(ActionText.fullName($0)) }
            .filter { name in
                name != own && !found.contains { !name.isDisjoint(with: ActionText.fullName($0.name)) }
            }
        return words.indices.contains { index in
            let word = words[index].folded
            if ActionAssignment.isAssignVerb(word) { return true }
            if ActionAssignment.giveVerbs.contains(word),
                words[(index + 1)...].prefix(2).contains(where: { ["go", "to", "it"].contains($0.folded) })
            {
                return true
            }
            guard !named.contains(index), words[index].written.first?.isUppercase == true else { return false }
            return others.contains { name in name.contains { material.isHeard(word, as: $0) } }
        }
    }

    /// Where the quote says this name, word by word in some grammatical case.
    private func heardNames(_ name: [String], in quote: QuoteMatch) -> [Range<Int>] {
        guard !name.isEmpty, name.count <= quote.count else { return [] }
        let tokens = material.lines[quote.line].folded.tokens
        return (quote.position...(quote.position + quote.count - name.count)).compactMap { start in
            let range = start..<start + name.count
            return zip(tokens[range], name).allSatisfy { material.isHeard($0, as: $1) } ? range : nil
        }
    }

    private func assignment(in quote: QuoteMatch) -> ActionAssignment {
        let line = material.lines[quote.line]
        // A few words around the quote are read too: "dam Oli" may go on with "znać".
        let low = max(0, quote.position - 1)
        let high = min(line.folded.tokens.count, quote.position + quote.count + 4)
        return ActionAssignment(
            words: Array(line.folded.tokens[low..<high]),
            written: (low..<high).map { material.text(line: quote.line, words: $0..<$0 + 1).lowercased() },
            breaks: (low..<high).map { material.startsClause(line: quote.line, $0) },
            quote: quote.position - low..<quote.position - low + quote.count, offset: low,
            isEnglish: material.isEnglish, isSupposed: isSupposed(before: quote))
    }

    /// One of the three words before the quote, in its clause, puts a condition: "Jeśli jednak | nie wyślę oferty".
    private func isSupposed(before quote: QuoteMatch) -> Bool {
        var index = quote.position
        while quote.position - index < 3, index > 0, !material.startsClause(line: quote.line, index) {
            index -= 1
            if ActionAssignment.conditionals.contains(material.lines[quote.line].folded.tokens[index]) { return true }
        }
        return false
    }

    // MARK: Speaker role

    /// One resolved voice said the words: not a line without a speaker, words two people said, or a generic label on a
    /// track that may carry several people.
    private func isOneVoice(_ quote: QuoteMatch) -> Bool {
        guard let speaker = material.lines[quote.line].speaker, !quote.isSharedBySpeakers else { return false }
        return speaker.isSelf || !NotesGuard.isGenericLabel(speaker.label) || !mayHaveManyVoices(speaker.channel)
    }

    /// `other` only in a meeting where some speaker is marked as the user. In a room nobody is until the user says so
    /// ("To ja"), and until then every voice may be theirs, also one with their name.
    private func speakerInfo(for quote: QuoteMatch) -> ActionSpeaker {
        let line = material.lines[quote.line]
        var name = Self.displayName(line.utterance.speaker)
        // Nothing but an address was in the label: the generic labels of the meeting stay.
        if name.isEmpty { name = line.speaker?.isSelf == true ? SpeakerLabels.me : SpeakerLabels.others }
        let isOneVoice = isOneVoice(quote)
        guard isOneVoice, let speaker = line.speaker, meeting.speakers.contains(where: \.isSelf) else {
            let channel = line.speaker?.channel ?? line.utterance.channel
            return ActionSpeaker(
                name: name, role: .unsure,
                candidates: candidates(channel: channel, first: isOneVoice ? line.speaker : nil))
        }
        return ActionSpeaker(name: name, role: speaker.isSelf ? .self : .other)
    }

    /// Diarization gives every voice of a track its own speaker. Without it a track is one speaker however many people
    /// it carries, so nothing says that there is only one.
    private func mayHaveManyVoices(_ channel: AudioChannel) -> Bool {
        meeting.speakerMode != .diarized || meeting.speakers.count { $0.channel == channel } > 1
    }

    private func candidates(channel: AudioChannel?, first: Speaker? = nil) -> [ActionSpeaker.Candidate] {
        Self.owners(among: meeting.speakers, channel: channel, first: first)
    }

    /// "Who will do it?": always the user, then at most two named speakers of that channel, the one who said it first.
    /// The one rule: a stored card (`MeetingActionMapping`) asks here too, with the speakers as they are called by
    /// then. `userName` is for a meeting in which no speaker is marked as the user. `chosen`, the answer a card has,
    /// stays one more entry after the two while that speaker has a name and is of that channel: naming somebody else
    /// must not take the user's answer away.
    static func owners(
        among speakers: [Speaker], channel: AudioChannel?, userName: String? = nil, first: Speaker? = nil,
        keeping chosen: String? = nil
    ) -> [ActionSpeaker.Candidate] {
        let user = speakers.first(where: \.isSelf)
        let name = user.map { displayName($0.label) } ?? userName ?? ""
        var result = [
            ActionSpeaker.Candidate(
                id: user?.id ?? userCandidateID, name: name.isEmpty ? SpeakerLabels.me : name, isSelf: true)
        ]
        guard let channel else { return result }
        func candidate(_ speaker: Speaker) -> ActionSpeaker.Candidate? {
            guard !speaker.isSelf, speaker.channel == channel, !NotesGuard.isGenericLabel(speaker.label) else {
                return nil
            }
            let name = displayName(speaker.label)
            // A label that is nothing but an address is no name to choose.
            return name.isEmpty ? nil : ActionSpeaker.Candidate(id: speaker.id, name: name)
        }
        for speaker in speakers.filter({ $0.id == first?.id }) + speakers.filter({ $0.id != first?.id }) {
            guard result.count < 3 else { break }
            if let candidate = candidate(speaker) { result.append(candidate) }
        }
        if let chosen, !result.contains(where: { $0.id == chosen }),
            let kept = speakers.first(where: { $0.id == chosen }).flatMap(candidate)
        {
            result.append(kept)
        }
        return result
    }

    /// Whom a card that asks whose task it is offers (`MeetingActionMapping`): the meeting's people, first who said
    /// the quote, then whom the quote names, then the rest. A voice with no name is nobody to pick. A name two people
    /// have is offered once, with an id that is no speaker's: the pick keeps the words, so renaming one of the two
    /// later cannot put them on the card. `userName` as in `owners`. `suggested`: the one the model named goes before
    /// all.
    static func people(
        among speakers: [Speaker], userName: String? = nil, first: Speaker? = nil, quote: String,
        suggested: String? = nil
    ) -> [ActionSpeaker.Candidate] {
        let ordered = speakers.filter { $0.id == first?.id } + speakers.filter { $0.id != first?.id }
        let all = ordered.compactMap { speaker -> ActionSpeaker.Candidate? in
            var name = speaker.isSelf || !NotesGuard.isGenericLabel(speaker.label) ? displayName(speaker.label) : ""
            if name.isEmpty, speaker.isSelf { name = userName ?? SpeakerLabels.me }
            return name.isEmpty ? nil : ActionSpeaker.Candidate(id: speaker.id, name: name, isSelf: speaker.isSelf)
        }
        let named = ActionNames(text: quote).mentioned(among: all.map { ActionText.fullName($0.name) })
        func rank(_ index: Int) -> Int {
            all[index].id == suggested ? -1 : all[index].id == first?.id ? 0 : named.contains(index) ? 1 : 2
        }
        let names = all.map { ActionText.folded($0.name).tokens }
        var offered: Set<[String]> = []
        return all.indices.sorted { (rank($0), $0) < (rank($1), $1) }.compactMap { index in
            guard offered.insert(names[index]).inserted else { return nil }
            guard names.count(where: { $0 == names[index] }) > 1 else { return all[index] }
            return ActionSpeaker.Candidate(id: "name:\(all[index].name)", name: all[index].name, isSelf: false)
        }
    }

    /// The candidate for the user in a meeting where no speaker is marked as the user.
    static let userCandidateID = "self"

    /// English names that are ordinary words too.
    static var ordinaryNames: Set<String> { Material.wordNames }
}

// MARK: - Material

extension ActionGuard {
    fileprivate struct Place: Sendable {
        var line: Int
        var position: Int
    }

    /// What the rules compare with, computed once per meeting.
    fileprivate struct Material: Sendable {
        struct Line: Sendable {
            var utterance: Utterance
            /// The line's text without hidden characters; quotes and phrases are cut out of it.
            var text: String
            var folded: ActionText.Folded
            /// The addresses in `text`, for the quote.
            var masks: [ActionContacts.Mask]
            /// The words as numbers, so that comparing a phrase is comparing integers.
            var ids: [Int]
            /// Only through the stored speaker id: a label alone identifies nobody.
            var speaker: Speaker?
            /// Tells voices apart; a line without a speaker is its own.
            var voice: String

            var saysHalfHours: Bool { ActionDateResolver.saysHalfHours(text, folded: folded) }

            /// The dot before the word at `index` is one of "a.m." or "p.m.": inside it, or after it with the sentence
            /// going on in small letters.
            func isInHalfOfDay(before index: Int) -> Bool {
                let tokens = folded.tokens
                func isHalf(_ last: Int) -> Bool {
                    last > 0 && tokens[last] == "m" && ["a", "p"].contains(tokens[last - 1])
                }
                return index < tokens.count && (isHalf(index) || isHalf(index - 1) && !isCapitalised(index))
            }

            func isCapitalised(_ word: Int) -> Bool {
                text.unicodeScalars[folded.ranges[word]].first?.properties.isUppercase == true
            }

            /// Whether an ordinary English word is written here as a name: with a capital letter and not as the first
            /// word of a clause ("email Mark", "Tell Grace"). At the start of one it is a name only when somebody is
            /// called ("Will, can you…", "Thanks, Will."), after a title, or before the rest of the name.
            func isUsedAsName(_ index: Int, of name: [String]) -> Bool {
                guard isCapitalised(index) else { return false }
                let before = String(folded.gap(before: index, in: text)).trimmingCharacters(in: .whitespaces)
                if index > 0, before.isEmpty || ["mr", "mrs", "ms", "dr"].contains(folded.tokens[index - 1]) {
                    return true
                }
                let isLast = index + 1 == folded.ranges.count
                let after = String(folded.gap(before: index + 1, in: text)).trimmingCharacters(in: .whitespaces)
                if after.hasPrefix(",") || before.hasSuffix(",") && after.first.map(".?!".contains) == true {
                    return true
                }
                return !isLast && after.isEmpty && isCapitalised(index + 1) && name.contains(folded.tokens[index + 1])
            }

            /// The word at `index` is written as one name with the word beside it: with a capital letter and only a
            /// space or a hyphen between them. The first word of a sentence has its capital letter from that.
            func isPartOfName(_ index: Int, beside word: Int) -> Bool {
                guard folded.ranges.indices.contains(index), isCapitalised(index), folded.tokens[index] != "i" else {
                    return false
                }
                let gap = folded.gap(before: max(index, word), in: text)
                guard gap.allSatisfy({ $0.properties.isWhitespace && $0 != "\n" || $0 == "-" }) else { return false }
                if index > word || gap.contains("-") { return true }
                let before = folded.gap(before: index, in: text)
                return index > 0 && !before.contains { ".!?…\n:".unicodeScalars.contains($0) }
            }
        }

        let lines: [Line]
        let labels: [String]
        /// Every word said, speaker labels included.
        let words: ActionText.Vocabulary
        /// The words a person's name can be among: those written with a capital letter, and the speaker labels.
        private let nameWords: ActionText.Vocabulary
        private let labelNames: Set<String>
        /// The words of every guest's name and every label, name by name.
        private let knownNames: [[String]]
        let isEnglish: Bool
        let numbers: Set<Double>
        /// `ActionText.otherSaidNumbers` of every line.
        let otherNumbers: Set<Double>
        /// Every clock time said, in minutes after midnight.
        let times: Set<Int>
        /// The links of the user's own lines, exactly as they stand there.
        let ownLinks: Set<String>
        /// Speakers whose label is a real name.
        let namedSpeakers: [Speaker]
        /// The words of every name of those and of the guests.
        private let peopleNames: [[String]]
        /// The address of a guest by the sorted words of the full name.
        let guestAddresses: [[String]: String]
        /// The guests who can be meant by their first name alone, with the address of each.
        let firstNameAddresses: [(firstName: String, address: String)]
        private let wordIDs: [String: Int]
        private let occurrences: [[Place]]

        init(meeting: Meeting) {
            let speakers = Dictionary(meeting.speakers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var wordIDs: [String: Int] = [:]
            var occurrences: [[Place]] = []
            var lines: [Line] = []
            for (index, utterance) in meeting.utterances.enumerated() {
                let text = MarkdownText.strippingBidiAndControls(utterance.text)
                let folded = ActionText.folded(text)
                var ids: [Int] = []
                ids.reserveCapacity(folded.tokens.count)
                for (position, token) in folded.tokens.enumerated() {
                    let id = wordIDs[token] ?? occurrences.count
                    if id == occurrences.count {
                        wordIDs[token] = id
                        occurrences.append([])
                    }
                    ids.append(id)
                    occurrences[id].append(Place(line: index, position: position))
                }
                let speaker = utterance.speakerID.flatMap { speakers[$0] }
                lines.append(
                    Line(
                        utterance: utterance, text: text, folded: folded, masks: ActionContacts.masks(in: text),
                        ids: ids,
                        speaker: speaker,
                        voice: speaker.map { "id:" + $0.id } ?? "line:\(index)"))
            }
            self.lines = lines
            self.wordIDs = wordIDs
            self.occurrences = occurrences
            var seen: Set<String> = []
            labels = meeting.utterances.map(\.speaker).filter { seen.insert($0).inserted }
            let labelWords = labels.map { ActionText.tokens($0) }
            words = ActionText.Vocabulary(Array(wordIDs.keys) + labelWords.flatMap { $0 })
            let isEnglish = NotesLanguage.dominant(in: lines.map(\.text).joined(separator: " ")) == .english
            self.isEnglish = isEnglish
            let capitalised = lines.flatMap { line in
                line.folded.tokens.indices.filter(line.isCapitalised).map { line.folded.tokens[$0] }
            }
            // "Ale" begins many sentences and is a form of "Ala".
            nameWords = ActionText.Vocabulary(capitalised.filter { $0 != "ale" } + labelWords.flatMap { $0 })
            labelNames = Set(labelWords.flatMap { $0 })
            knownNames = meeting.inviteGuests.map { ActionText.fullName($0.name) } + labelWords
            // Line by line: "twenty" of one speaker and "five" of the next are not 25.
            numbers = lines.reduce(into: []) {
                $0.formUnion(
                    ActionText.saidNumbers(ActionGuard.withoutShiftedHours($1.text), isEnglish: isEnglish))
            }
            otherNumbers = lines.reduce(into: []) { $0.formUnion(ActionText.otherSaidNumbers($1.text)) }
            times = lines.reduce(into: []) { $0.formUnion(ActionDateResolver.saidTimes($1.text)) }
            ownLinks = lines.reduce(into: []) { links, line in
                // The text as it is stored: a link with a hidden character in it is not the one without.
                let text = line.utterance.text
                guard line.speaker?.isSelf == true, text.contains(".") || text.contains("://") else { return }
                for link in ActionContacts.webLinks(in: text) where link.unicodeScalars.count <= Caps.link {
                    links.insert(link)
                }
            }
            let namedSpeakers = meeting.speakers.filter { !NotesGuard.isGenericLabel($0.label) }
            self.namedSpeakers = namedSpeakers
            peopleNames = (namedSpeakers.map(\.label) + meeting.inviteGuests.map(\.name)).map(ActionText.fullName)
                .filter { !$0.isEmpty }
            let spoken = SpokenNames(
                wordIDs: wordIDs, occurrences: occurrences, lines: lines, labels: labelWords, isEnglish: isEnglish)
            guestAddresses = Self.addresses(
                of: meeting.inviteGuests, speakers: namedSpeakers.map { ActionText.fullName($0.label) }, spoken: spoken)
            let speakerLabels = namedSpeakers.map(\.label) + labels.filter { !NotesGuard.isGenericLabel($0) }
            firstNameAddresses = Self.firstNameAddresses(
                of: meeting.inviteGuests, speakers: speakerLabels.map(ActionText.fullName), spoken: spoken)
        }

        /// The word heard is the name word: in an English meeting the same word, else also in another case.
        func isHeard(_ heard: String, as name: String) -> Bool {
            isEnglish ? heard == name : ActionText.isForm(heard, of: name)
        }

        /// Every word of the name was said: as it is, or in another case as a name is written. A role in small letters
        /// ("klientowi") counts too, but a short word only as a name, for "al" is not enough to mean "Ala".
        func isNamed(_ name: String) -> Bool {
            let parts = ActionText.tokens(name)
                .filter { !ActionText.stopWords.contains($0) && !$0.allSatisfy(\.isNumber) }
            guard !parts.isEmpty else { return false }
            // "The art director" is a role of two words said as one.
            let isSaidWhole = parts.count > 1 && !places(of: parts).places.isEmpty
            return parts.allSatisfy { part in
                if Self.wordNames.contains(part), !isSaidWhole { return isSaidAsName(part, of: parts) }
                return words.contains(part) || nameWords.contains(part)
                    || !isEnglish && (nameWords.hasForm(of: part) || part.count > 4 && words.hasForm(of: part))
            }
        }

        /// English names that are ordinary words too: "will", "mark my words", "grace period".
        static let wordNames: Set<String> = [
            "april", "art", "august", "bill", "chase", "dawn", "don", "drew", "faith", "frank", "glen", "grace",
            "grant", "guy", "hope", "joy", "june", "lane", "major", "mark", "max", "may", "miles", "norm", "page",
            "pat", "penny", "ray", "reed", "rich", "rob", "rose", "sue", "summer", "will",
        ]

        /// One of `wordNames` was said as a name: it is in a speaker's label, stands somewhere written as a name, or,
        /// outside English, was said with a case ending ("Markowi").
        private func isSaidAsName(_ part: String, of name: [String]) -> Bool {
            if labelNames.contains(part) { return true }
            // "Will Smith" begins with a name also when only "Will" is proposed.
            let whole = name + knownNames.filter { $0.contains(part) }.flatMap { $0 }
            if let id = wordIDs[part],
                occurrences[id].contains(where: { lines[$0.line].isUsedAsName($0.position, of: whole) })
            {
                return true
            }
            return !isEnglish
                && wordIDs.contains { form, id in
                    form != part && ActionText.isForm(form, of: part)
                        && (part.count > 4 || occurrences[id].contains { lines[$0.line].isCapitalised($0.position) })
                }
        }

        /// The address of the one guest with exactly this first name. Another case is allowed for the word that was
        /// heard, never for the name proposed: "Paula" is not Paul.
        func address(ofFirstName words: [String]) -> String? {
            guard words.count == 1, let name = words.first else { return nil }
            let possible = firstNameAddresses.filter { $0.firstName == name }
            return possible.count == 1 ? possible.first?.address : nil
        }

        /// "Wyślę to Annie": the guests whose first name was said and is nobody else's, neither of another guest nor of
        /// a speaker. A speaker labelled with the bare first name may be somebody else, so it is one.
        private static func firstNameAddresses(
            of guests: [Guest], speakers: [[String]], spoken: SpokenNames
        ) -> [(firstName: String, address: String)] {
            let names = guests.map { ActionText.fullName($0.name) }
            var result: [(firstName: String, address: String)] = []
            var seen: Set<[String]> = []
            for (guest, words) in zip(guests, names) where words.count > 1 && seen.insert(words.sorted()).inserted {
                let address = guest.address.trimmingCharacters(in: .whitespaces)
                // "Kowalska, Anna".
                let parts = guest.name.split(separator: ",", maxSplits: 1).map { ActionText.fullName(String($0)) }
                guard isPlainAddress(address), let first = parts.count == 2 ? parts[1].first : words.first,
                    // The same guest listed with two addresses.
                    !zip(guests, names).contains(where: { other, name in
                        name.sorted() == words.sorted()
                            && other.address.trimmingCharacters(in: .whitespaces).lowercased() != address.lowercased()
                    }),
                    let heard = spoken.forms(ofFirstName: first, of: words), !heard.isEmpty
                else { continue }
                let others = (names + speakers).filter { $0.sorted() != words.sorted() }
                let isShared = others.contains { name in
                    name.contains { word in
                        ActionText.isForm(first, of: word) || ActionText.isForm(word, of: first)
                            || heard.contains { ActionText.isForm($0, of: word) }
                    }
                }
                if !isShared { result.append((first, address)) }
            }
            return result
        }

        /// D1: the address of each guest who can be meant by exactly one full name that was said. Every way the name was
        /// said is held against all guests and speakers together: "Anna Lee" may be Anna Lee or a form of Ann Lee, so
        /// with both of them in the meeting neither gets an address.
        private static func addresses(
            of guests: [Guest], speakers: [[String]], spoken: SpokenNames
        ) -> [[String]: String] {
            var entries: [(words: [String], address: String)] = []
            for guest in guests {
                let entry = (ActionText.fullName(guest.name), guest.address.trimmingCharacters(in: .whitespaces))
                // The same guest listed twice is still one guest.
                let isKnown = entries.contains {
                    $0.words.sorted() == entry.0.sorted() && $0.address.lowercased() == entry.1.lowercased()
                }
                if !isKnown { entries.append(entry) }
            }
            let names = Set(entries.map(\.words) + speakers)
            var result: [[String]: String] = [:]
            // No name has this many words; a longer one is not compared word by word.
            for entry in entries where (1...8).contains(entry.words.count) && isPlainAddress(entry.address) {
                let wanted = Set(entry.words)
                guard entries.count(where: { wanted.isSubset(of: $0.words) }) == 1 else { continue }
                let heard = spoken.forms(of: entry.words)
                guard !heard.isEmpty || spoken.isLabel(entry.words) else { continue }
                // A guest listed as "Anna" is not the "Anna Nowak" who was spoken of.
                if entry.words.count == 1, spoken.forms(ofFirstName: entry.words[0], of: entry.words) == nil {
                    continue
                }
                let others = names.filter { $0.sorted() != entry.words.sorted() }
                if heard.contains(where: { words in others.contains { ActionText.couldName(words, $0) } }) { continue }
                result[entry.words.sorted()] = entry.address
            }
            return result
        }

        /// One visible address and nothing else.
        static func isPlainAddress(_ text: String) -> Bool {
            let parts = text.split(separator: "@", omittingEmptySubsequences: false)
            return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && !text.contains(where: \.isWhitespace)
                && !text.contains(where: { ",;<>\"".contains($0) })
                && text.unicodeScalars.count <= Caps.address && MarkdownText.strippingBidiAndControls(text) == text
        }

        /// The most places one search returns, and the most it looks at.
        private static let placeLimit = 1_000
        private static let searchLimit = 5_000

        /// The places where these words stand next to each other, in order, in the whole meeting or in one line.
        /// `isComplete` is `false` when a limit stopped the search: then the places prove nothing about the others.
        func places(of words: [String], inLine only: Int? = nil) -> (places: [Place], isComplete: Bool) {
            let ids = words.compactMap { wordIDs[$0] }
            guard !ids.isEmpty, ids.count == words.count,
                let rarest = ids.indices.min(by: { occurrences[ids[$0]].count < occurrences[ids[$1]].count })
            else { return ([], true) }
            let all = occurrences[ids[rarest]]
            let range = only.map { line in
                Self.firstIndex(in: all, ofLine: line)..<Self.firstIndex(in: all, ofLine: line + 1)
            }
            var result: [Place] = []
            for (seen, place) in all[range ?? all.indices].enumerated() {
                if seen == Self.searchLimit || result.count == Self.placeLimit { return (result, false) }
                let start = place.position - rarest
                let line = lines[place.line].ids
                guard start >= 0, start + ids.count <= line.count,
                    ids.indices.allSatisfy({ line[start + $0] == ids[$0] })
                else { continue }
                result.append(Place(line: place.line, position: start))
            }
            return (result, true)
        }

        /// The places are in the order of the lines.
        private static func firstIndex(in places: [Place], ofLine line: Int) -> Int {
            var low = 0
            var high = places.count
            while low < high {
                let middle = (low + high) / 2
                if places[middle].line < line { low = middle + 1 } else { high = middle }
            }
            return low
        }

        /// The line's own text of these words.
        func text(line: Int, words: Range<Int>) -> String {
            let line = lines[line]
            guard words.lowerBound >= 0, words.upperBound <= line.folded.ranges.count, !words.isEmpty else { return "" }
            return String(
                line.text.unicodeScalars[
                    line.folded.ranges[words.lowerBound]
                        .lowerBound..<line.folded.ranges[words.upperBound - 1].upperBound])
        }

        /// What stands between a word and the one before it (or the end of the line).
        func gap(line: Int, before word: Int) -> String {
            String(lines[line].folded.gap(before: word, in: lines[line].text))
        }

        func isSentenceEnd(line: Int, before word: Int) -> Bool {
            gap(line: line, before: word).contains { ".;!?…\n".contains($0) }
        }

        /// Punctuation, or the beginning of the line, stands before the word.
        func startsClause(line: Int, _ word: Int) -> Bool {
            word == 0 || gap(line: line, before: word).contains { !$0.isWhitespace && !"'’-".contains($0) }
        }

        /// The words with the rest of their clause, at most `reach` words on each side.
        func clause(around words: Range<Int>, line: Int, reach: Int = .max) -> Range<Int> {
            extended(words, line: line, reach: reach) { startsClause(line: line, $0) }
        }

        /// The words with the rest of their sentence, at most `reach` words on each side. Inside a sentence the next
        /// word is small or a number: "o 10.30", "o godz. 10", "at 2 p.m. for an hour", "o 10… na godzinę".
        func sentence(around words: Range<Int>, line: Int, reach: Int = .max) -> Range<Int> {
            extended(words, line: line, reach: reach) { startsSentence(line: line, $0) }
        }

        func startsSentence(line: Int, _ word: Int) -> Bool {
            let gap = gap(line: line, before: word)
            if gap.contains("\n") { return true }
            return gap.contains { ".!?…".contains($0) } && lines[line].isCapitalised(word)
                && !(word > 0 && ["mr", "mrs", "ms", "dr"].contains(lines[line].folded.tokens[word - 1]))
        }

        private func extended(
            _ words: Range<Int>, line: Int, reach: Int = .max, isStart: (Int) -> Bool
        ) -> Range<Int> {
            let count = lines[line].folded.tokens.count
            var (low, high) = (words.lowerBound, words.upperBound)
            while low > 0, words.lowerBound - low < reach, !isStart(low) { low -= 1 }
            while high < count, high - words.upperBound < reach, !isStart(high) { high += 1 }
            return low..<high
        }

        /// The names in a stretch of a line.
        func names(line: Int, words: Range<Int>, kind: ActionKind) -> ActionNames {
            ActionNames(words: self.words(line: line, words), isEnglish: isEnglish, kind: kind)
        }

        /// A stretch of a line as the rules about names read it.
        func words(line: Int, _ words: Range<Int>) -> [ActionNames.Word] {
            words.map { word in
                ActionNames.Word(
                    text: lines[line].folded.tokens[word],
                    written: text(line: line, words: word..<word + 1).lowercased(),
                    isCapitalised: lines[line].isCapitalised(word), startsClause: startsClause(line: line, word))
            }
        }

        /// The names of the other speakers and of the guests.
        func otherNames(than speaker: Speaker?) -> [[String]] {
            let own = speaker.map { ActionText.fullName($0.label) } ?? []
            return peopleNames.filter { $0 != own }
        }
    }

    /// Looks for full names said as one name, in any grammatical case.
    private struct SpokenNames {
        private let byInitial: [Character: [String]]
        private let wordIDs: [String: Int]
        private let occurrences: [[Place]]
        private let lines: [Material.Line]
        private let labels: [[String]]
        /// English has no case endings, so only the name itself counts.
        private let isEnglish: Bool

        init(
            wordIDs: [String: Int], occurrences: [[Place]], lines: [Material.Line], labels: [[String]], isEnglish: Bool
        ) {
            self.isEnglish = isEnglish
            self.wordIDs = wordIDs
            self.occurrences = occurrences
            self.lines = lines
            self.labels = labels
            byInitial = Dictionary(grouping: wordIDs.keys) { $0.first ?? " " }
        }

        /// The name is a speaker's label.
        func isLabel(_ name: [String]) -> Bool {
            labels.contains { label in
                let words = ActionText.fullName(label.joined(separator: " "))
                return words == name || words == name.reversed()
            }
        }

        /// The different ways this guest's first name was said, or `nil` when it was said at least once as somebody
        /// else's: with another surname ("Annie Nowak") or as a part of a longer name ("Anna-Maria"). Only words with a
        /// capital letter count, because some first names are ordinary words too ("Will").
        func forms(ofFirstName first: String, of name: [String]) -> Set<String>? {
            let surnames = name.filter { $0 != first }
            var result: Set<String> = []
            for form in first.first.flatMap({ byInitial[$0] }) ?? [] where isHeard(form, as: first) {
                for place in wordIDs[form].map({ occurrences[$0] }) ?? [] {
                    let line = lines[place.line]
                    guard line.isCapitalised(place.position) else { continue }
                    for neighbour in [place.position - 1, place.position + 1] {
                        guard line.isPartOfName(neighbour, beside: place.position) else { continue }
                        let word = line.folded.tokens[neighbour]
                        if !surnames.contains(where: { ActionText.isForm(word, of: $0) }) { return nil }
                    }
                    // "Will do" says no Will.
                    if form != first || !Material.wordNames.contains(first)
                        || line.isUsedAsName(place.position, of: name)
                    {
                        result.insert(form)
                    }
                }
            }
            return result
        }

        private func isHeard(_ heard: String, as name: String) -> Bool {
            isEnglish ? heard == name : ActionText.isForm(heard, of: name)
        }

        /// The different ways "Anna Kowalska" was said as one name: "Annie Kowalskiej", "Kowalska Anna".
        func forms(of name: [String]) -> Set<[String]> {
            var result: Set<[String]> = []
            for order in [name, Array(name.reversed())] {
                let forms = order.map { part in
                    Set((part.first.flatMap { byInitial[$0] } ?? []).filter { isHeard($0, as: part) })
                }
                for first in forms.first ?? [] {
                    for place in wordIDs[first].map({ occurrences[$0] }) ?? [] {
                        let words = lines[place.line].folded.tokens
                        guard place.position + forms.count <= words.count,
                            forms.indices.allSatisfy({ forms[$0].contains(words[place.position + $0]) })
                        else { continue }
                        result.insert(Array(words[place.position..<place.position + forms.count]))
                    }
                }
            }
            return result
        }
    }
}

// MARK: - Assignment

/// What a quote says about who does the task (spec rule 4, line 710), and whether it takes a promise back (rule 7). It
/// knows a closed list of Polish and English verbs, so it misses forms rather than inventing one: what it does not
/// recognise leaves the task with the line's speaker, and a promise on its card.
struct ActionAssignment {
    /// Folded words: those of the quote and a few around it.
    let words: [String]
    /// The same words in lower case as they stand in the transcript: "wyślę" (I) and "wyśle" (he or she) fold alike.
    let written: [String]
    /// Punctuation, or the beginning of the line, stands before the word.
    let breaks: [Bool]
    /// The quote among `words`.
    let quote: Range<Int>
    /// The place of the first word in its line.
    let offset: Int
    let isEnglish: Bool
    /// A condition stands before the quote, in its clause.
    let isSupposed: Bool
    /// Set by `speakerTakesTask` alone: only the verbs listed for it promise or take.
    var isForOwnTask = false
    /// The words with a negation before them in their sentence; `ownPromise` alone reads it.
    var denied: Set<Int> = []

    // MARK: Who does it

    /// The quote gives the task to the person named at these words of the line: "przypiszę Oli", "give it to Leo", "Ola
    /// założy ticket", "Ola, możesz założyć ticket?". Being mentioned ("ticket dla Oli", "for Leo") is not enough, and a
    /// promise of the speaker's own ("założę ticket, Ola o to prosiła") keeps the task with the speaker.
    func assigns(to lineWords: Range<Int>) -> Bool {
        let name = lineWords.lowerBound - offset..<lineWords.upperBound - offset
        guard name.lowerBound >= quote.lowerBound, name.upperBound <= quote.upperBound else { return false }
        let isAsking = isQuestioned(name)
        if !isAsking, isGiven(to: name) { return true }
        return !speakerPromises && (!isAsking && isSubject(name) || isAsked(name))
    }

    /// "Nie wiem, czy Tomek założy ticket", "if Tomek files it", "Tomek założy ticket czy ja?": nobody was given
    /// the task.
    private func isQuestioned(_ name: Range<Int>) -> Bool {
        var index = name.lowerBound
        while index > 0, !breaks[index] {
            index -= 1
            if ["czy", "if", "whether"].contains(words[index]) { return true }
        }
        index = name.upperBound
        while index < words.count, !breaks[index] || words[index] == "czy" {
            if words[index] == "czy" { return true }
            index += 1
        }
        return false
    }

    /// Whether the person at these words does it is asked, not said ("czy Ola to zrobi?").
    func doubts(_ lineWords: Range<Int>) -> Bool {
        let name = lineWords.lowerBound - offset..<lineWords.upperBound - offset
        return name.lowerBound >= 0 && name.upperBound <= words.count && isQuestioned(name)
    }

    /// The words say that the person at these words does it: "Ola założy ticket", "Leo will file it".
    func saysDoes(_ lineWords: Range<Int>) -> Bool {
        let name = lineWords.lowerBound - offset..<lineWords.upperBound - offset
        return name.lowerBound >= quote.lowerBound && name.upperBound <= quote.upperBound && !isQuestioned(name)
            && isSubject(name)
    }

    /// The person at these words gets the task from a verb of assigning or giving, whatever they are called.
    func gives(to lineWords: Range<Int>) -> Bool {
        let name = lineWords.lowerBound - offset..<lineWords.upperBound - offset
        return name.lowerBound >= quote.lowerBound && name.upperBound <= quote.upperBound && !isQuestioned(name)
            && isGiven(to: name)
    }

    static func isImperative(_ word: String) -> Bool { imperatives.contains(word) }

    static func isEnglishTaskVerb(_ word: String) -> Bool { englishVerbs.contains(word) }

    /// The speaker takes the task over, in words that say so: "wezmę to", "założę go sama", "I'll take it", "assign it to
    /// me". An ordinary promise ("założę ticket jutro") does not say that it changes who does the task.
    var speakerTakesOver: Bool {
        quote.contains { index in
            if let verb = promise(at: index) {
                if !isEnglish, quote.contains(where: { ["sam", "sama", "samodzielnie"].contains(words[$0]) }) {
                    return true
                }
                if quote.contains(where: { words[$0] == "myself" }) { return true }
                return takes(at: verb)
            }
            guard Self.giveVerbs.contains(words[index]) || Self.isAssignVerb(words[index]), !isDenied(index) else {
                return false
            }
            // "Daj mi znać" and "give me a second" hand over no task.
            if isForOwnTask, !Self.isAssignVerb(words[index]), !hasObject(beside: index) { return false }
            return (index + 1..<min(index + 6, quote.upperBound)).contains { next in
                ["mi", "mnie", "sobie", "siebie", "me", "myself"].contains(words[next])
                    && !breaks[index + 1...next].contains(true)
            }
        }
    }

    /// A verb of taking a task, with the task as its object: "wezmę to", "I'll take that one", not "I'll take a look".
    private func takes(at verb: Int) -> Bool {
        let next = word(verb + 1)
        if ["wezme", "biore", "przejme", "przejmuje", "zajme", "zajmuje", "ogarne", "ogarniam"].contains(words[verb]) {
            return !Self.noTaskAfterTaking.contains(next)
        }
        guard ["take", "do", "handle", "own", "keep"].contains(words[verb]) else { return false }
        return ["it", "this", "that", "the", "over", "on"].contains(next) && word(verb + 2) != "back"
            || next == "care" && word(verb + 2) == "of"
    }

    private func word(_ index: Int) -> String { words.indices.contains(index) ? words[index] : "" }

    /// "Biorę urlop", "wezmę udział": after a verb of taking, these are no task.
    private static let noTaskAfterTaking: Set<String> = ["udzial", "urlop", "wolne", "pod", "ze", "sobie"]

    /// The thing that is given stands beside the verb, in its clause: "daj to mnie", "give me that one".
    private func hasObject(beside verb: Int) -> Bool {
        (max(quote.lowerBound, verb - 2)..<min(verb + 6, quote.upperBound)).contains { index in
            let isObject = Self.objects.contains(words[index]) && !(isEnglish && words[index] == "to")
            return (isObject || Self.isTaskNoun(words[index]))
                && !breaks[min(index, verb) + 1..<max(index, verb) + 1].contains(true)
        }
    }

    /// "Nie przypiszę", "won't assign", "do not give".
    private func isDenied(_ index: Int) -> Bool {
        (max(0, index - 2)..<index).contains {
            ["nie", "not"].contains(words[$0]) || (words[$0] == "t" && $0 > 0 && !breaks[$0])
        }
    }

    // MARK: Promises

    /// The speaker promises something in the first person.
    var speakerPromises: Bool { quote.contains { promise(at: $0) != nil } }

    /// The quote has the speaker's takeover or promise, for a ticket the writer gives to them (LIN-54). Narrower than
    /// `speakerTakesOver` and `speakerPromises`: only a verb of a task listed whole counts, so a noun of the same shape
    /// ("naprawę"), "I" alone, "I can see" or "let me know" does not, and a verb left out costs a question.
    var speakerTakesTask: Bool {
        var narrow = self
        narrow.isForOwnTask = true
        return narrow.speakerTakesOver || narrow.speakerPromises
    }

    /// The verb of a first-person promise that starts here ("założę", "I'll file", "let me check"), unless it is denied.
    private func promise(at index: Int) -> Int? {
        if isForOwnTask { return ownPromise(at: index) }
        if Self.isTaskVerb(words[index]) || ["bede"].contains(words[index]) {
            let form = written[index]
            let isFirstPerson = form.hasSuffix("ę") || (form.hasSuffix("am") && !form.hasSuffix("łam"))
            return isFirstPerson && !isDenied(index) ? index : nil
        }
        return englishPromise(at: index)
    }

    private func englishPromise(at index: Int) -> Int? {
        var verb: Int
        if words[index] == "i", ["ll", "will", "shall", "can"].contains(word(index + 1)) {
            verb = index + 2
        } else if words[index] == "let", word(index + 1) == "me" {
            verb = index + 2
        } else if words[index] == "i", ["m", "am"].contains(word(index + 1)), word(index + 2) == "going" {
            verb = index + 4
        } else {
            return nil
        }
        while ["just", "probably", "actually", "then", "also", "have", "to", "definitely"].contains(word(verb)) {
            verb += 1
        }
        guard quote.contains(verb), words[verb] != "not" else { return nil }
        return verb
    }

    private func ownPromise(at index: Int) -> Int? {
        if Self.ownVerbs.contains(written[index]) {
            // "Zakładam, że to działa", "dodam tylko, że…" say something and take nothing.
            let next = ["tylko", "jeszcze"].contains(word(index + 1)) ? index + 2 : index + 1
            let isSaying = ["zakladam", "dodam"].contains(words[index]) && word(next) == "ze"
            // "Dostałam zapytanie" takes it up; "dostałem maila, że…" and "dostałam ticket, trzeba…" only report.
            let isReport =
                ["dostalam", "dostalem"].contains(words[index])
                && (breaks[quote.dropFirst()].contains(true)
                    || quote.contains { written[$0] == "że" || Self.isNeed(words[$0]) })
            // "Biorę urlop" takes time off, not a task.
            let isTimeOff =
                ["biore", "wezme"].contains(words[index]) && Self.noTaskAfterTaking.contains(word(index + 1))
            return isSaying || isReport || isTimeOff || isDenied(index) || denied.contains(index) ? nil : index
        }
        // "Będę to sprawdzał", not "będę na urlopie".
        if words[index] == "bede" {
            let work = (index + 1..<min(index + 4, quote.upperBound)).first { next in
                Self.isTaskVerb(words[next]) && ["ć", "ł", "ła"].contains { written[next].hasSuffix($0) }
            }
            guard let work, !isDenied(index), !denied.contains(work) else { return nil }
            return index
        }
        // "Billing will be fixed by me."
        let afterBe = index + 1..<min(index + 4, quote.upperBound)
        if words[index] == "be", ["will", "ll"].contains(word(index - 1)),
            let by = afterBe.first(where: { words[$0] == "by" && word($0 + 1) == "me" })
        {
            return denied.contains(by) ? nil : index
        }
        // "I'm adding it", with the thing right after: "I'm following" and "I'm looking forward" promise nothing.
        if words[index] == "i", ["m", "am"].contains(word(index + 1)) {
            var verb = index + 2
            while ["just", "also", "actually", "now", "then", "probably", "definitely"].contains(word(verb)) {
                verb += 1
            }
            if quote.contains(verb), Self.plainForms(of: words[verb]).contains(where: Self.workVerbs.contains),
                ["it", "this", "that"].contains(word(verb + 1))
            {
                return denied.contains(verb) ? nil : verb
            }
        }
        guard let verb = englishPromise(at: index) else { return nil }
        // "I'll have the numbers ready", not "I'll have the backend team look".
        let isHavingReady =
            word(verb - 1) == "have"
            && (verb..<min(verb + 4, quote.upperBound)).contains { words[$0] == "ready" }
        return (isHavingReady || Self.workVerbs.contains(words[verb])) && !denied.contains(verb) ? verb : nil
    }

    /// What "adding", "writing" or "putting" can be a form of.
    static func plainForms(of word: String) -> [String] {
        guard word.hasSuffix("ing") else { return [] }
        let stem = String(word.dropLast(3))
        let undoubled = stem.count > 2 && stem.last == stem.dropLast().last ? [String(stem.dropLast())] : []
        return [stem, stem + "e"] + undoubled
    }

    /// "Trzeba", "musi", "powinna", "należy": something has to be done, by whoever.
    private static func isNeed(_ word: String) -> Bool {
        ["trzeba", "nalezy"].contains(word) || ["musi", "musz", "powin"].contains { word.hasPrefix($0) }
    }

    /// Polish verbs of the speaker's own work, as they are written. A verb is here when in the first person the speaker
    /// does the thing and no ordinary use gives it to somebody else: not asking or telling ("zapytam", "poproszę",
    /// "dopilnuję"), not giving or moving ("dam", "załatwię", "przekażę", "przepiszę na Tomka", "rozpisuję na zespół"),
    /// and no word said to agree or to run the meeting ("potwierdzam", "kupuję to", "przejdę do następnego punktu").
    private static let ownVerbs: Set<String> = Set(
        """
        aktualizuję analizuję biorę buduję czyszczę dodaję dodam doczytam dokańczam dokończę dokumentuję dokupię
        dokupuję domawiam domówię dopiszę dopisuję dorzucę dostałam dostałem dostarczę drukuję dzwonię implementuję
        instaluję konfiguruję kończę kupię montuję nagram nagrywam naprawiam naprawię napiszę obdzwaniam
        obdzwonię obejrzę obliczam obliczę odbiorę oddzwaniam oddzwonię odeślę odnawiam odnowię odpiszę odpisuję
        odpowiem odświeżam odświeżę ogarnę ogarniam opiszę opisuję opłacam opłacę opracowuję opracuję opublikuję
        piszę podeślę podliczę policzę poprawiam poprawię porządkuję posprzątam postaram poszukam potwierdzę
        przeanalizuję przebuduję przeczytam przedłużam przedłużę przedzwonię przeglądam przejmę przejmuję
        przejrzę przeliczam przeliczę przelutuję przeniosę przerabiam przerobię przesyłam przetestuję przetłumaczę
        przygotowuję przygotuję prześlę publikuję rezerwuję robię rozliczam rozliczę rozpiszę rozsyłam
        rozwiesze rozwieszę roześlę skoryguję skonfiguruję skontaktuję skończę spiszę spisuję sprawdzam sprawdzę
        sprzątam spróbuję stworzę testuję tworzę udokumentuję umawiam umówię uporządkuję ustalam ustalę ustawiam
        ustawię usunę usuwam utworzę uzupełniam uzupełnię wdrażam wdrożę weryfikuję wezmę wpiszę wpisuję wybiorę
        wydrukuję wyczyszczę wyliczam wyliczę wymieniam wymienię wypełniam wypełnię wystawiam wystawię wysyłam
        wyślę zadzwonię zaimplementuję zainstaluję zajmę zajmuję zakładam zaktualizuję założę zamawiam
        zamknę zamontuję zamówię zanotuję zapraszam zaplanuję zaprojektuję zaproszę zapłacę zarezerwuję zatwierdzę
        zbiorę zbuduję zestawiam zestawię zgłaszam zgłoszę zliczę zmienię zorganizuję zrobię zweryfikuję złożę
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    /// Beside `englishVerbs`, for the same reading.
    private static let ownEnglishVerbs: Set<String> = [
        "arrange", "build", "buy", "calculate", "cancel", "chase", "clean", "compile", "complete", "configure",
        "confirm", "correct", "debug", "delete", "deploy", "document", "edit", "fill", "finalise", "finalize",
        "forward", "implement", "install", "measure", "merge", "migrate", "move", "order", "organise", "organize",
        "pay", "phone", "ping", "post", "print", "proofread", "publish", "rebuild", "recalculate", "reconcile", "redo",
        "refactor", "remove", "rename", "renew", "reorder", "reply", "reschedule", "respond", "revise", "rewrite",
        "ring", "run", "ship", "sort", "submit", "summarise", "summarize", "test", "tidy", "translate", "upload",
        "validate", "verify",
    ]
    /// The English verbs the narrow reading takes. "Make" is left out, for "I'll make Tom do it".
    private static let workVerbs = englishVerbs.union(ownEnglishVerbs).subtracting(["make"])

    // MARK: Forms of assignment

    /// Before a name these make it something other than the person who gets the task.
    static let prepositions: Set<String> = [
        "dla", "for", "z", "ze", "od", "do", "u", "o", "na", "po", "przez", "przed", "w", "we", "with", "from", "about",
        "by", "of", "to", "przy", "bez", "jak", "niz", "than", "like", "via", "at", "on",
    ]
    static let giveVerbs: Set<String> = [
        "dam", "daje", "damy", "dajemy", "dac", "daj", "dajmy", "dajcie", "oddam", "oddaje", "oddac", "oddaj",
        "przekaze",
        "przekazuje", "przekazac", "przekaz", "give", "giving", "hand", "handing", "pass", "passing", "delegate",
    ]
    /// The task as the thing that is given.
    private static let objects: Set<String> = [
        "go", "to", "ja", "je", "ten", "te", "it", "this", "that", "them", "one",
    ]
    private static func isTaskNoun(_ word: String) -> Bool {
        ["ticket", "zadani", "task", "zgloszeni", "temat", "spraw", "blad", "issue", "bug", "job"].contains {
            word.hasPrefix($0)
        }
    }
    static func isAssignVerb(_ word: String) -> Bool {
        ["przypis", "przypisz", "przydziel", "powierz", "zlec", "assign"].contains { word.hasPrefix($0) }
    }
    /// What may follow the name in "dam Oli, …" without being the thing that is given ("dam Oli znać", "give Leo access").
    private static let connectors: Set<String> = [
        "bo", "i", "a", "oraz", "albo", "lub", "zeby", "do", "na", "w", "od", "jutro", "dzis", "dzisiaj", "pojutrze",
        "skoro", "jak", "ze", "z", "termin", "po", "przed", "ale", "and", "because", "so", "on", "until", "tomorrow",
        "today", "as", "since", "next", "with", "but", "by", "then", "or",
    ]

    /// "Przypiszę Oli", "daję go Kubie", "ticket na eksport dam Uli", "give it to Leo", "assign Leo".
    private func isGiven(to name: Range<Int>) -> Bool {
        let before = word(name.lowerBound - 1)
        // "Leo's ticket" is a ticket, not Leo.
        if word(name.upperBound) == "s", !breaks[name.upperBound],
            !["going", "got"].contains(word(name.upperBound + 1))
        {
            return false
        }
        var verb = name.lowerBound - 1
        while verb >= quote.lowerBound, name.lowerBound - verb <= 8, !breaks[verb + 1] {
            defer { verb -= 1 }
            let isAssign = Self.isAssignVerb(words[verb])
            guard isAssign || Self.giveVerbs.contains(words[verb]) else { continue }
            if isDenied(verb) { return false }
            let isNext = verb == name.lowerBound - 1
            let between = words[(verb + 1)..<name.lowerBound]
            if isAssign { return isNext || ["to", "do", "na"].contains(before) || !Self.prepositions.contains(before) }
            let isPolish = !["give", "giving", "hand", "handing", "pass", "passing", "delegate"].contains(words[verb])
            let followed = word(name.upperBound)
            let gives: Bool
            if isPolish {
                // "To" is "it" here: "dam to Oli".
                guard before == "to" || !Self.prepositions.contains(before) else { return false }
                var clause = verb
                while clause > quote.lowerBound, !breaks[clause] { clause -= 1 }
                gives =
                    between.contains { Self.objects.contains($0) } || Self.isTaskNoun(followed)
                    || words[clause..<name.lowerBound].contains(where: Self.isTaskNoun)
                    || verb > clause && Self.objects.contains(words[verb - 1])
            } else if before == "to" {
                let object = between.dropLast().filter { $0 != "over" }
                gives =
                    object.contains(where: Self.isTaskNoun)
                    || (object.last.map(Self.objects.contains) == true && object.count <= 2)
            } else {
                return isNext && (Self.objects.contains(followed) || Self.isTaskNoun(word(name.upperBound + 1)))
            }
            return gives
                && (name.upperBound >= words.count || breaks[name.upperBound] || Self.connectors.contains(followed)
                    || Self.isTaskNoun(followed))
        }
        return false
    }

    /// The name is who will do it: "Ola założy ticket", "niech Ola to zrobi", "Leo will file it", "Leo is going to fix it".
    private func isSubject(_ name: Range<Int>) -> Bool {
        let before = word(name.lowerBound - 1)
        if !breaks[name.lowerBound], Self.prepositions.contains(before) { return false }
        let fillers: Set<String> = [
            "sie", "to", "go", "ja", "je", "tym", "tam", "tu", "juz", "nam", "mi", "ci", "tez", "wam", "im", "mu",
            "jej",
            "ten", "jutro", "dzis", "potem", "also", "just", "then", "probably",
        ]
        var next = name.upperBound
        while next < quote.upperBound, next - name.upperBound < 4, !breaks[next] {
            defer { next += 1 }
            let current = words[next]
            if current == "nie" || current == "not" { return false }
            if Self.isTaskVerb(current) { return Self.isDoer(written[next]) || isSecondPerson(current) }
            if ["ma", "musi", "powinien", "powinna", "moze", "bedzie"].contains(current) {
                return (next + 1..<min(next + 4, quote.upperBound)).contains {
                    Self.isTaskVerb(words[$0]) && words[$0].hasSuffix("c")
                } && !words[next..<min(next + 3, quote.upperBound)].contains("nie")
            }
            let isModal =
                ["will", "ll", "shall", "should", "must", "can"].contains(current)
                || (["is", "s"].contains(current) && word(next + 1) == "going")
                || (["has", "needs"].contains(current) && word(next + 1) == "to")
            if isModal {
                return (next + 1..<min(next + 5, quote.upperBound)).contains { Self.englishVerbs.contains(words[$0]) }
                    && !words[next..<min(next + 4, quote.upperBound)].contains("not")
            }
            if ["let", "have"].contains(before) { return Self.englishVerbs.contains(current) }
            if !fillers.contains(current) { return false }
        }
        return false
    }

    /// The name is called, and the same sentence asks: "Ola, możesz założyć ticket?", "Could you file it, Leo?".
    private func isAsked(_ name: Range<Int>) -> Bool {
        guard breaks[name.lowerBound], name.upperBound >= words.count || breaks[name.upperBound] else { return false }
        return quote.contains { index in
            guard !name.contains(index), !isDenied(index) else { return false }
            let current = words[index]
            if isSecondPerson(current) || ["mozesz", "moglbys", "moglabys"].contains(current) { return true }
            if Self.imperatives.contains(current) { return !written[index].hasSuffix("ę") }
            if ["could", "can", "would", "will"].contains(current) { return word(index + 1) == "you" }
            if current == "please" { return Self.englishVerbs.contains(word(index + 1)) }
            return index == name.upperBound && Self.englishVerbs.contains(current)
        }
    }

    /// "Założy", "zrobi", "wyśle", "zakłada": not "założę", and not the past "założyła".
    private static func isThirdPerson(_ form: String) -> Bool {
        ["y", "i", "e", "a"].contains { form.hasSuffix($0) } && !form.hasSuffix("ła") && !form.hasSuffix("li")
            && !form.hasSuffix("ły")
    }

    /// The third person who will do it. "Założyłby" would, and gives nobody anything.
    static func isDoer(_ form: String) -> Bool {
        isThirdPerson(form) && !["łby", "łaby", "łoby", "liby", "łyby"].contains { form.hasSuffix($0) }
    }

    private func isSecondPerson(_ word: String) -> Bool {
        Self.isTaskVerb(word) && word.hasSuffix("sz") && !Self.imperatives.contains(word)
    }

    /// The stems of the verbs a task is promised with.
    static func isTaskVerb(_ word: String) -> Bool { verbStem(word) != nil }

    private static func verbStem(_ word: String) -> String? {
        guard word.count >= 4 else { return nil }
        return verbStems.first { word.hasPrefix($0) }
    }

    private static let verbStems = [
        "zaloz", "zaklada", "zrob", "robi", "wysl", "wysyl", "przesl", "rozesl", "napisz", "napisa", "opisz", "opisa",
        "przygotuj", "przygotow", "popraw", "wpisz", "wpisa", "wpisuj", "dopisz", "dopisa", "utworz", "stworz",
        "zglosz",
        "zglosi", "zglasz", "sprawdz", "uzupeln", "zajm", "wezm", "wezmi", "biore", "bierz", "przejm", "dodam", "dodaj",
        "doda", "napraw", "umowi", "umawia", "dokoncz", "ogarn", "przejrz", "przetestuj", "wdroz", "zadzwon", "zaprosz",
        "zapros", "zarezerwuj", "zaplanuj", "ustaw", "ustal", "zorganizuj", "poprosz", "zmieni", "usun", "odnow",
    ]
    private static let imperatives: Set<String> = [
        "zaloz", "zrob", "wyslij", "przeslij", "napisz", "opisz", "przygotuj", "popraw", "wpisz", "dopisz", "utworz",
        "stworz", "zglos", "sprawdz", "uzupelnij", "zajmij", "wez", "przejmij", "dodaj", "napraw", "umow", "dokoncz",
        "ogarnij", "przejrzyj", "przetestuj", "wdroz", "zadzwon", "zapros", "zarezerwuj", "zaplanuj", "ustaw", "prosze",
    ]
    private static let englishVerbs: Set<String> = [
        "file", "open", "create", "take", "handle", "do", "write", "send", "make", "fix", "own", "add", "check",
        "prepare",
        "look", "set", "review", "update", "draft", "raise", "log", "pick", "follow", "finish", "schedule", "book",
        "call",
        "invite", "share", "email", "investigate", "put",
    ]

    // MARK: Taking back

    static let conditionals: Set<String> = ["jesli", "jezeli", "jak", "gdyby", "czy", "if", "unless", "whether"]

    /// "Jeśli nie wyślę oferty", "a co jak nie wyślę", "if I won't send it": a case that is thought of, not a decision.
    private func isSupposed(_ index: Int) -> Bool {
        if isSupposed, index == quote.lowerBound || !breaks[quote.lowerBound + 1...index].contains(true) { return true }
        var word = index
        while word > 0, index - word < 3, !breaks[word] {
            word -= 1
            if Self.conditionals.contains(words[word]) { return true }
        }
        return false
    }

    /// The words deny the speaker's own promise ("nie wyślę", "I won't send"), give it to somebody else ("jednak wyśle
    /// dział obsługi", "nie ja") or cancel it. Not when they promise something at the same time: "nie dziś, wyślę jutro"
    /// moves a promise.
    var takesBack: Bool {
        let cancels = quote.contains { index in
            if isSupposed(index) { return false }
            // "I'll drop the report in the folder" hands it over; only "drop it" and "drop that" give it up.
            if words[index] == "drop" {
                return !isDenied(index)
                    && (["it", "that"].contains(word(index + 1)) || index + 1 >= words.count || breaks[index + 1])
            }
            return !isDenied(index)
                && ([
                    "skresl", "wykresl", "anuluj", "odwoluj", "odwolam", "rezygnuj", "odpuszcz", "wycofuj", "zapomnij",
                ]
                .contains { words[index].hasPrefix($0) }
                    || ["cancel", "scrap", "forget"].contains(words[index]))
        }
        if cancels { return true }
        if speakerPromises { return false }
        return quote.contains { index in
            if isSupposed(index) { return false }
            let next = word(index + 1)
            switch words[index] {
            case "nie":
                if next == "ja" { return quote.contains(index + 1) }
                // "Nie mogę się doczekać" looks forward to it, and "nie wyślę dzisiaj" only moves it.
                if quote.contains(where: { words[$0].hasPrefix("doczek") }) || isDeferred(after: index) {
                    return false
                }
                // "Nie wyślę", "nie będę tego wysyłać", "nie dam rady", "nie mogę".
                return (index + 1..<min(index + 3, quote.upperBound)).contains { verb in
                    let isOwn = written[verb].hasSuffix("ę") || written[verb].hasSuffix("am")
                    return isOwn && !written[verb].hasSuffix("łam")
                        && (Self.isTaskVerb(words[verb]) || ["bede", "moge", "dam"].contains(words[verb]))
                }
            case "jednak":
                return (index + 1..<quote.upperBound).contains {
                    Self.isTaskVerb(words[$0]) && Self.isThirdPerson(written[$0])
                }
            case "won", "can":
                return next == "t" && index > quote.lowerBound && words[index - 1] == "i" && !isDeferred(after: index)
            case "cannot":
                return index > quote.lowerBound && words[index - 1] == "i" && !isDeferred(after: index)
            case "not":
                let before = index > quote.lowerBound ? words[index - 1] : ""
                if next == "me" { return true }
                let isOwn =
                    (next == "going" && ["m", "am"].contains(before))
                    || (before == "will" && index > quote.lowerBound + 1 && words[index - 2] == "i")
                return isOwn && !isDeferred(after: index)
            default:
                return false
            }
        }
    }

    /// A refusal with a time or a condition after it keeps the promise: "not today", "nie wyślę bez twojej zgody".
    private func isDeferred(after index: Int) -> Bool {
        let limits: Set<String> = [
            "dzis", "dzisiaj", "jutro", "teraz", "jeszcze", "bez", "przed", "zanim", "dopoki", "poki", "today",
            "tonight", "tomorrow", "until", "till", "before", "without", "unless", "yet",
        ]
        // To the end of the quote, and on to the end of its clause.
        var next = index + 1
        while next < words.count, next < quote.upperBound || !breaks[next] {
            if limits.contains(words[next]) { return true }
            next += 1
        }
        return false
    }

    /// The words that take a promise back are about this one: they share a word of its title that tells it from others;
    /// or they say only "it" and deny the verb of its own quote.
    static func refers(_ evidence: [String], toTitle title: String, quote: String) -> Bool {
        // The title as promises are compared (`isOfTheSameTitle`), so signs around it do not hide its words.
        let subjects = ActionText.titleKeyWords(title).filter {
            $0.count > 2 && !ActionText.stopWords.contains($0) && !isTaskNoun($0) && !isTaskVerb($0)
                && !generalWords.contains($0) && !englishVerbs.contains($0)
        }
        func isSame(_ first: String, _ second: String) -> Bool {
            first == second || NotesText.wordsMatch(first, second) || NotesText.sharesStem(first, second)
        }
        if subjects.contains(where: { subject in evidence.contains { isSame($0, subject) } }) { return true }
        let promised = ActionText.titleKeyWords(quote)
        func isSharedVerb(_ word: String) -> Bool {
            if let stem = verbStem(word) { return promised.contains { verbStem($0) == stem } }
            return englishVerbs.contains(word) && promised.contains(word)
        }
        return evidence.contains(where: isSharedVerb) && evidence.contains(where: pronouns.contains)
            && evidence.allSatisfy { isSharedVerb($0) || pronouns.contains($0) || smallWords.contains($0) }
    }

    /// The words of a text that say what it is about, for whether a card and a withdrawal speak of one thing
    /// (`ActionMerger.Trace`, LIN-54): no name of `names` in any case, no verb that fits any task ("wyślę", "zrobię";
    /// "zadzwonię" and "invite" stay, and so does a noun made of a verb, "zaproszenie"), no small word, day or number.
    /// An everyday noun that these rules would drop stays ("CV", "zgłoszenie", "the draft").
    static func subjectWords(_ text: String, names: Set<String>) -> Set<String> {
        let words = ActionText.titleKeyWords(text)
        let subjects = words.indices.filter { index in
            let word = words[index]
            guard !names.contains(where: { ActionText.isForm(word, of: $0) }) else { return false }
            if isEverydayNoun(words, at: index) { return true }
            return word.count > 2 && !isNoSubject(word) && !generalWords.contains(word)
                && (!englishVerbs.contains(word) || tellingVerbs.contains(word)) && !giveVerbs.contains(word)
                && !isTaskNoun(word)
                && (!isTaskVerb(word) || isVerbalNoun(word) || tellingStems.contains { word.hasPrefix($0) })
        }
        return Set(subjects.map { words[$0] })
    }

    /// The words of a title that say what it is about. A title names a thing, so no list of verbs and no length limit
    /// applies: only names, small words, numbers, days and the words for the kind of action are left out.
    static func titleSubjects(_ title: String, names: Set<String>) -> Set<String> {
        Set(
            ActionText.titleKeyWords(title).filter { word in
                word.count > 1 && !isNoSubject(word) && !kindWords.contains(word) && !titleSmallWords.contains(word)
                    && !names.contains { ActionText.isForm(word, of: $0) }
            })
    }

    /// A number, a day or a small word.
    private static func isNoSubject(_ word: String) -> Bool {
        word.allSatisfy(\.isNumber) || NotesText.isNumberWord(word) || Temporal.group(of: word) != nil
            || ActionText.stopWords.contains(word) || NotesRelevance.emptyWords.contains(word)
            || talkWords.contains(word) || pronouns.contains(word) || smallWords.contains(word)
    }

    /// A thing that the rules of `subjectWords` take for a verb, a task word or too short a word. The English ones are
    /// verbs too: they count unless the word before makes them one ("I'll review", "to log", "please update").
    private static func isEverydayNoun(_ words: [String], at index: Int) -> Bool {
        let word = words[index]
        if shortOrPolishNouns.contains(word) { return true }
        guard englishNouns.contains(word) else { return false }
        return index == 0 || !verbMarkers.contains(words[index - 1])
    }

    /// Folded, in the forms that are never a verb. Not "sprawie": "w sprawie" is a preposition.
    private static let shortOrPolishNouns: Set<String> = [
        "cv", "pr", "poprawka", "poprawki", "poprawke", "poprawek", "poprawkami", "zgloszenie", "zgloszenia",
        "zgloszeniu", "zgloszen", "blad", "bledu", "bledy", "bledem", "bledow", "sprawa", "sprawy", "sprawe",
        "temat", "tematu", "tematy", "tematem", "dodatek", "dodatku", "dodatki",
    ]
    private static let englishNouns: Set<String> = [
        "draft", "review", "update", "check", "log", "file", "issue", "bug", "set",
    ]
    private static let verbMarkers: Set<String> = [
        "i", "ll", "will", "to", "can", "could", "would", "should", "must", "shall", "may", "might", "t", "not", "me",
        "us", "we", "you", "please", "and", "then", "just", "also", "gonna", "s",
    ]
    private static let kindWords = generalWords.union(["zadanie", "zadania", "zadaniu", "task", "ticket"])
    /// "Follow-up" and "Write-up" share nothing. Shorter words than `subjectWords` reads, so its lists lack them.
    private static let titleSmallWords: Set<String> = [
        "up", "in", "on", "by", "an", "is", "my", "me", "of", "at", "re", "po", "za", "od", "ds",
    ]

    /// One word in two forms: "ankieta", "ankiety", "ankietę"; "umowa", "umowy".
    static func isSameSubject(_ first: String, _ second: String) -> Bool {
        first == second || NotesText.wordsMatch(first, second) || NotesText.sharesStem(first, second)
            || ActionText.isForm(first, of: second) || ActionText.isForm(second, of: first)
    }

    /// Verbs of a task that already say what it is about.
    private static let tellingStems = [
        "zadzwon", "zapros", "zaprosz", "zarezerwuj", "zaplanuj", "zorganizuj", "umowi", "umawia", "przetestuj",
        "wdroz", "napraw", "usun", "odnow",
    ]
    private static let tellingVerbs: Set<String> = ["call", "invite", "book", "schedule"]

    /// "Zaproszenie", "przygotowania". Not "zmienię", which the fold writes the same way as a noun.
    private static func isVerbalNoun(_ word: String) -> Bool {
        ["anie", "ania", "aniu", "aniem", "enie", "enia", "eniu", "eniem"].contains { word.hasSuffix($0) }
            && !word.hasSuffix("ienie")
    }

    /// Words of talk about a promise that `subjectWords` leaves out besides the other lists.
    private static let talkWords: Set<String> = [
        "tej", "tych", "tylko", "bardzo", "chce", "mam", "musze", "mysle", "tydzien", "tygodnia", "tygodniu",
        "przyszlym", "jutro", "dzis", "dzisiaj", "pojutrze", "rano", "today", "tomorrow", "tonight", "week",
        // Words of talk and of giving up: they say nothing about what.
        "care", "actually", "yes", "yeah", "yep", "sure", "okay", "maybe", "please", "thanks", "thank", "sorry", "fine",
        "right", "really", "probably", "anyway", "though", "instead", "anymore", "never", "mind", "nevermind", "wait",
        "nope", "thing", "things", "any", "anyone", "don", "didn", "doesn", "isn", "aren", "wouldn", "couldn",
        "shouldn", "haven", "cancel", "skip", "drop", "forget", "scratch", "przepraszam", "zajme", "zajmie",
        "zajmiemy", "odpuszczam", "odpuszczamy", "odpuscmy", "rezygnuje", "rezygnujemy", "odpada", "anuluje",
        "anulujemy", "odwoluje", "odwolujemy",
    ]

    /// Words of a title that say the kind of the action, not what it is about.
    private static let generalWords: Set<String> = [
        "mail", "maila", "mailem", "email", "wiadomosc", "wiadomosci", "spotkanie", "spotkania", "meeting", "event",
        "kalendarz", "kalendarza", "nowy", "nowa", "nowe", "new", "for", "with", "about", "from", "dla", "przez",
        "oraz",
    ]
    private static let pronouns: Set<String> = [
        "go", "je", "jej", "to", "tego", "ten", "te", "tym", "niej", "nim", "ich", "it", "that", "this", "them", "ja",
    ]
    private static let smallWords: Set<String> = [
        "a", "i", "no", "nie", "jednak", "tak", "dobra", "dobrze", "ok", "okej", "wiec", "jako", "ze", "juz", "w",
        "takim", "razie", "niestety", "sam", "sama", "chyba", "raczej", "u", "siebie", "bede", "moge", "ll", "won", "t",
        "can", "cannot", "will", "not", "sorry", "well", "then", "so", "m", "am", "going", "actually", "after", "all",
        "na", "pewno", "teraz",
    ]
}
