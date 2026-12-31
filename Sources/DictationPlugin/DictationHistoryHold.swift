import Foundation

/// The seven days before a history that was already switched off deletes anything for the first time
/// (`plugins.dictation.expiryHold`, `BACKWARD_COMPATIBILITY.md` section 3). Only the first start that knows the rule
/// can begin it. Until it is over nothing is deleted by age, by the limit or from Recently deleted. A history
/// switched off through the question (`historyOffExplained`) does not wait: its user was told there.
enum DictationHistoryHold: Equatable, Sendable {
    /// The history holds entries and the line above the panel's results was not shown yet: it comes once something
    /// would go within the seven days. No time runs.
    case waiting
    /// The seven days run: `served` is the time counted so far, `seen` when it was last counted. `dismissed` once a
    /// button of the line was pressed, or when there is no line to show.
    case counting(served: TimeInterval, seen: Date, dismissed: Bool)
    /// Entries expire as usual, for good.
    case over

    static let length: TimeInterval = 7 * 86_400
    /// The most one reading of the clock adds, so a clock set forward cannot end the seven days.
    static let longestStep: TimeInterval = 86_400

    /// Counts the time since the last reading. A clock set back adds nothing, and counting goes on from there.
    func counted(at now: Date) -> Self {
        guard case .counting(let served, let seen, let dismissed) = self else { return self }
        let total = served + min(max(now.timeIntervalSince(seen), 0), Self.longestStep)
        return total >= Self.length ? .over : .counting(served: total, seen: now, dismissed: dismissed)
    }

    /// When the seven days are over, if Lintel runs until then; `nil` unless they run.
    var end: Date? {
        guard case .counting(let served, let seen, _) = self else { return nil }
        return seen.addingTimeInterval(Self.length - served)
    }

    private struct Stored: Codable {
        var state: String
        var served: Double?
        var seen: Double?
        var dismissed: Bool?
        var settled: Bool?

        static func read(_ text: String) -> Self? { try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) }
    }

    /// A value that cannot be read is `waiting`: nothing is deleted, and the line comes first.
    init(stored: String) {
        let value = Stored.read(stored)
        switch value?.state {
        case "over":
            self = .over
        case "counting":
            guard let served = value?.served, served >= 0, let seen = value?.seen else {
                self = .waiting
                return
            }
            self = .counting(
                served: served, seen: Date(timeIntervalSince1970: seen), dismissed: value?.dismissed ?? false)
        default:
            self = .waiting
        }
    }

    /// Whether the stored value says that the line was shown, or that none is owed. It is not part of the state:
    /// a history whose value does not say so waits again once it is switched off.
    static func isSettled(stored: String) -> Bool {
        switch Self(stored: stored) {
        case .waiting: false
        // Only a showing writes this.
        case .counting(_, _, dismissed: false): true
        case .counting, .over: Stored.read(stored)?.settled ?? false
        }
    }

    var stored: String { stored(settled: false) }

    func stored(settled: Bool) -> String {
        var value =
            switch self {
            case .waiting: Stored(state: "waiting")
            case .over: Stored(state: "over")
            case .counting(let served, let seen, let dismissed):
                Stored(state: "counting", served: served, seen: seen.timeIntervalSince1970, dismissed: dismissed)
            }
        value.settled = settled ? true : nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
