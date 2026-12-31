import AppKit
import SwiftUI
import Testing

@testable import LintelUI

/// Every pill line fits (spec `2026-12-23-hum-pills`, "Does the Polish text fit?"): the real `LintelPill`, measured
/// at its ideal width (without `PillWidthLimit`, which would make every line "fit" by cutting it), against the limit
/// of every text size, in English and Polish. The texts of the app come from the string catalog (`swift test` has no
/// compiled catalog). A line that does not fit gets a shorter text, never a smaller font. The meeting pill is also
/// measured state by state (`MeetingHUDWidthTests`).
@MainActor
struct PillLines {
    /// A text of a row: a key of the catalog.
    enum Text {
        case key(String)
    }

    struct Row {
        var id: String
        var glyph: PillGlyph
        var badge = false
        var wave = false
        var countdown: String?
        /// The amber countdown when it is a sentence of the catalog.
        var countdownKey: String?
        var lineGlyph: PillGlyph?
        var line: Text?
        /// What `%@` stands for: the provider's short name, a sample device.
        var argument = ""
        var action: Text?
        var primary = false
        var secondAction: Text?
        /// Hover content; a row with `expanded` is measured against the wider limit.
        var hoverText: Text?
        var hoverAction: Text?
        /// The names of the level meters of a hovered pill.
        var levels: [Text] = []
        var stop = false
        var close: PillClose.Visibility?
        var expanded = false
    }

    let languages = ["en", "pl"]
    private let catalog: [String: Any]

    init() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        catalog = try #require(decoded?["strings"] as? [String: Any])
    }

    func string(_ text: Text, _ language: String) throws -> String {
        switch text {
        case .key(let key):
            let entry = try #require(catalog[key] as? [String: Any], "no key \(key)")
            let localizations = entry["localizations"] as? [String: Any] ?? [:]
            if language == "en", localizations["en"] == nil { return key }
            // A plural key is measured by its longest form.
            let forms = localizations[language].map(PillCopyBudget.values) ?? []
            let longest = try #require(forms.max { $0.count < $1.count }, "no \(language) for \(key)")
            return longest.replacingOccurrences(of: "%lld", with: "128")
        }
    }

    /// The width of the row's pill at its ideal size.
    func width(_ row: Row, _ language: String, _ size: TextSize) throws -> CGFloat {
        var content = PillContent(glyph: row.glyph, badge: row.badge, accessibilityLabel: "")
        if row.wave { content.live = [.wave(level: 0.5)] }
        if let countdown = row.countdown { content.live.append(.clock(countdown, amber: true)) }
        if let key = row.countdownKey {
            content.live.append(
                .clock(try string(.key(key), language).replacingOccurrences(of: "%@", with: "1:59"), amber: true))
        }
        content.lineGlyph = row.lineGlyph
        content.text = try row.line.map {
            try string($0, language).replacingOccurrences(of: "%@", with: row.argument)
        }
        content.action = try row.action.map {
            PillAction(id: "action", title: try string($0, language), style: row.primary ? .primary : .button)
        }
        content.secondAction = try row.secondAction.map {
            PillAction(id: "second", title: try string($0, language), style: .button)
        }
        content.hoverText = try row.hoverText.map {
            "0:12 · " + (try string($0, language).replacingOccurrences(of: "%@", with: row.argument))
        }
        content.hoverLevels = try row.levels.map { PillLevel(name: try string($0, language), level: 0.5) }
        content.hoverActions =
            try row.hoverAction.map {
                [PillAction(id: "hover", title: try string($0, language), style: .link)]
            } ?? []
        if row.stop { content.stop = PillAction(id: "stop", title: "", style: .stop) }
        content.close = row.close.map { PillClose(id: "close", accessibilityName: "", visibility: $0) }
        var pill = LintelPill(content, expanded: row.expanded)
        pill.limitsWidth = false
        return NSHostingView(
            rootView: pill.lintelTextSize(size).environment(\.lintelRingMotion, .frozen)
        ).fittingSize.width
    }

    static let device = "MacBook Pro Microphone"
    static let provider = "Claude"

    /// The keys of the provider's one-line messages, in the order of the spec's table (widest first).
    nonisolated static let providerKeys = [
        "No network for %@, pasted as spoken", "%@ is signed out, pasted as spoken",
        "%@ unavailable, pasted as spoken", "%@ too slow, pasted as spoken", "%@ limit reached, pasted as spoken",
    ]

    static func providerRow(_ key: String) -> Row {
        Row(id: key, glyph: .attention, line: .key(key), argument: provider)
    }

    private static func message(_ glyph: PillGlyph, _ key: String, _ action: String? = nil) -> Row {
        Row(id: key, glyph: glyph, line: .key(key), action: action.map { .key($0) })
    }

    static var dictation: [Row] {
        [
            message(.microphone, "Allow the microphone in the dialog"),
            message(.attention, "Pasted without cleanup"),
            message(.attention, "Text went to a model outside this Mac"),
            message(.attention, "Dictation stopped, text is in history"),
            message(.attention, "Dictation stopped, text copied"),
            message(.attention, "Copied, paste with ⌘V", "Allow"),
            message(.error, "No speech model", "Download"),
            message(.error, "Speech model isn't working", "Fix"),
            message(.attention, "Dictation is back after the meeting"),
            message(.microphone, "No microphone access", "Allow"),
            message(.microphone, "No microphone found"),
            message(.attention, "Nothing heard"),
            message(.attention, "Nothing to paste yet"),
            Row(
                id: "replaced microphone", glyph: .live(dot: false), badge: true, wave: true, line: .key("Using %@"),
                argument: device, close: .onHover),
            Row(
                id: "replaced microphone, hovered", glyph: .live(dot: false), badge: true, wave: true,
                argument: device, hoverText: .key("Using %@"), close: .onHover, expanded: true),
            Row(
                id: "replaced microphone, about to stop, Esc not claimed", glyph: .live(dot: false), badge: true,
                wave: true, countdown: "10", line: .key("Using %@"), argument: device, close: .always),
            Row(
                id: "replaced microphone, hovered in its first 3 s", glyph: .live(dot: false), badge: true, wave: true,
                line: .key("Using %@"), argument: device, hoverText: .key("Using %@"), close: .onHover, expanded: true),
            Row(
                id: "unnamed microphone", glyph: .live(dot: false), badge: true, wave: true,
                line: .key("Using the default mic"), close: .onHover),
        ] + providerKeys.map(providerRow)
    }

    /// The voice note's pill (LIN-139).
    static var voice: [Row] {
        [
            message(.working(dot: false), "The microphone did not start"),
            Row(
                id: "voice, silent microphone", glyph: .live(dot: false), badge: true, lineGlyph: .attention,
                line: .key("The microphone hears nothing"), stop: true, close: .always),
            Row(
                id: "voice, about to stop", glyph: .live(dot: false), wave: true, countdownKey: "Ends in %@",
                stop: true, close: .always),
            Row(
                id: "voice question", glyph: .live(dot: false), line: .key("Discard recording?"),
                action: .key("Keep Recording"), secondAction: .key("Discard")),
            message(.working(dot: false), "Saving the words"),
            message(.working(dot: false), "Discarding…"),
            message(.working(dot: false), "Still finishing the last note"),
            message(.working(dot: false), "Still writing the words"),
            message(.done, "Note ready", "Open"),
            message(.attention, "No words recognised", "Open"),
            message(.attention, "Only silence, note saved", "Open"),
            message(.attention, "Note saved, some words are missing", "Open"),
            message(.done, "Note saved, words come later", "Open"),
            message(.attention, "Recording can’t be read", "Open"),
            message(.attention, "20 minutes reached, note saved", "Open"),
            message(.attention, "Microphone lost, note saved", "Open"),
            message(.attention, "Disk full, note saved", "Open"),
            message(.attention, "The disk is too slow, note saved", "Open"),
            message(.attention, "Writing failed, note saved", "Open"),
            message(.done, "Recording discarded"),
            message(.error, "Couldn't discard, the note was kept", "Open"),
            message(.error, "The note could not be saved"),
            message(.attention, "A meeting is being recorded"),
            message(.attention, "Dictation is on"),
            message(.attention, "A note is being recorded"),
            message(.error, "Not enough disk space to record"),
            message(.error, "Voice notes library is unavailable"),
        ]
    }

    /// A problem line of the recording pill, and the same hovered, with "End" beside it.
    private static func problem(_ key: String, _ glyph: PillGlyph = .attention, _ action: String? = nil) -> [Row] {
        [false, true].map { hovered in
            Row(
                id: hovered ? "\(key), hovered" : key, glyph: .live(dot: true), lineGlyph: glyph, line: .key(key),
                action: action.map { .key($0) }, hoverAction: hovered ? .key("End") : nil, stop: true,
                expanded: hovered)
        }
    }

    private static var meetingRecording: [Row] {
        let lines: [[Row]] = [
            problem("Can't hear the others", .attention, "Fix"),
            problem("Can't hear your microphone", .microphone, "Fix"),
            problem("Microphone disconnected", .microphone, "Try again"),
            problem("Your mic isn't recording", .microphone, "Try again"),
            problem("Others' audio stopped", .attention, "Fix"),
            problem("Reconnecting the mic…", .working(dot: false)),
            problem("Low disk, ends soon"), problem("Saving problem, fix it later"),
            problem("Still recording, finish the text later"), problem("Text comes after the meeting"),
        ]
        return lines.flatMap { $0 } + [
            Row(
                id: "reminder", glyph: .live(dot: false), wave: true, line: .key("Tell people you are recording"),
                stop: true),
            Row(
                id: "recording, hovered past an hour", glyph: .live(dot: true), wave: true, countdown: "1:00:00",
                hoverAction: .key("End"), levels: [.key("meeting.pill.you"), .key("Others")], stop: true,
                expanded: true),
        ]
    }

    private static var meetingMessages: [Row] {
        [
            message(.working(dot: true), "Saving"), message(.working(dot: true), "Transcribing"),
            message(.working(dot: true), "Saving the meeting"),
            message(.working(dot: true), "Transcribing, %lld left"),
            message(.working(dot: true), "Recognising speakers"),
            message(.attention, "Saved, incomplete", "Open"),
            message(.error, "Meetings can't be saved now", "Fix"),
            message(.microphone, "No audio could be recorded"),
            message(.error, "Not enough disk space"),
            message(.attention, "Previous meeting still saving"),
            message(.attention, "Model is being removed, try soon"),
            message(.error, "Recording didn't start"),
            message(.error, "The meeting couldn't be saved"),
        ]
    }

    /// The meeting's and the suggestion's rows of the spec's table; a problem line hides the time, the wave and the
    /// meters, on hover too.
    static var meeting: [Row] { meetingRecording + meetingMessages + meetingQuestions }

    private static let meetingQuestions: [Row] = [
        Row(
            id: "record others only", glyph: .microphone, line: .key("No microphone access"),
            action: .key("Only the others"), primary: true, close: .onHover),
        Row(
            id: "record others only, hovered", glyph: .microphone, line: .key("No microphone access"),
            action: .key("Only the others"), primary: true, hoverAction: .key("Allow"), close: .onHover,
            expanded: true),
        Row(
            id: "suggestion", glyph: .person, line: .key("Meeting in %@"), argument: "Google Chrome",
            action: .key("Record"), primary: true, close: .always),
        Row(
            id: "suggestion, hovered", glyph: .person, line: .key("Meeting in %@"), argument: "Google Chrome",
            action: .key("Record"), primary: true, hoverAction: .key("Don't ask again (meeting suggestion)"),
            close: .always, expanded: true),
        Row(
            id: "end question", glyph: .live(dot: true), line: .key("End the recording?"), action: .key("End"),
            primary: true, close: .always),
    ]
}

@MainActor
@Suite(.serialized)
struct PillLineWidthTests {
    @Test func everyPillLineFitsInBothLanguages() throws {
        let lines = try PillLines()
        for row in PillLines.dictation + PillLines.meeting + PillLines.voice {
            for language in lines.languages {
                for size in TextSize.allCases {
                    let width = try lines.width(row, language, size)
                    let limit = PillMetrics.maxWidth(size, expanded: row.expanded)
                    #expect(width <= limit, "\(row.id) [\(language), \(size)]: \(width) pt, limit \(limit)")
                }
            }
        }
    }

    /// The measurement is of the whole text: a longer name does not fit, and the pill as drawn would hide that by
    /// cutting it.
    @Test func theMeasurementSeesALineThatIsTooLong() throws {
        let lines = try PillLines()
        var row = PillLines.providerRow(PillLines.providerKeys[0])
        row.argument = "Claude Code"
        #expect(try lines.width(row, "pl", .medium) > PillMetrics.maxWidth(.medium, expanded: false))
    }

    /// A new pill text in the catalog is measured too.
    @Test func everyPillKeyOfTheCatalogIsInTheTable() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let pillKeys = PillCopyBudget.check(catalog: catalog).budgetKeys
        #expect(pillKeys.count > 10)
        var measured: Set<String> = []
        for row in PillLines.dictation + PillLines.meeting + PillLines.voice {
            for text in [row.line, row.action, row.secondAction, row.hoverText, row.hoverAction] {
                if case .key(let key) = text { measured.insert(key) }
            }
            for case .key(let key) in row.levels { measured.insert(key) }
            if let key = row.countdownKey { measured.insert(key) }
        }
        #expect(Set(pillKeys).subtracting(measured).isEmpty, "\(Set(pillKeys).subtracting(measured).sorted())")
    }
}
