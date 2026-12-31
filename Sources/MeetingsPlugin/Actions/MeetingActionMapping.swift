import CryptoKit
import Foundation
import LintelKit

/// What a card needs from the connected app to be drawn. Empty while nothing is connected.
struct ActionCardContext: Sendable {
    var specs: [ActionFieldSpec] = []
    var appName: String?
    /// The mail accounts the connected apps name (`MeetingActionSource.context`): not every connected one, so a chosen
    /// account that is missing here may still be connected, unless this is empty.
    var accounts: [ActionAccount] = []
    /// The account the card's app is connected with, which a card that shows none is sent with.
    var account: ActionAccount?
    /// `ConnectionStatusSummary.needsSystemSettings` and `appURL` of the card's app.
    var needsSystemSettings = false
    var appURL: URL?
    /// Where the card's app stands; `nil` when nobody asked, and then the card is drawn as if connected.
    var connection: ConnectionStatusSummary.State?
    /// `ConnectionStatusSummary.sentNote` and `ownTaskNote` of the card's app.
    var sentNote: LocalizedStringResource?
    var ownTaskNote: LocalizedStringResource?
    /// `ActionFileReady.isEnabled`, as the source was made with it.
    var readiesFileMail = false

    /// A mail with a promised file, while such a mail may be ready: it keeps the question and only opens as a draft.
    func isDraftOnlyForFile(_ action: StoredAction) -> Bool {
        readiesFileMail && action.kind == .mail && action.flags.needsFile
    }
}

/// Why a card asks, where its fields do not say (`ActionFlags`): a reason of the model, never a sentence of the UI. The
/// words come with the screen that shows it. A closed set a build adds a case to, never changes one of.
enum ActionAskReason: Sendable, Equatable {
    /// The promise was said to be taken back (`ActionFlags.withdrawalReported`) and the user has not answered yet.
    case withdrawalReported
    /// The card needs a file Lintel cannot add (`ActionFlags.asksForFile`). Assumption of 2026-12-23.
    case fileNeeded
    /// The card's text claims a file or a done action (`ActionTextClaim`); only another text answers it. Assumption of
    /// 2026-12-23.
    case textClaim
}

/// Turns a stored action into the card the Notes section draws. Pure.
enum MeetingActionMapping {
    /// Whether a mail's card names the day of its promise (`flags.spokenDay`). Off: the day is as good as the writer's
    /// reading of the words, and nothing in the code catches a misread one ("the offer from Friday"), so it is only
    /// stored, for measuring. On only after a measurement without one wrong or doubtful day.
    static let showsSpokenDay = false

    /// The reason the card asks that its row names, from the flag and so the same after every read. `nil` for a card the
    /// user has answered, and for one that is past asking (approved, running, finished, dismissed or failed). One at a
    /// time: a reported withdrawal first.
    static func askReason(of action: StoredAction) -> ActionAskReason? {
        guard action.state == .ready || action.state == .needsYou else { return nil }
        if action.flags.withdrawalReported { return .withdrawalReported }
        if action.flags.asksForFile { return .fileNeeded }
        return claims(of: action).isEmpty ? nil : .textClaim
    }

    /// What the card's text, as it is now, says that is not so: the card asks as long as the text says it. A detected
    /// card only: on a manual card the words are the user's own, and a record may well say what was done.
    static func claims(of action: StoredAction) -> Set<ActionTextClaim> {
        guard action.origin == .detected else { return [] }
        let texts = action.fields.compactMap { field -> String? in
            switch field.value {
            case .text(let text), .longText(let text): text
            default: nil
            }
        }
        return ActionTextClaim.found(in: texts, kind: action.kind)
    }

    /// The question of a card Claude did not write, until the user answers it (`ActionCardWriter`). It goes by who
    /// wrote this card, never by what is chosen now. A card stored before that was noted goes without the question only
    /// when its meeting says Claude looked for its actions, and asks without naming a model otherwise. A card made by
    /// hand never asks.
    static func writerQuestion(of action: StoredAction) -> ActionQuestion.Kind? {
        guard action.origin == .detected, action.flags.writerChecked != true else { return nil }
        guard let noted = action.flags.writtenBy else {
            let meeting = action.meetingWriter.flatMap(ActionCardWriter.init(mark:))
            return meeting == .claude ? nil : .modelNotRecorded
        }
        return switch ActionCardWriter(rawValue: noted) {
        case .claude: nil
        case .thisMac: .modelOnThisMac
        case .server: .modelOnServer
        case nil: .modelNotRecorded
        }
    }

    /// A question asked on every read that the row's state does not keep: the file Lintel cannot add, a text that
    /// claims one or a done action, whose task it is, an event with nobody on it, and a model other than Claude.
    private static func hasUnwrittenQuestion(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], besidesFile: Bool = false
    ) -> Bool {
        action.flags.asksForFile && !besidesFile || !claims(of: action).isEmpty || asksOwner(action)
            || asksPeople(action) || asksGuests(flags: action.flags, fields: action.fields)
            || asksDay(action) || asksTitle(action) || !askedNumbers(action).isEmpty
            || !unaddressed(action, speakers: speakers).isEmpty
            || !goneSpeakers(action, speakers: speakers).isEmpty
            || !ActionOldNames.found(in: action, speakers: speakers).isEmpty || writerQuestion(of: action) != nil
            || asksSentCheck(action) || !ActionRenamedVoices.asked(action, speakers: speakers).isEmpty
            || action.flags.asksAboutMergedPeople
    }

    /// A mail a try of which got no answer may be in the Sent folder already, and nothing keeps a mail from going
    /// twice: nothing of the card goes until the user says it is not there. A draft in the mail app sends nothing.
    private static func asksSentCheck(_ action: StoredAction) -> Bool {
        action.kind == .mail && action.connector.rawValue != "mail.draft" && hasUncheckedTry(action)
    }

    /// A Jira issue of a try with no answer may be there, and Jira's search can show it late: the connector makes no
    /// other one until the user says it is not there (`ActionExecutionContext.notThereConfirmed`). Trying again only
    /// looks, so this question does not hold the card (`hasUnwrittenQuestion`).
    private static func asksIssueCheck(_ action: StoredAction) -> Bool {
        action.kind == .task && action.connector.rawValue == "jira" && hasUncheckedTry(action)
    }

    /// A try got no answer and the user has not said since that what it was to make is not there.
    private static func hasUncheckedTry(_ action: StoredAction) -> Bool {
        action.flags.sentChecked != true
            && (action.flags.unconfirmedTry || action.state == .unknownOutcome || action.failure == .unknownOutcome
                || action.state == .failed && action.failure == nil)
    }

    /// Whom the card asks about, field by field. Those a mail or an invitation would go to and cannot, for want of an
    /// address: without the question they would drop out on the way (`NativeFields.addresses`). A chat message and a
    /// task need none, and neither does a mail that only opens as a draft on this Mac: the user addresses it in the mail
    /// app. And, whatever the card, those whose address was taken for another name than their speaker has now.
    private static func unaddressed(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> [(field: ActionFieldID, names: [String])] {
        // Calendar on this Mac adds an event without any address: an invitation is a draft the user may send.
        let needsAddress = !(action.kind == .event && action.connector.rawValue == "calendar.mac")
        let sends: [ActionFieldID] =
            switch action.kind {
            case _ where action.toolName != nil: []
            // `MailDraftConnector`, which this target does not see.
            case .mail where action.connector.rawValue != "mail.draft": [ActionCardContent.to, ActionCardContent.cc]
            case .event: [ActionCardContent.guests]
            default: []
            }
        return action.fields.compactMap { field in
            guard case .people(let people) = field.value else { return nil }
            let names = people.compactMap { person -> String? in
                let isGone = action.isEditable && isGoneSpeaker(person, of: action, speakers: speakers)
                let lost = action.isEditable && !isGone && isOfAnotherSpeaker(person, of: action, speakers: speakers)
                // The address of a gone speaker is not sent, so a mail or an invitation lacks it too.
                let isBlank = needsAddress && (person.address ?? "").allSatisfy(\.isWhitespace)
                let lacks = sends.contains(field.id) && (isGone || isBlank)
                let label = person.speakerID.flatMap { action.label(ofSpeaker: $0, in: speakers) }
                return lost || lacks ? label ?? person.name : nil
            }
            return names.isEmpty ? nil : (field.id, names)
        }
    }

    /// The people of a card whose speaker is gone (merged into another, removed), field by field: with or without an
    /// address the card asks whether they are the right ones, since an app may take the name alone. Their name stays
    /// as a hint; `named` takes the address and the dead id, so confirming the list answers it.
    private static func goneSpeakers(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> [(field: ActionFieldID, names: [String])] {
        guard action.isEditable else { return [] }
        return action.fields.compactMap { field in
            guard case .people(let people) = field.value else { return nil }
            let names = people.filter { isGoneSpeaker($0, of: action, speakers: speakers) }.map(\.name)
            return names.isEmpty ? nil : (field.id, names)
        }
    }

    /// The person names a speaker who is not there. A card that went, or may have gone, knows the speakers of its
    /// approval as well. An id that is not a speaker's (`self`, `name:…`) names no row.
    private static func isGoneSpeaker(
        _ person: ActionPerson, of action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> Bool {
        guard let id = person.speakerID, Int64(id) != nil else { return false }
        return action.label(ofSpeaker: id, in: speakers) == nil
    }

    /// What the card has of this person was taken for somebody who is not their speaker now (LIN-144): an address
    /// picked or typed for a name the speaker no longer has, or for a speaker who is gone (`isGoneSpeaker`). The same
    /// words in another case or order are the same name, and the old name brings the address back, since nothing is
    /// written.
    static func isOfAnotherSpeaker(
        _ person: ActionPerson, of action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> Bool {
        guard let id = person.speakerID, Int64(id) != nil else { return false }
        guard let label = action.label(ofSpeaker: id, in: speakers) else { return true }
        guard !(person.address ?? "").allSatisfy(\.isWhitespace) else { return false }
        return Set(ActionText.fullName(person.name)) != Set(ActionText.fullName(label))
    }

    /// Who the card is for: the guests of an event, the recipients of a mail or a message.
    private static func peopleField(of action: StoredAction) -> ActionFieldID {
        action.kind == .event ? ActionCardContent.guests : ActionCardContent.to
    }

    /// A guest or a recipient was left out and the user has not changed that field since, nor said that an event has
    /// nobody to invite.
    private static func asksPeople(_ action: StoredAction) -> Bool {
        action.flags.personUnconfirmed && action.flags.noGuests != true
            && !action.edits.values.contains { $0.id == peopleField(of: action) }
    }

    /// An event found now with nobody on it asks who it is with, until somebody is added or the user says there is
    /// nobody (LIN-124). A list the user emptied again is no such answer.
    static func asksGuests(flags: ActionFlags, fields: [StoredActionField]) -> Bool {
        flags.asksForGuests == true && flags.noGuests != true && hasEmptyGuestList(fields)
    }

    private static func hasEmptyGuestList(_ fields: [StoredActionField]) -> Bool {
        fields.contains { $0.id == ActionCardContent.guests && $0.value.isMissing }
    }

    /// No day was borne out and the user has not changed the day since, not even to none.
    private static func asksDay(_ action: StoredAction) -> Bool {
        action.flags.unconfirmedDate
            && !action.edits.values.contains { [ActionCardContent.due, ActionCardContent.when].contains($0.id) }
    }

    /// Where the words of a card's title stand. A message has no title, so it is its text.
    private static func titleField(of action: StoredAction) -> ActionFieldID {
        switch action.kind {
        case .mail: ActionCardContent.subject
        case .message: ActionCardContent.body
        default: ActionCardContent.title
        }
    }

    /// The title is the quote and the user has neither changed nor confirmed it.
    private static func asksTitle(_ action: StoredAction) -> Bool {
        action.flags.titleFromQuote == true && !action.edits.values.contains { $0.id == titleField(of: action) }
    }

    /// Where the card's longer text stands.
    private static func textField(of action: StoredAction) -> ActionFieldID {
        action.kind == .mail || action.kind == .message ? ActionCardContent.body : ActionCardContent.description
    }

    /// The numbers of the text the user has neither changed nor confirmed.
    private static func askedNumbers(_ action: StoredAction) -> [String] {
        action.edits.values.contains { $0.id == textField(of: action) } ? [] : action.flags.uncheckedNumbers ?? []
    }

    /// The words left open whose task it is and the user has not changed the person since, not even to nobody.
    private static func asksOwner(_ action: StoredAction) -> Bool {
        action.flags.ownerUnknown && !action.edits.values.contains { $0.id == ActionCardContent.assignee }
    }

    /// Everything the card asks that its fields alone do not say (`ActionItem.questions`), from the stored flags and
    /// the card as it is now, so it is the same after every read. A card past asking has none.
    private static func questions(
        _ action: StoredAction, speaker: ActionSpeaker?, people: [ActionSpeaker.Candidate],
        speakers: [MeetingsStore.SpeakerRow], keepsFile: Bool
    ) -> [ActionQuestion] {
        guard action.isEditable else { return [] }
        var questions: [ActionQuestion] = []
        if action.flags.withdrawalReported {
            // One answer for both; the words say which of the two the card asks about.
            let kind: ActionQuestion.Kind =
                action.flags.asksForCondition ? .unconfirmedCondition : .withdrawnPromise
            questions.append(ActionQuestion(kind: kind, said: said(action, speakers: speakers)))
        }
        if action.flags.asksAboutMergedPeople {
            questions.append(ActionQuestion(kind: .maybeTwoMatters, names: action.flags.mergedPeople ?? []))
        }
        if action.flags.asksForFile || keepsFile {
            questions.append(
                ActionQuestion(kind: .missingFile, names: action.flags.fileName.map { [$0] } ?? []))
        }
        if !claims(of: action).isEmpty { questions.append(ActionQuestion(kind: .textClaim)) }
        if let speaker, speaker.awaitsChoice {
            questions.append(ActionQuestion(kind: .owner, candidates: speaker.candidates))
        }
        let suggested = suggestedNames(action, speakers: speakers)
        if asksOwner(action) {
            let offered = offered(action, speakers: speakers)
            let others = people.filter { person in
                !offered.contains { $0.id == person.id || $0.name == person.name }
            }
            questions.append(
                ActionQuestion(
                    kind: .owner, field: ActionCardContent.assignee,
                    names: offered.isEmpty ? suggested : offered.map(\.name), candidates: offered + others,
                    isSuggestion: !suggested.isEmpty, suggestedCandidates: offered.count,
                    mayBeNobody: action.kind == .task && writesPeopleAsText.contains(action.connector)))
        }
        if asksGuests(flags: action.flags, fields: action.fields) {
            questions.append(
                ActionQuestion(
                    kind: .emptyGuestList, field: ActionCardContent.guests, leftOut: action.flags.leftOut ?? []))
        } else if asksPeople(action) {
            questions.append(
                ActionQuestion(
                    kind: .unconfirmedPerson, field: peopleField(of: action), names: suggested,
                    leftOut: action.flags.leftOut ?? [], isSuggestion: !suggested.isEmpty))
        }
        if asksDay(action) {
            let day = action.fields.first { [ActionCardContent.due, ActionCardContent.when].contains($0.id) }
            questions.append(
                ActionQuestion(
                    kind: .unconfirmedDate, field: day?.id, isSuggestion: action.flags.suggestedTime == true))
        }
        if asksTitle(action) {
            questions.append(ActionQuestion(kind: .titleFromQuote, field: titleField(of: action)))
        }
        let numbers = askedNumbers(action)
        if !numbers.isEmpty {
            questions.append(ActionQuestion(kind: .uncheckedNumber, field: textField(of: action), names: numbers))
        }
        questions += goneSpeakers(action, speakers: speakers).map {
            ActionQuestion(kind: .unconfirmedPerson, field: $0.field, names: $0.names)
        }
        for renamed in ActionRenamedVoices.asked(action, speakers: speakers) {
            // A list that already asks to be checked says it once, with both.
            if let index = questions.firstIndex(where: {
                $0.kind == .unconfirmedPerson && $0.field == renamed.field && $0.isSuggestion
            }) {
                questions[index].names += renamed.names.filter { !questions[index].names.contains($0) }
            } else {
                questions.append(
                    ActionQuestion(
                        kind: .unconfirmedPerson, field: renamed.field, names: renamed.names, isSuggestion: true))
            }
        }
        questions += unaddressed(action, speakers: speakers).map {
            ActionQuestion(kind: .missingAddress, field: $0.field, names: $0.names)
        }
        questions += ActionOldNames.found(in: action, speakers: speakers).map {
            ActionQuestion(kind: .outdatedName, field: $0.field, names: $0.names)
        }
        if let kind = writerQuestion(of: action) { questions.append(ActionQuestion(kind: kind)) }
        if asksSentCheck(action) { questions.append(ActionQuestion(kind: .unconfirmedSend)) }
        if asksIssueCheck(action) { questions.append(ActionQuestion(kind: .unconfirmedIssue)) }
        return questions
    }

    /// The question of two matters, with `quoteNamesSomebodyElse` and `quoteNamesNobodyElse` read from the quote and
    /// the people the card shows.
    /// Nothing else hangs on it, not the revision either, and it is `false` in any doubt: a manual card, a list of
    /// people the user changed, a person with no name.
    private static func sayingWhatTheQuoteNames(
        _ questions: [ActionQuestion], of card: ActionItem, action: StoredAction,
        speakers: [MeetingsStore.SpeakerRow], selfName: String?
    ) -> [ActionQuestion] {
        let lists = Set(action.fields.filter { $0.type == .people }.map(\.id))
        guard let index = questions.firstIndex(where: { $0.kind == .maybeTwoMatters }), let quote = card.quote?.text,
            !action.edits.values.contains(where: { lists.contains($0.id) })
        else { return questions }
        // The names as they are shown and as they were found: a voice named since has both.
        let onCard = (card.fields.map(\.value) + action.fields.map(\.value)).flatMap { value -> [String] in
            guard case .people(let people) = value else { return [] }
            return people.map(\.name)
        }
        let people = ActionQuotedPeople(
            speakers: speakers.filter { !$0.isSelf }.map(\.label), guests: [],
            written: questions[index].names + onCard,
            user: speakers.filter(\.isSelf).map(\.label) + [selfName].compactMap { $0 },
            isEnglish: ActionNames(text: quote).isEnglish)
        var questions = questions
        questions[index].quoteNamesSomebodyElse = people.namesSomebodyElse(
            quote, listed: questions[index].names, onCard: onCard)
        let recipients = card.fields.filter { $0.id.rawValue == "to" }.flatMap { field -> [String] in
            guard case .people(let people) = field.value else { return [] }
            return people.map(\.name)
        }
        questions[index].quoteNamesNobodyElse = people.namesNobodyElse(
            quote, recipients: recipients, speaker: card.speaker?.name)
        return questions
    }

    /// Whether anything of the card still waits for the user, whatever state it shows: a `failed` or
    /// `unknownOutcome` card shows how its last try ended and can ask all the same. Nothing of a card that asks is
    /// held, sent or handed over. `card`: the same action as it is drawn.
    static func asks(
        _ action: StoredAction, card: ActionItem, specs: [ActionFieldSpec], speakers: [MeetingsStore.SpeakerRow]
    ) -> Bool {
        let speakers = action.speakers(asSent: speakers)
        let isHeldByRow = action.state == .needsYou && !isAnsweredByThisIsMe(action, speaker: card.speaker)
        return isHeldByRow || action.flags.withdrawalReported || hasUnwrittenQuestion(action, speakers: speakers)
            || needsUser(fields: card.fields, speaker: card.speaker, specs: specs)
    }

    /// `changedByUser`: the card as it is right after the user's own change of it (`MeetingActionSource.change`), the
    /// only moment a stored `needsYou` may become `ready`. `asksOnRead`: `false` gives the state the row keeps, without
    /// the questions that are asked on every read and never written.
    static func item(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], context: ActionCardContext, selfName: String?,
        pluginID: PluginID, changedByUser: Bool = false, asksOnRead: Bool = true
    ) -> ActionItem {
        let speakers = action.speakers(asSent: speakers)
        let action = withoutGoneSuggestions(action, speakers: speakers)
        let fields = fields(action, speakers: speakers, specs: context.specs)
        // The row is kept from the stored role: what "To ja" asks or answers is computed at every read, not written.
        let speaker = speaker(action, speakers: speakers, selfName: selfName, asStored: !asksOnRead)
        let layout = layout(action)
        // The user's choice, whatever the preference says by now; an account the apps do not name is never replaced.
        let account = action.edits.account
        var state = state(
            action, fields: fields, speaker: speaker, context: context, changedByUser: changedByUser,
            asksOnRead: asksOnRead, speakers: speakers)
        // An app disconnected since the card was made says so on it (D16). A card that still asks keeps asking.
        // The draft of a mail with a file goes to the mail app of this Mac and needs no connected account.
        if state == .ready, !context.isDraftOnlyForFile(action) {
            switch context.connection {
            case .notConnected, .needsUpdate: state = .notConnected
            case .expired: state = .signInExpired
            case .connected, nil: if account != nil, context.accounts.isEmpty { state = .notConnected }
            }
        }
        let questions = questions(
            action, speaker: speaker, people: people(action, speakers: speakers, selfName: selfName),
            speakers: speakers, keepsFile: context.isDraftOnlyForFile(action))
        let revision = revision(
            action, fields: fields, speaker: speaker, account: account, connected: context.account?.address,
            questions: questions, leftOut: userPlaces(action, speakers: speakers))
        let key = ActionKey(pluginID: pluginID, id: action.uuid)
        let noteKey = NoteKey(pluginID: pluginID, id: action.meetingUUID)
        // The app's own sentence. On the user's own task it says that the person on the card is not written in.
        let sentNote = userPlaces(action, speakers: speakers).isEmpty ? context.sentNote : context.ownTaskNote
        let viaLine = sentNote ?? verbatim(context.appName ?? action.connector.rawValue)
        var card: ActionItem
        if action.origin == .detected, let speaker, let quote = action.quote {
            card = ActionItem(
                key: key, noteKey: noteKey, kind: action.kind, connectorID: action.connector, title: action.title,
                quote: ActionQuote(
                    text: quote, startMs: action.quoteStartMs, segmentRef: action.quoteSegmentID.map(String.init)),
                speaker: speaker, fields: fields,
                layout: layout, viaLine: viaLine, accountChoices: context.accounts, chosenAccountID: account,
                revision: revision, state: state, isEdited: action.isEdited, taskRef: action.taskRef,
                createdAt: action.createdAt)
        } else {
            card = .manual(
                key: key, noteKey: noteKey, kind: action.kind, connectorID: action.connector, title: action.title,
                fields: fields, layout: layout, viaLine: viaLine, accountChoices: context.accounts,
                chosenAccountID: account, revision: revision, state: state, isEdited: action.isEdited,
                createdAt: action.createdAt)
        }
        if showsSpokenDay, card.origin == .detected, action.kind == .mail, let day = action.flags.spokenDay {
            card.spokenDay = .day(year: day.year, month: day.month, day: day.day)
        }
        card.unconfirmedEarlierTry = action.flags.unconfirmedTry || action.failure == .unknownOutcome
        card.questions = sayingWhatTheQuoteNames(
            questions, of: card, action: action, speakers: speakers, selfName: selfName)
        // A card past asking looks as it did before the question: the answer is shown only where it can be taken back.
        card.hasNoGuestsAnswer =
            action.isEditable && action.flags.noGuests == true && hasEmptyGuestList(action.fields)
        // A finished card says names are in the description only when its event was made with them.
        if action.state != .done || action.receipt?.guestsNamed == true {
            card.guestsInDescription = ActionGuestNames.inDescription(
                kind: action.kind, connector: action.connector, fields: fields)
        }
        card.canUndo = canUndo(action, context: context)
        card.needsSystemSettings = state == .notConnected && context.needsSystemSettings
        card.appLink = context.appURL.map { appLink($0, kind: action.kind, app: context.appName ?? "") }
        return card
    }

    /// `ready` or `needsYou` when the row says the other one of the two; `nil` for every other state.
    static func newReadiness(of action: StoredAction, shown state: ActionState) -> ActionReadiness? {
        switch (action.state, state) {
        case (.ready, .needsYou): .needsYou
        // An app that is not connected covers `ready`: the card itself lacks nothing.
        case (.needsYou, .ready), (.needsYou, .notConnected), (.needsYou, .signInExpired): .ready
        default: nil
        }
    }

    // MARK: The user on their own task

    /// The apps that write whom a task is for as words in the issue's description (`LinearConnector`,
    /// `JiraConnector`), where "me" says nothing to a team.
    static let writesPeopleAsText: Set<ConnectorID> = [
        ConnectorID(rawValue: "linear"), ConnectorID(rawValue: "jira"),
    ]

    /// The places, among the people of such a card's assignee field, that are the user: by the speaker mark or by the
    /// picker's own "me", never by a name. The issue is made by the user's account, so nothing about them is written
    /// into it (LIN-126). A card that went is read by the mark of its approval.
    static func userPlaces(_ action: StoredAction, speakers: [MeetingsStore.SpeakerRow]) -> IndexSet {
        guard action.kind == .task, writesPeopleAsText.contains(action.connector),
            let field = action.fields.first(where: { $0.id == ActionCardContent.assignee }),
            case .people(let people) = field.value
        else { return [] }
        // The mark of the approval as it was kept, not looked up among the speakers: that speaker may have been
        // joined to another one since.
        let marked: Int64? =
            if action.keepsSentNames, let sent = action.flags.sent { sent.me } else {
                speakers.first(where: \.isSelf)?.id
            }
        let mine = marked.map { String($0) }
        return IndexSet(
            people.indices.filter { place in
                guard let speaker = people[place].speakerID else { return false }
                return speaker == mine || speaker == ActionGuard.userCandidateID
            })
    }

    /// What the person field says is sent, where the user is on it: nothing of it, or everybody but them. `nil` keeps
    /// the app's own words.
    private static func personLabel(_ value: ActionValue, leftOut: IndexSet) -> ActionFieldLabel? {
        guard case .people(let people) = value, !leftOut.isEmpty else { return nil }
        return .localized(
            leftOut.count == people.count
                ? LocalizedStringResource("actions.field.person", defaultValue: "Person")
                : LocalizedStringResource(
                    "actions.field.personWithoutYou", defaultValue: "Person (in the description, without you)"))
    }

    // MARK: Fields

    private static func fields(_ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], specs: [ActionFieldSpec])
        -> [ActionField]
    {
        let mine = userPlaces(action, speakers: speakers)
        return appFields(action, specs: specs)
            + action.fields.map { field in
                let spec = specs.first(where: { $0.id == field.id })
                let current = named(field.value, of: action, speakers: speakers)
                let value = shown(current, of: field, spec: spec)
                let isKnown = field.isKnown
                guard let spec else {
                    return ActionField(
                        id: field.id, label: .verbatim(field.id.rawValue), type: field.type, value: value,
                        isRequired: isMailText(field.id, of: action), isEditable: isKnown,
                        isSuggested: isSuggested(field.id, of: action))
                }
                let own = field.id == ActionCardContent.assignee ? personLabel(field.value, leftOut: mine) : nil
                return ActionField(
                    id: field.id, label: own ?? spec.label, type: spec.type, value: value,
                    isRequired: spec.isRequired || isMailText(field.id, of: action),
                    isEditable: spec.isEditable && spec.type.isKnown && isKnown, isVendorAI: spec.isVendorAI,
                    hint: spec.hint, constraints: spec.constraints, isSuggested: isSuggested(field.id, of: action))
            }
    }

    /// The subject and the text of a detected mail: no app requires them, and Lintel does, so a card never stands
    /// ready with one of them empty. A manual mail is the user's own words and may be sent as it is.
    private static func isMailText(_ id: ActionFieldID, of action: StoredAction) -> Bool {
        action.origin == .detected && action.kind == .mail
            && [ActionCardContent.subject, ActionCardContent.body].contains(id)
    }

    /// What the app fills in by itself and cannot do without (a tracker's team): a required field with a value of its
    /// own that the card has no field for. It is shown, read-only, so the click is made on what will be sent, and it is
    /// part of the revision, so a click made before the value changed sends nothing. While none is picked it is shown
    /// empty with the app's `hint`, which says where to pick it. A finished card keeps none: the app's value of today
    /// may not be the one that was sent.
    private static func appFields(_ action: StoredAction, specs: [ActionFieldSpec]) -> [ActionField] {
        guard action.state != .done else { return [] }
        return specs.compactMap { spec in
            guard spec.isRequired, spec.type.isKnown, !spec.defaultValue.isMissing || isUnpicked(spec, of: action),
                !action.fields.contains(where: { $0.id == spec.id })
            else { return nil }
            return ActionField(
                id: spec.id, label: spec.label, type: spec.type, value: spec.defaultValue, isRequired: true,
                isEditable: false, isVendorAI: spec.isVendorAI, hint: spec.hint, constraints: spec.constraints)
        }
    }

    /// The app's fields the row of a card may answer for: all but a pick made outside the card, which is asked on every
    /// read and never written into the row, so that once it is made the card is what its own fields make it.
    static func rowSpecs(_ specs: [ActionFieldSpec], of action: StoredAction) -> [ActionFieldSpec] {
        specs.filter { !isUnpicked($0, of: action) }
    }

    /// A target the app takes from its own settings (a tracker's project or team) while none is picked there. The card
    /// cannot answer it, so the app's `hint` says where to.
    private static func isUnpicked(_ spec: ActionFieldSpec, of action: StoredAction) -> Bool {
        spec.isRequired && spec.type == .choice && spec.defaultValue.isMissing && spec.hint != nil
            && !action.fields.contains { $0.id == spec.id }
    }

    /// The day, the length or the person Lintel suggested, until the user changes that field.
    private static func isSuggested(_ id: ActionFieldID, of action: StoredAction) -> Bool {
        let isLintels =
            action.flags.suggestedDate && [ActionCardContent.due, ActionCardContent.when].contains(id)
            || action.flags.suggestedLength && id == ActionCardContent.when
            || id == suggestionField(of: action) && !suggestedPlaces(action).isEmpty
        return isLintels && !action.edits.values.contains { $0.id == id }
    }

    /// Where the people Lintel only suggests stand.
    private static func suggestionField(of action: StoredAction) -> ActionFieldID {
        action.kind == .task ? ActionCardContent.assignee : peopleField(of: action)
    }

    /// The places of those people in their field, while the user has not changed it.
    private static func suggestedPlaces(_ action: StoredAction) -> IndexSet {
        let id = suggestionField(of: action)
        guard let names = action.flags.suggestedPeople, !action.edits.values.contains(where: { $0.id == id }),
            case .people(let people)? = action.proposed.first(where: { $0.id == id })?.value
        else { return [] }
        return IndexSet(people.indices.filter { names.contains(people[$0].name) })
    }

    /// Their names as the card shows them now.
    private static func suggestedNames(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> [String] {
        let id = suggestionField(of: action)
        guard let field = action.proposed.first(where: { $0.id == id }),
            case .people(let people) = named(field.value, of: action, speakers: speakers)
        else { return [] }
        return suggestedPlaces(action).map { people[$0].name }
    }

    /// A suggestion of a speaker who is gone (merged into another, removed) is offered no more: the card asks as it did
    /// before there were suggestions.
    static func withoutGoneSuggestions(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> StoredAction {
        let places = suggestedPlaces(action)
        let id = suggestionField(of: action)
        guard !places.isEmpty, action.isEditable,
            let index = action.proposed.firstIndex(where: { $0.id == id }),
            case .people(let people) = action.proposed[index].value
        else { return action }
        let kept = people.indices.filter { place in
            !places.contains(place) || !isGoneSpeaker(people[place], of: action, speakers: speakers)
        }
        guard kept.count < people.count else { return action }
        var action = action
        action.proposed[index].value = kept.isEmpty ? .empty : .people(kept.map { people[$0] })
        return action
    }

    /// A field this build does not know, by the type it was stored with, by the app's type or by its value, is reported
    /// as `unsupported` (the contract of `ActionValue`), never as the value it seems to carry: it is not shown, not sent
    /// and counts as missing. Its JSON stays as it was.
    private static func shown(_ value: ActionValue, of field: StoredActionField, spec: ActionFieldSpec?) -> ActionValue
    {
        if case .unsupported = value { return value }
        if !field.type.isKnown { return .unsupported(reason: field.type.rawValue) }
        if let spec, !spec.type.isKnown { return .unsupported(reason: spec.type.rawValue) }
        return value
    }

    /// A person who is a speaker of the meeting has that speaker's name as it is now. Without the speaker row the name
    /// in the field stays, and the reference that names nobody goes. On a card that can still be approved an address
    /// taken for somebody else goes as well (`isOfAnotherSpeaker`); a card past that keeps what it went with.
    static func named(
        _ value: ActionValue, of action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> ActionValue {
        guard case .people(let people) = value else { return value }
        return .people(
            people.map { person in
                guard let id = person.speakerID else { return person }
                var person = person
                if action.isEditable, isOfAnotherSpeaker(person, of: action, speakers: speakers) {
                    person.address = nil
                }
                if let label = action.label(ofSpeaker: id, in: speakers) {
                    person.name = label
                } else {
                    person.speakerID = nil
                }
                return person
            })
    }

    // MARK: Speaker

    private static func speaker(
        _ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], selfName: String?, asStored: Bool
    ) -> ActionSpeaker? {
        // A detected row without a readable role is from a newer build: ask, rather than take it for the user's words.
        guard let name = action.shownSpeakerName else { return nil }
        let role = asStored ? action.speakerRole ?? .unsure : roleNow(of: action, speakers: speakers)
        guard role == .unsure else { return ActionSpeaker(name: name, role: role) }
        let all = speakers.map {
            ActionGuard.Speaker(id: String($0.id), label: $0.label, isSelf: $0.isSelf, channel: $0.channel)
        }
        // The one who said it comes first, as when the guard asked: with three named speakers on a track it must not
        // be left out of the two the question offers. An unsure card stores no speaker id (`ActionsPipeline.record`),
        // so the speaker of the quoted segment stands in; without the segment or its speaker it is as before.
        let preferred = action.speakerID ?? action.quoteSpeakerID
        let candidates = ActionGuard.owners(
            among: all, channel: speakers.first { $0.id == preferred }?.channel ?? action.quoteChannel,
            userName: selfName, first: all.first { $0.id == preferred.map(String.init) },
            keeping: action.chosenOwner)
        // "self" was the answer before a speaker was marked as the user.
        let user = candidates.first(where: \.isSelf)?.id
        let answer = action.chosenOwner == ActionGuard.userCandidateID ? user : action.chosenOwner
        return ActionSpeaker(
            name: name, role: role, candidates: candidates,
            // An answer that names nobody who can be chosen now (the speaker is gone) is no answer.
            chosenCandidateID: candidates.contains { $0.id == answer } ? answer : nil,
            isAsked: !asksWhoseTicket(action))
    }

    /// A ticket that asked whose it is when it was found, answered since or not, asks nothing about who said the words:
    /// only its person goes into the issue (LIN-54).
    private static func asksWhoseTicket(_ action: StoredAction) -> Bool {
        action.kind == .task && writesPeopleAsText.contains(action.connector) && action.flags.ownerUnknown
    }

    /// The second quote of a card that asks whether its promise holds, under the speaker's name as it is now.
    private static func said(_ action: StoredAction, speakers: [MeetingsStore.SpeakerRow]) -> ActionSaid? {
        guard let said = action.flags.said else { return nil }
        let row = said.speakerID.flatMap { id in speakers.first { $0.id == id } }
        return ActionSaid(
            speaker: row?.label, isSelf: row?.isSelf ?? false,
            quote: ActionQuote(text: said.words, startMs: said.startMs))
    }

    /// The stored role as "To ja" has answered it since (LIN-144): read from who is marked as the user, never written,
    /// so undoing it gives back exactly what was. A promise of the user's that turns out to be somebody else's is asked
    /// about again (`unsure`): it may be a mail or an event, which nobody else's words make a card of. Otherwise the
    /// user's own answer on the card wins, and a card approved before its speakers were kept shows what was stored.
    private static func roleNow(
        of action: StoredAction, speakers: [MeetingsStore.SpeakerRow]
    ) -> ActionSpeaker.Role {
        let stored = action.speakerRole ?? .unsure
        guard action.speakerRole != nil, action.isEditable || action.flags.sent != nil,
            let mine = speakers.first(where: \.isSelf)?.id
        else { return stored }
        if stored == .`self`, let said = action.speakerID, said != mine { return .unsure }
        guard action.chosenOwner == nil, stored != .unsure || action.flags.askedOnlyWho == true else { return stored }
        return (action.speakerID ?? action.quoteSpeakerID) == mine ? .`self` : stored
    }

    /// The row says `needsYou` only because nobody could say whose words these were, and "To ja" has said it.
    private static func isAnsweredByThisIsMe(_ action: StoredAction, speaker: ActionSpeaker?) -> Bool {
        action.flags.askedOnlyWho == true && action.speakerRole == .unsure && speaker?.role == .`self`
    }

    /// Whom a card that asks whose task it is offers, with the speakers as they are called now
    /// (`ActionGuard.people`).
    private static func people(_ action: StoredAction, speakers: [MeetingsStore.SpeakerRow], selfName: String?)
        -> [ActionSpeaker.Candidate]
    {
        let all = speakers.map {
            ActionGuard.Speaker(id: String($0.id), label: $0.label, isSelf: $0.isSelf, channel: $0.channel)
        }
        let said = (action.speakerID ?? action.quoteSpeakerID).map(String.init)
        return ActionGuard.people(
            among: all, userName: selfName, first: all.first { $0.id == said }, quote: action.quote ?? "",
            suggested: action.flags.suggestedOwnerID)
    }

    /// Whom the card offers under its question about the person, as they are called now (LIN-54). A voice that is gone
    /// takes the whole offer with it: one of two is never left alone.
    private static func offered(_ action: StoredAction, speakers: [MeetingsStore.SpeakerRow])
        -> [ActionSpeaker.Candidate]
    {
        var found: [ActionSpeaker.Candidate] = []
        /// Which of them were offered as a voice; the others as a name.
        var voices: [String] = []
        for person in action.flags.offeredPeople ?? [] {
            if let id = person.speakerID { voices.append(id) }
            let meant = speakers.filter { row in
                if let id = person.speakerID { return String(row.id) == id }
                return ActionText.fullName(row.label) == ActionText.fullName(person.name)
            }
            if meant.count == 1, let row = meant.first {
                let name = ActionGuard.displayName(row.label)
                let unnamed = person.speakerID == nil || row.isSelf ? nil : MeetingsStore.voiceNumber(row.label)
                found.append(
                    ActionSpeaker.Candidate(
                        id: String(row.id), name: name, isSelf: row.isSelf, unnamedVoice: unnamed))
            } else if person.speakerID == nil {
                // As `ActionGuard.people` names somebody who is no one speaker.
                found.append(ActionSpeaker.Candidate(id: "name:\(person.name)", name: person.name))
            } else {
                return []
            }
        }
        // A name the voice beside it is called by now is that person: suggested once, as the voice.
        let called = Set(found.filter { voices.contains($0.id) }.map { ActionText.fullName($0.name) })
        var once: [ActionSpeaker.Candidate] = []
        for person in found where !once.contains(where: { $0.id == person.id }) {
            if voices.contains(person.id) || !called.contains(ActionText.fullName(person.name)) { once.append(person) }
        }
        // Of two offered people nobody knows which one took the task.
        if once.count > 1 { for index in once.indices { once[index].unnamedVoice = nil } }
        return once
    }

    /// Whether Undo of a finished card could remove something: the app named what it made (only one that can remove it
    /// does), it is connected, and with the account that made it (`ActionConnectors.revert` refuses another). Never a
    /// mail, and a draft has no id.
    private static func canUndo(_ action: StoredAction, context: ActionCardContext) -> Bool {
        // `calendar.mac` removes nothing, and a receipt stored before it stopped naming its events still has an id.
        guard action.state == .done, action.kind != .mail, action.connector.rawValue != "calendar.mac",
            let receipt = action.receipt, receipt.revertibleID != nil,
            context.connection == nil || context.connection == .connected
        else { return false }
        return receipt.account == nil || receipt.account == context.account?.address
    }

    // MARK: State

    private static func state(
        _ action: StoredAction, fields: [ActionField], speaker: ActionSpeaker?, context: ActionCardContext,
        changedByUser: Bool, asksOnRead: Bool, speakers: [MeetingsStore.SpeakerRow]
    ) -> ActionState {
        let specs = asksOnRead ? context.specs : rowSpecs(context.specs, of: action)
        switch action.state {
        case .ready, .needsYou:
            // The flag decides, not the row: a card stored as `ready` with it asks, and so does one the user has
            // changed, until `answerReportedWithdrawal` has cleared it (`MeetingActionSource.change`).
            if action.flags.withdrawalReported { return .needsYou }
            if asksOnRead,
                hasUnwrittenQuestion(action, speakers: speakers, besidesFile: context.isDraftOnlyForFile(action))
            {
                return .needsYou
            }
            if needsUser(fields: fields, speaker: speaker, specs: specs) { return .needsYou }
            // The detection may have asked about something no field shows (a person or a day it could not read,
            // see `ActionCardContent`): reading the card again does not answer that, only the user's own change of it does. And
            // without the app's fields nobody can say that nothing is missing any more.
            let isAnswered = changedByUser || isAnsweredByThisIsMe(action, speaker: speaker)
            return action.state == .needsYou && (!isAnswered || context.specs.isEmpty) ? .needsYou : .ready
        case .holding: return .holding(until: action.holdUntil ?? action.decidedAt ?? action.createdAt)
        case .running: return .running
        case .done: return .done(summary(of: action, appName: context.appName))
        case .dismissed: return .dismissed
        case .unknownOutcome: return .unknownOutcome
        case .failed:
            switch action.failure {
            case .notConnected, .signInExpired:
                // The next connection answers it: the card is then what its fields make it, and where the app stands
                // now is said as for any card (`item`). Without that answer the stored failure stays.
                if context.connection != nil {
                    if asksOnRead, hasUnwrittenQuestion(action, speakers: speakers) { return .needsYou }
                    return needsUser(fields: fields, speaker: speaker, specs: specs) ? .needsYou : .ready
                }
                return action.failure == .notConnected ? .notConnected : .signInExpired
            // A code of a newer build: it may stand for a call that went through.
            case .unknownOutcome, nil: return .unknownOutcome
            case .some(let failure): return .failed(failure)
            }
        }
    }

    /// Whether the card as it is drawn still asks for something its fields show.
    static func needsUser(fields: [ActionField], speaker: ActionSpeaker?, specs: [ActionFieldSpec]) -> Bool {
        if let speaker, speaker.awaitsChoice { return true }
        // Also in a field that may stay empty, and without the app's fields: what was said of the time must not be left
        // out without a word.
        if fields.contains(where: \.isUnfinishedTime) { return true }
        // The subject and the text of a mail too: Lintel requires them and the app does not (`isMailText`). Only those: a
        // target nobody picked stands empty on the card, is asked by its spec and is never written into the row
        // (`rowSpecs`).
        let mailText = [ActionCardContent.subject, ActionCardContent.body]
        if fields.contains(where: { mailText.contains($0.id) && $0.isRequired && $0.value.isMissing }) { return true }
        return specs.contains { spec in
            spec.isRequired && fields.first { $0.id == spec.id }?.value.isMissing ?? true
        }
    }

    /// The result line of a finished card. An app's own id is shown only where it is a name the user knows.
    private static func summary(of action: StoredAction, appName: String?) -> ActionReceiptSummary {
        let receipt = action.receipt
        let app = appName ?? action.connector.rawValue
        let isUninvited = receipt?.invitationMissing == true
        let line: LocalizedStringResource =
            if isUninvited {
                LocalizedStringResource(
                    "actions.done.invitationMissing",
                    defaultValue: "Added to Calendar, but the invitation draft didn’t open",
                    comment: "Actions: the result line of an event that was added while its invitation draft was not")
            } else if receipt?.openedAsDraft == true || action.connector.rawValue == "mail.draft" {
                LocalizedStringResource(
                    "actions.done.draft", defaultValue: "Opened as a draft",
                    comment: "Actions: the result line of an email handed to the mail app")
            } else if action.connector.rawValue == "calendar.mac" {
                LocalizedStringResource(
                    "actions.done.calendarMac", defaultValue: "Added to your default calendar",
                    comment: "Actions: the result line of an event added to the calendar of this Mac")
            } else if action.kind == .mail {
                LocalizedStringResource(
                    "actions.done.mail", defaultValue: "Sent through \(app)",
                    comment: "Actions: the result line of an email sent from a connected account; %@ is the app's name")
            } else if action.kind == .event {
                LocalizedStringResource(
                    "actions.done.event", defaultValue: "Added to \(app)",
                    comment: "Actions: the result line of an event; %@ is the calendar app's name")
            } else {
                verbatim(receipt?.remoteID ?? "")
            }
        let link = receipt?.link.map { appLink($0, kind: action.kind, app: app) }
        let draftButton = LocalizedStringResource(
            "actions.done.openDraft", defaultValue: "Open Draft",
            comment: "Actions: the button that opens the invitation draft that did not open")
        let earlier = LocalizedStringResource(
            "actions.done.earlierContent",
            defaultValue: "An earlier try had already made this in \(app), so your later changes may not be there.",
            comment: "Actions: the finished card took what an earlier try made; %@ is the app's name")
        return ActionReceiptSummary(
            line: line, completedAt: action.doneAt ?? action.createdAt, link: link,
            draftButton: isUninvited ? draftButton : nil, note: receipt?.earlierContent == true ? earlier : nil)
    }

    /// `ActionItem.notice` of a card whose account is another one than before.
    static let accountChanged = LocalizedStringResource(
        "actions.card.accountChanged", defaultValue: "The account changed. Check the card and approve it again.",
        comment: "Actions: a card whose account changed since it was shown or approved")

    private static func appLink(_ url: URL, kind: ActionKind, app: String) -> ActionLink {
        ActionLink(
            title: kind == .event
                ? LocalizedStringResource(
                    "actions.done.openCalendar", defaultValue: "Open in Calendar",
                    comment: "Actions: the link of a finished event")
                : LocalizedStringResource(
                    "actions.done.openApp", defaultValue: "Open in \(app)",
                    comment: "Actions: the link of a finished action; %@ is the app's name"),
            url: url)
    }

    private static func layout(_ action: StoredAction) -> ActionCardLayout {
        guard let tool = action.toolName else { return .native(action.kind) }
        return .dynamic(toolTitle: tool, replacesNative: action.flags.fallbackLayout)
    }

    /// A text that is data (an app's name, its id of a result), not one of Lintel's own sentences.
    private static func verbatim(_ text: String) -> LocalizedStringResource { "\(text)" }

    // MARK: Revision

    /// Everything the card shows and sends, and what a webhook also gets (`ActionItem.revision`). The names are the
    /// shown ones, so a speaker rename makes another revision.
    private struct RevisionContent: Encodable {
        var kind: ActionKind
        var connector: ConnectorID
        var tool: String?
        var schema: String?
        var fallbackLayout: Bool
        var title: String
        var fields: [StoredActionField]
        var speaker: String?
        var role: String?
        var owner: String?
        var ownerName: String?
        var account: String?
        /// The account of the card's app. Absent for an app without one.
        var connected: String?
        var quote: String?
        var meetingTitle: String?
        var meetingStart: Double
        /// What the last call left on the card. Both are absent until one starts, so a click made before a try that
        /// failed cannot send a second time.
        var failure: String?
        var startedAt: Double?
        /// Each question as the card shows it. Absent when it asks none.
        var questions: [[String]]?
        /// `userPlaces`: who is on the card and is not sent. Absent when nobody is, so that "To ja" between the card
        /// and the click sends nothing.
        var leftOut: [Int]?
    }

    private static func revision(
        _ action: StoredAction, fields: [ActionField], speaker: ActionSpeaker?, account: String?, connected: String?,
        questions: [ActionQuestion], leftOut: IndexSet
    ) -> String {
        let asked = questions.map { question in
            [question.kind.rawValue, question.field?.rawValue ?? ""] + question.names
                + question.candidates.flatMap { [$0.id, $0.name] }
                + (question.said.map { [$0.speaker ?? "", $0.isSelf ? "self" : "", $0.quote.text] } ?? [])
                + question.leftOut + (question.isSuggestion ? ["suggestion"] : [])
        }
        let content = RevisionContent(
            kind: action.kind, connector: action.connector, tool: action.toolName, schema: action.schemaFingerprint,
            fallbackLayout: action.flags.fallbackLayout, title: action.title,
            fields: fields.map { StoredActionField(id: $0.id, type: $0.type, value: $0.value) },
            speaker: speaker?.name, role: speaker?.role.rawValue, owner: speaker?.chosenCandidateID,
            ownerName: speaker?.candidates.first { $0.id == speaker?.chosenCandidateID }?.name, account: account,
            connected: connected, quote: action.quote, meetingTitle: action.meetingTitle,
            meetingStart: action.meetingStartedAt.timeIntervalSince1970,
            failure: action.failure?.storedCode, startedAt: action.startedAt?.timeIntervalSince1970,
            questions: asked.isEmpty ? nil : asked, leftOut: leftOut.isEmpty ? nil : Array(leftOut))
        // Only a value JSON has no number for fails here (a date that is not finite). Such a card gets a revision no
        // click can repeat, so it is never approved.
        guard let json = try? ActionJSON.encode(content) else { return UUID().uuidString }
        return SHA256.hash(data: Data(json.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension StoredAction {
    /// From the approval on, what was approved stays (`MeetingsStore.editActionField` checks it again).
    var isEditable: Bool {
        switch state {
        case .ready, .needsYou, .failed, .unknownOutcome: true
        case .holding, .running, .done, .dismissed: false
        }
    }
}

extension ActionValue {
    /// Nothing a required field could be sent with.
    var isMissing: Bool {
        switch self {
        case .empty, .unsupported: true
        case .text(let text), .longText(let text): text.allSatisfy(\.isWhitespace)
        case .people(let people): people.isEmpty
        case .choices(let choices): choices.isEmpty
        case .textList(let list): list.isEmpty
        case .date, .timeRange, .choice, .number, .toggle: false
        }
    }
}

extension ActionField {
    /// A time of which less was said than the app takes: a day or a start where it needs a start and an end, a day
    /// where it needs an hour. The card shows what is known, and it counts as missing.
    var isUnfinishedTime: Bool {
        switch (type, value) {
        case (.timeRange, .date), (.dateTime, .date(.day)): true
        default: false
        }
    }

    /// Whether the editor of this field can produce `value`: its own type within its limits, or nothing.
    func accepts(_ value: ActionValue) -> Bool {
        func fits(_ text: String) -> Bool { constraints.maxLength.map { text.count <= $0 } ?? true }
        func fits(count: Int) -> Bool { constraints.maxItems.map { count <= $0 } ?? true }
        return switch (type, value) {
        case (.unsupported, _): false
        case (_, .empty): true
        case (.text, .text(let text)), (.longText, .longText(let text)): fits(text)
        case (.people, .people(let people)): fits(count: people.count)
        case (.date, .date(.day)), (.dateTime, .date(.dateTime)), (.choice, .choice), (.toggle, .toggle): true
        case (.timeRange, .timeRange(let range)): range.start <= range.end
        case (.choices, .choices(let choices)): fits(count: choices.count)
        case (.number, .number(let number)): constraints.allows(number)
        case (.textList, .textList(let list)): fits(count: list.count)
        default: false
        }
    }
}
