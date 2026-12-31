import Foundation
import SwiftUI
import Testing

@testable import LintelUI
@testable import MeetingsPlugin

/// The title and every button of the meeting pill stand whole, in every language of the catalog, at every text size,
/// hovered or not, also with a clock past one hour. The pill is measured at its ideal width with the real fonts:
/// wider than the pill may be is text that would be cut.
@MainActor
@Suite struct MeetingHUDWidthTests {
    private static let clocks = [58, 754, 3_723, 36_123]
    private static let languages = ["en", "pl"]

    private typealias Change = (inout MeetingHUDState.Recording) -> Void

    private static let recordings: [(notice: MeetingHUDState.Notice?, change: Change)] = [
        (nil, { _ in }),
        (nil, { $0.recordsSystem = false }),
        (nil, { $0.recordsMicrophone = false }),
        (.lowDisk, { $0.lowDisk = true }),
        (.writeProblem, { $0.writeProblem = true }),
        (.detectionFailed, { $0.detectionFailed = true }),
        (.deviceDisconnected, { $0.lost = [.mic] }),
        (.microphoneNotRecorded, { $0.unavailable = [.mic] }),
        (
            .microphoneFallback(.init(requested: "USB Microphone", using: "MacBook Pro Microphone")),
            { $0.microphoneFallback = .init(requested: "USB Microphone", using: "MacBook Pro Microphone") }
        ),
        (
            .microphoneFallback(.init(requested: "USB Microphone", using: nil)),
            { $0.microphoneFallback = .init(requested: "USB Microphone", using: nil) }
        ),
        (
            .retryingMicrophone,
            {
                $0.unavailable = [.mic]
                $0.retryingMicrophone = true
            }
        ),
        (.systemAudioLost, { $0.lost = [.system] }),
        (.noSystemAudio, { $0.noSystemAudio = true }),
        (.noMicrophoneAudio, { $0.noMicrophoneAudio = true }),
        (.limitCountdown(120), { $0.secondsLeft = 120 }),
        (.modelUnavailable(busy: false), { $0.modelUnavailable = false }),
        (.modelUnavailable(busy: true), { $0.modelUnavailable = true }),
        (.loadingModel, { $0.loadingModel = true }),
        (.consent, { $0.showsConsent = true }),
    ]

    private static let otherStates: [MeetingHUDState] = [
        .allowMicrophone, .finishing, .processing(.transcribing(remaining: 1)),
        .processing(.transcribing(remaining: 3)), .processing(.transcribing(remaining: 128)),
        .processing(.recognisingSpeakers), .processing(.closing), .saved, .savedIncomplete, .ready(actions: 1),
        .ready(actions: 3), .ready(actions: 25), .problem(.modelMissing), .problem(.modelUnavailable),
        .problem(.libraryUnavailable), .problem(.microphoneDenied(offersSystemOnly: false)),
        .problem(.microphoneDenied(offersSystemOnly: true)), .problem(.noAudioInput), .problem(.lowDiskAtStart),
        .problem(.stillProcessing), .problem(.modelBeingRemoved), .problem(.noteRecording), .problem(.nothingHeard),
        .problem(.couldNotStart), .problem(.failed),
    ]

    @Test func everyRecordingPillIsWhole() throws {
        for language in Self.languages {
            let words = try PillWords(language)
            for (notice, change) in Self.recordings {
                for seconds in Self.clocks {
                    var recording = MeetingHUDState.Recording(elapsedSeconds: seconds)
                    change(&recording)
                    try #require(recording.notice == notice)
                    let state = MeetingHUDState.recording(recording)
                    for lineVisible in [true, false] {
                        // A hovered pill brings its line back (`MeetingHUDModel.pill`), so that is what is drawn.
                        try expectWhole(words, "\(language) \(seconds) s \(state)") {
                            state.pill(lineVisible: lineVisible || $0)
                        }
                    }
                }
            }
        }
    }

    @Test func everyOtherPillIsWhole() throws {
        for language in Self.languages {
            let words = try PillWords(language)
            for state in Self.otherStates {
                try expectWhole(words, "\(language) \(state)") { _ in state.pill() }
            }
        }
    }

    /// The measurement sees a text that is too long: without this a width of zero would pass everything.
    @Test func aTextThatIsTooLongIsSeen() {
        var content = MeetingHUDState.saved.pill()
        content.text = String(repeating: "Saved ", count: 20)
        for size in TextSize.allCases {
            #expect(width(content, size, expanded: false) > PillMetrics.maxWidth(size, expanded: false))
        }
    }

    private func width(_ content: PillContent, _ size: TextSize, expanded: Bool) -> CGFloat {
        var pill = LintelPill(content, expanded: expanded)
        pill.limitsWidth = false
        return NSHostingView(
            rootView: pill.lintelTextSize(size).environment(\.lintelRingMotion, .frozen)
        ).fittingSize.width
    }

    private func expectWhole(_ words: PillWords, _ context: String, _ drawn: (_ hovered: Bool) -> PillContent) throws {
        for size in TextSize.allCases {
            for expanded in [false, true] {
                let content = try words.translating(drawn(expanded))
                let measured = width(content, size, expanded: expanded)
                let limit = PillMetrics.maxWidth(size, expanded: expanded && content.hasHoverContent)
                #expect(
                    measured > 0 && measured <= limit,
                    "\(context), \(size), hovered \(expanded): \(measured) of \(limit)")
            }
        }
    }
}

/// `swift test` compiles no string catalog, so a pill shows the English keys: this puts the catalog's words of one
/// language in their place. A text of the pill with no entry fails the test.
private struct PillWords {
    private struct Entry {
        /// What the code shows for this key without a catalog, as a pattern.
        let pattern: String
        let length: Int
        /// The translation by plural category; `other` alone for a key without plural forms.
        let values: [String: String]
    }

    private let language: String
    private var entries: [Entry] = []
    private var exact: [String: [String: String]] = [:]

    init(_ language: String) throws {
        self.language = language
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Resources/Localizable.xcstrings")
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: Any])
        for (key, entry) in strings {
            let localizations = (entry as? [String: Any])?["localizations"] as? [String: Any]
            var values = Self.values(localizations?[language])
            if values.isEmpty, language == "en" { values = ["other": key] }
            guard !values.isEmpty else { continue }
            // "meeting.pill.you" is shown as its default value, "You".
            let shown = key == "meeting.pill.you" ? "You" : key
            if !shown.contains("%") {
                if key == "meeting.pill.you" || exact[shown] == nil { exact[shown] = values }
                continue
            }
            let pattern = NSRegularExpression.escapedPattern(for: shown)
                .replacingOccurrences(of: "%@", with: "(.+)")
                .replacingOccurrences(of: "%lld", with: "([0-9]+)")
            entries.append(Entry(pattern: "^\(pattern)$", length: key.count, values: values))
        }
        // The most literal key wins.
        entries.sort { $0.length > $1.length }
    }

    private static func values(_ localization: Any?) -> [String: String] {
        guard let localization = localization as? [String: Any] else { return [:] }
        if let value = (localization["stringUnit"] as? [String: Any])?["value"] as? String { return ["other": value] }
        let plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: Any] ?? [:]
        return plural.compactMapValues { form in
            ((form as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        }
    }

    private func category(_ count: Int) -> String {
        if count == 1 { return "one" }
        guard language == "pl" else { return "other" }
        return (2...4).contains(count % 10) && !(12...14).contains(count % 100) ? "few" : "many"
    }

    func of(_ english: String) throws -> String {
        // A clock is not a word.
        if english.allSatisfy({ $0.isNumber || $0 == ":" }) { return english }
        if let values = exact[english], let value = values["other"] { return value }
        for entry in entries {
            let expression = try NSRegularExpression(pattern: entry.pattern)
            let range = NSRange(english.startIndex..., in: english)
            guard let match = expression.firstMatch(in: english, range: range) else { continue }
            let arguments = (1..<match.numberOfRanges).compactMap {
                Range(match.range(at: $0), in: english).map { String(english[$0]) }
            }
            let form = arguments.first.flatMap(Int.init).map(category) ?? "other"
            var value = try #require(entry.values[form] ?? entry.values["other"], "no form \(form): \(english)")
            for (index, argument) in arguments.enumerated() {
                for specifier in ["%\(index + 1)$@", "%\(index + 1)$lld", "%@", "%lld"] {
                    if let found = value.range(of: specifier) {
                        value.replaceSubrange(found, with: argument)
                        break
                    }
                }
            }
            return value
        }
        Issue.record("no \(language) text for “\(english)”")
        return english
    }

    func translating(_ content: PillContent) throws -> PillContent {
        var content = content
        content.text = try content.text.map(of)
        content.hoverText = try content.hoverText.map(of)
        content.live = try content.live.map { live in
            switch live {
            case .words(let words): .words(try of(words))
            case .clock(let time, let amber): .clock(try of(time), amber: amber)
            default: live
            }
        }
        content.action = try content.action.map(translating)
        content.secondAction = try content.secondAction.map(translating)
        content.hoverActions = try content.hoverActions.map(translating)
        content.hoverLevels = try content.hoverLevels.map {
            PillLevel(name: try of($0.name), level: $0.level)
        }
        return content
    }

    private func translating(_ action: PillAction) throws -> PillAction {
        var action = action
        // The stop button draws no words.
        if action.style != .stop { action.title = try of(action.title) }
        return action
    }
}
