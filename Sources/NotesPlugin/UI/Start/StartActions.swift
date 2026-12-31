import Foundation
import LintelKit

/// The actions that wait, as Start reads and opens them (spec `2026-12-23-start-screen`, "The screen", 1 and 3).
/// Start reads and opens. The one thing it hands over is the draft of a mail that `opensDraft` names, through
/// `ActionSource.openAsDraft`: it never approves, dismisses or edits an action.
enum StartActions {
    /// How many the list shows while no meeting filters it.
    static let shownCount = 3
    static let pageSize = 20

    /// Whether `item` waits for the user: what `ActionSource.waitingCount()` counts, never a card the user made.
    static func waits(_ item: ActionItem) -> Bool {
        guard item.origin != .manual else { return false }
        return switch item.state {
        case .ready, .needsYou, .failed, .unknownOutcome, .notConnected, .signInExpired: true
        case .holding, .running, .done, .dismissed: false
        }
    }

    /// What the column of waiting actions has.
    struct Waiting: Equatable, Sendable {
        var items: [ActionItem] = []
        /// The sum of every source's `waitingCount()`.
        var count = 0
        /// Every source looks for actions in new meetings: only then does "nothing waits" mean all is reviewed.
        var looks = true
        /// Some source looks for actions: only then is there a list of all of them to open.
        var hasInbox = false

        var total: Int { max(count, items.count) }
        var isAllReviewed: Bool { looks && total == 0 }
    }

    /// The first `shownCount` waiting actions. The inbox also holds finished and dismissed cards, so a source is read
    /// page by page until enough wait or it ends. `failed` when an inbox did not answer: then nothing here says that
    /// nothing waits.
    static func read(_ sources: [any ActionSource], pageSize: Int) async -> (waiting: Waiting, failed: Bool) {
        var waiting = Waiting()
        var failed = false
        for source in sources {
            waiting.looks = waiting.looks && source.looksForActions
            waiting.hasInbox = waiting.hasInbox || source.looksForActions
            waiting.count += await source.waitingCount()
            do {
                waiting.items += try await firstWaiting(of: source, pageSize: pageSize)
            } catch {
                failed = true
            }
        }
        waiting.items = Array(waiting.items.prefix(shownCount))
        return (waiting, failed)
    }

    private static func firstWaiting(of source: any ActionSource, pageSize: Int) async throws -> [ActionItem] {
        var found: [ActionItem] = []
        var seen: Set<ActionKey> = []
        var cursor: ActionKey?
        repeat {
            let page = try await source.inbox(after: cursor, limit: pageSize)
            // A page that brings nothing new ends the reading, also from a source that ignores the cursor.
            let new = page.filter { seen.insert($0.key).inserted }
            guard let last = new.last else { break }
            found += new.filter(waits)
            cursor = last.key
        } while found.count < shownCount && !Task.isCancelled
        return Array(found.prefix(shownCount))
    }

    /// What waits from one meeting, in card order. A source that does not answer gives nothing here; the column, which
    /// reads the inbox, is where Start says that actions could not be read.
    static func waiting(from note: NoteKey, in sources: [any ActionSource]) async -> [ActionItem] {
        guard let source = sources.first(where: { $0.pluginID == note.pluginID }) else { return [] }
        return ((try? await source.actions(for: note)) ?? []).filter(waits)
    }

    /// What a card of Start has besides the press that opens it.
    enum Way: Equatable, Sendable {
        /// "Review…", which opens the full card.
        case review
        /// "Open as Draft"; off while a draft is being opened.
        case draft(isEnabled: Bool)
        /// "Review…", and the sentence that the draft did not open: Start does not try again.
        case draftFailed
        /// The draft opened. The card stays in its place for a while, with no button.
        case opened
    }

    /// Whether Start offers "Open as Draft" on `item`, its one click that hands something over (spec S4). Only a mail
    /// that can only be a draft, and only where the card says everything the click does:
    /// - it is ready and asks nothing: a question, a missing file too, is answered on the full card;
    /// - no account could send it (`accountChoices`). Not `ActionCardPresentation.isDraftOnly`: Start gives a card
    ///   no account, so that would always be true;
    /// - no earlier try of it may have gone through (`unconfirmedEarlierTry`): only the full card warns of that;
    /// - somebody is in "To", everybody there with a name: the card says who by name. An address is not needed: the
    ///   draft leaves a person without one out (`ActionDraft.addresses`), and the card says who above the button
    ///   (`StartModel.addressNote`);
    /// - nobody is in "Cc", with an address or not: a card of Start shows "To" only;
    /// - it is Lintel's own mail card, whose fields are the ones a draft takes;
    /// - nothing is hidden (⌘⇧H): with the content hidden nobody sees what would open.
    static func opensDraft(_ item: ActionItem, hidesContent: Bool) -> Bool {
        guard !hidesContent, item.kind == .mail, item.layout == .native(.mail), item.state == .ready,
            item.questions.isEmpty, item.accountChoices.isEmpty, !item.unconfirmedEarlierTry
        else { return false }
        /// `nil` for a value a draft would not take as people.
        func people(_ field: String) -> [ActionPerson]? {
            switch item.fields.first(where: { $0.id.rawValue == field })?.value {
            case .people(let people): people
            case .empty, nil: []
            default: nil
            }
        }
        guard let to = people("to"), let cc = people("cc"), !to.isEmpty, cc.isEmpty else { return false }
        return to.allSatisfy { !$0.name.allSatisfy(\.isWhitespace) }
    }

    /// A card of Start whose draft was asked for: it is shown where it stood, whatever the source lists meanwhile.
    struct HeldDraft: Equatable, Sendable {
        /// As it was drawn at the click; in the state the source answered once the draft opened.
        var item: ActionItem
        /// Its place among the listed cards.
        var index: Int
        /// The meeting the column was filtered to: the card is shown there and nowhere else.
        let filter: NoteKey?
        /// When the click was: a new day forgets the card.
        let day: Date
        /// Start was left while the draft was being opened: the card is not kept.
        var isLeft = false
    }

    /// `cards` of the column filtered to `filter`, with each held card in its place.
    static func listed(_ cards: [ActionItem], holding held: [HeldDraft], filter: NoteKey?) -> [ActionItem] {
        var listed = cards
        for draft in held where draft.filter == filter {
            listed.removeAll { $0.key == draft.item.key }
            listed.insert(draft.item, at: min(draft.index, listed.count))
        }
        return filter == nil ? Array(listed.prefix(shownCount)) : listed
    }

    /// A click on a card: its action, or, while no section takes that route, the note it came from.
    @MainActor
    static func open(
        _ item: ActionItem, route: @MainActor (WorkspaceRoute) -> Bool, note: @MainActor (NoteKey) -> Bool
    ) {
        if !route(.showActions(item.key)) { _ = note(item.noteKey) }
    }
}
