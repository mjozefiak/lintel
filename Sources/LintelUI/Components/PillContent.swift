import SwiftUI

/// What a HUD pill says (spec `2026-11-25-minimal-hud`, "The pill family", with the look of
/// `2026-12-23-hum-pills`, "The pill"): a pure value the plugins build from their
/// own state (`HUDState.pill`, `MeetingHUDState.pill`, `SuggestionPrompt.pill`) and `LintelPill` draws. It holds
/// only finished texts, so it never reads the string catalog itself; every action is named, so the pill's one
/// accessibility element can offer each of them, hover-only ones included.
public nonisolated struct PillContent: Equatable, Sendable {
    /// What state the pill is in; `hum` and `sign` say how it is drawn.
    public var glyph: PillGlyph
    /// The amber dot of a problem that lasts (OD-8) or of a replaced microphone (OD-11). Only a live pill carries
    /// it; any other glyph ignores it, because the line beside it already says why.
    public var badge: Bool
    /// What moves while the pill is live, in order: the voice wave, the time, an amber countdown.
    public var live: [PillLive]
    /// A small glyph before `text` when the pill is live (the meeting pill's problem line:
    /// Hum · ⚠ line · action · stop). `nil` for a line that is the pill's only content.
    public var lineGlyph: PillGlyph?
    /// The one line. Never wraps; shortened by `truncation` when it does not fit the width limit.
    public var text: String?
    public var truncation: PillTruncation
    /// The one visible button after the line.
    public var action: PillAction?
    /// The other answer of a question, after `action` (a voice note's "Keep Recording" · "Discard"): both are
    /// visible without hover.
    public var secondAction: PillAction?
    /// Hover content (OD-2, OD-5, OD-9, OD-10): a short text, level meters and buttons shown only once the pointer
    /// has entered the pill (or a button inside it has keyboard focus). Never the only place of anything: every one of
    /// them is also an accessibility action or in the label.
    /// `hoverText` takes the place of `text`: it says the same at more length ("Transcribing" → "Transcribing, 3
    /// left").
    public var hoverText: String?
    public var hoverLevels: [PillLevel]
    public var hoverActions: [PillAction]
    /// The meeting's stop button, always last before the ✕.
    public var stop: PillAction?
    /// The ✕, and when it shows.
    public var close: PillClose?
    /// Everything the pill says, hover-only content included ("Dictation, recording, 0:12. Esc cancels.").
    public var accessibilityLabel: String

    public init(
        glyph: PillGlyph, badge: Bool = false, live: [PillLive] = [], lineGlyph: PillGlyph? = nil,
        text: String? = nil, truncation: PillTruncation = .tail, action: PillAction? = nil,
        secondAction: PillAction? = nil,
        hoverText: String? = nil, hoverLevels: [PillLevel] = [], hoverActions: [PillAction] = [],
        stop: PillAction? = nil, close: PillClose? = nil, accessibilityLabel: String
    ) {
        self.glyph = glyph
        self.badge = badge
        self.live = live
        self.lineGlyph = lineGlyph
        self.text = text
        self.truncation = truncation
        self.action = action
        self.secondAction = secondAction
        self.hoverText = hoverText
        self.hoverLevels = hoverLevels
        self.hoverActions = hoverActions
        self.stop = stop
        self.close = close
        self.accessibilityLabel = accessibilityLabel
    }

    /// The family member this content is (spec table "The pill family"), derived, never stored.
    public var variant: PillVariant {
        if action?.style == .primary { return .prompt }
        if case .live = glyph, !live.isEmpty || stop != nil { return .live }
        if case .working = glyph, text == nil, live.isEmpty { return .working }
        return .message
    }

    /// Hum's face, which leads every pill (spec `2026-12-23-hum-pills`, "Faces").
    public var hum: HumPose {
        switch glyph {
        case .live: .listening
        case .working: .thinking
        // With a line beside it the pill has its own ✓, so the one in the drawing is left out: never two.
        case .done: .done(showsCheck: text == nil)
        case .attention, .microphone, .person: .idle
        case .error: .error
        }
    }

    /// The sign after Hum, which says without the face and without colour what happened; `nil` where the face, the
    /// wave or the line already says it.
    public var sign: PillGlyph? {
        switch glyph {
        case .attention, .microphone, .error: glyph
        case .done: text == nil ? nil : glyph
        case .live, .working, .person: nil
        }
    }

    /// The amber dot is drawn (on Hum's upper right).
    public var showsDot: Bool {
        if case .live = glyph { return badge }
        return false
    }

    /// The ring of the state (`LintelRing`; the pill never draws a ring of its own), or `nil` for a symbol glyph.
    /// Hum leads the pill; the ring is what a pill without Hum will draw in its place.
    public var ring: (state: LintelRingState, mark: LintelRingMark)? {
        glyph.ring(badge: badge)
    }

    /// Whether there is anything the hover adds. A pill without hover content never expands.
    public var hasHoverContent: Bool {
        hoverText != nil || !hoverLevels.isEmpty || !hoverActions.isEmpty || close?.visibility == .onHover
    }

    /// The ✕ is drawn: always, or only while expanded.
    public func showsClose(expanded: Bool) -> Bool {
        guard let close else { return false }
        return close.visibility == .always || expanded
    }

    /// A pill that is only Hum is a circle (`PillMetrics.height` wide), not a capsule: a working one, and a finished
    /// one without a line (the ✓ is then in Hum's drawing), so the pill does not grow for the moment it stays.
    public func isCircle(expanded: Bool) -> Bool {
        let onlyHum = variant == .working || (glyph == .done && text == nil && live.isEmpty && lineGlyph == nil)
        return onlyHum && action == nil && secondAction == nil && stop == nil && !showsClose(expanded: expanded)
            && !(expanded && hasHoverContent)
    }

    /// Whether the last thing drawn is a button, so the pill closes tighter around it than after a text, a time or
    /// the wave.
    public func endsWithButton(expanded: Bool) -> Bool {
        if showsClose(expanded: expanded) || stop != nil { return true }
        if expanded && hasHoverContent {
            if !hoverActions.isEmpty { return true }
            if hoverText != nil || !hoverLevels.isEmpty { return false }
        }
        return action != nil || secondAction != nil
    }

    /// Every action the pill offers, in the order they stand, whether or not they are drawn now: the pill is one
    /// accessibility element, so VoiceOver and Voice Control reach a hover-only button through these.
    /// A button with the `id` of one already listed is the same action drawn twice ("End" and stop): listed once.
    public var accessibilityActions: [PillAccessibilityAction] {
        var actions: [PillAccessibilityAction] = []
        if let action { actions.append(PillAccessibilityAction(action)) }
        if let secondAction { actions.append(PillAccessibilityAction(secondAction)) }
        actions += hoverActions.map(PillAccessibilityAction.init)
        if let stop { actions.append(PillAccessibilityAction(stop)) }
        if let close { actions.append(PillAccessibilityAction(id: close.id, name: close.accessibilityName)) }
        var listed: Set<String> = []
        return actions.filter { listed.insert($0.id).inserted }
    }
}

/// What a pill is about (spec "Glyphs" and `2026-12-23-hum-pills`, "Faces"). Hum leads every pill; `live` and `working`
/// have a `LintelRing` of their own for a small line sign and for a pill without Hum.
public nonisolated enum PillGlyph: Equatable, Sendable {
    /// Something is recording: Hum listens. `dot` is the meeting's breathing centre dot of its ring (dictation has none).
    case live(dot: Bool)
    /// The text is being produced: Hum at work; its ring closes (indeterminate).
    case working(dot: Bool)
    /// Amber triangle: a problem.
    case attention
    /// Red triangle: something failed.
    case error
    /// `mic.slash` in amber: a microphone problem.
    case microphone
    /// ✓ in the live colour.
    case done
    /// A person: a meeting suggestion.
    case person

    func ring(badge: Bool) -> (state: LintelRingState, mark: LintelRingMark)? {
        switch self {
        case .live(let dot): (badge ? .warning : .listening, dot ? .meeting : .dictation)
        case .working(let dot): (.processing(progress: nil), dot ? .meeting : .dictation)
        case .attention, .error, .microphone, .done, .person: nil
        }
    }
}

/// What moves in a live pill.
public nonisolated enum PillLive: Equatable, Sendable {
    /// The voice wave at `level` (0...1).
    case wave(level: Double)
    /// A time ("12:34") or a countdown ("9", "Ends in 4:59"); `amber` is the text-grade attention colour.
    case clock(String, amber: Bool)
    /// A few words in the place of the time (the meeting's reminder at the start). Never shortened.
    case words(String)
}

public nonisolated enum PillTruncation: Equatable, Sendable {
    /// "Meeting in Google Chr…" (an app name).
    case tail
    /// "Using Logitech…Microphone" (a device name, a note title in the undo toast).
    case middle
}

/// A button of the pill. `id` is the consumer's own name for it; the pill calls back with it.
public nonisolated struct PillAction: Equatable, Sendable, Identifiable {
    public enum Style: Equatable, Sendable {
        /// A text button on the neutral fill ("Fix", "Open", "Undo").
        case button
        /// The prompt's one primary button in the live colour ("Record", "End").
        case primary
        /// A text link without a fill (hover "Don't ask again").
        case link
        /// The meeting's stop button: a circle with a square, no text.
        case stop
    }

    public var id: String
    /// What the button shows (`stop` shows no text).
    public var title: String
    /// What VoiceOver says, when it needs more than the title ("Don't ask again for Google Chrome").
    public var accessibilityName: String
    public var style: Style
    /// Shown on the button for a pointer that rests on it; for a title that is the short form of the name.
    public var tooltip: String?

    public init(
        id: String, title: String, accessibilityName: String? = nil, style: Style = .button, tooltip: String? = nil
    ) {
        self.id = id
        self.title = title
        self.accessibilityName = accessibilityName ?? title
        self.style = style
        self.tooltip = tooltip
    }
}

/// The ✕ (cancel dictation, Not now, Keep recording, dismiss a message).
public nonisolated struct PillClose: Equatable, Sendable {
    public enum Visibility: Equatable, Sendable {
        case always
        /// OD-2: the dictation ✕ shows on hover while Esc cancels.
        case onHover
    }

    public var id: String
    public var accessibilityName: String
    public var visibility: Visibility

    public init(id: String, accessibilityName: String, visibility: Visibility = .always) {
        self.id = id
        self.accessibilityName = accessibilityName
        self.visibility = visibility
    }
}

/// A named level meter shown on hover ("You", "Others"; OD-5, OD-12).
public nonisolated struct PillLevel: Equatable, Sendable {
    public var name: String
    /// 0...1.
    public var level: Double

    public init(name: String, level: Double) {
        self.name = name
        self.level = level
    }
}

/// One accessibility action of the pill.
public nonisolated struct PillAccessibilityAction: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    init(_ action: PillAction) {
        self.init(id: action.id, name: action.accessibilityName)
    }
}

/// The family members of the spec's table.
public nonisolated enum PillVariant: Equatable, Sendable {
    case live
    case working
    case message
    case prompt
}

/// The pill's sizes (spec `2026-12-23-hum-pills`, "Sizes"): everything follows the app's text size.
public nonisolated enum PillMetrics {
    /// The fixed transparent panel every pill is centred in, larger than the widest hovered pill, so expanding
    /// never moves or resizes the window.
    public static let panelSize = CGSize(width: 580, height: 56)
    public static let spacing: CGFloat = 8
    /// The padding after the last element when it is a button, round or with a text.
    public static let buttonTrailingPadding: CGFloat = 6
    /// The padding after anything else: a text, the time, the wave.
    public static let textTrailingPadding: CGFloat = 13
    /// What hover may add to the width limit, so hover content never shortens the line.
    public static let hoverAllowance: CGFloat = 120
    /// The amber dot, and the disc of the window colour under it, at every text size.
    public static let dotSize: CGFloat = 8
    public static let dotRingSize: CGFloat = 12

    /// 34 / 38 / 42 / 46 pt.
    public static func height(_ size: TextSize) -> CGFloat {
        switch size {
        case .small: 34
        case .medium: 38
        case .large: 42
        case .extraLarge: 46
        }
    }

    /// Hum: 32 / 32 / 35 / 38 pt. It is never drawn smaller than 32 pt.
    public static func hum(_ size: TextSize) -> CGFloat {
        switch size {
        case .small, .medium: 32
        case .large: 35
        case .extraLarge: 38
        }
    }

    /// Half of what the height leaves around Hum, so Hum sits in the round end.
    public static func leadingPadding(_ size: TextSize) -> CGFloat {
        (height(size) - hum(size)) / 2
    }

    /// The centre of the amber dot in Hum's square, from its top left: on the outer edge of the halo, up and to the
    /// right at 45 degrees. On the 32 grid the halo's edge is 15 units from the centre (radius 14, line 2).
    public static func dotCenter(_ size: TextSize) -> CGPoint {
        let unit = hum(size) / 32
        let offset = 15 / CGFloat(2).squareRoot()
        return CGPoint(x: (16 + offset) * unit, y: (16 - offset) * unit)
    }

    /// 12 / 13 / 14 / 15 pt, medium weight.
    public static func fontSize(_ size: TextSize) -> CGFloat {
        switch size {
        case .small: 12
        case .medium: 13
        case .large: 14
        case .extraLarge: 15
        }
    }

    /// The sign after Hum and the small one of a line: 16 / 16 / 17.6 / 19 pt, the ring's own sizes.
    public static func glyph(_ size: TextSize) -> CGFloat {
        LintelRingMetrics.points(base: 16, textSize: size)
    }

    /// The ✕, the stop button and the height of a text button: 24 / 26 / 28 / 30 pt. The pill's own numbers, not
    /// `LintelButtonMetrics`: these buttons stand inside a 34 to 46 pt capsule, not in a window.
    public static func control(_ size: TextSize) -> CGFloat {
        switch size {
        case .small: 24
        case .medium: 26
        case .large: 28
        case .extraLarge: 30
        }
    }

    /// The width limit: 400 pt at S and M, 430 at L, 450 at XL, plus `hoverAllowance` while expanded.
    public static func maxWidth(_ size: TextSize, expanded: Bool) -> CGFloat {
        let base: CGFloat =
            switch size {
            case .small, .medium: 400
            case .large: 430
            case .extraLarge: 450
            }
        return base + (expanded ? hoverAllowance : 0)
    }

    /// The scale of the wave and the meters (the glyph's factor).
    public static func scale(_ size: TextSize) -> CGFloat {
        glyph(size) / 16
    }
}

/// Whether the pill moves: the same knob as the ring (`lintelRingMotion`), so a gallery picture or a test that asks
/// for `.reduced` gets the Reduce Motion look of the pill and of its ring together.
public nonisolated enum PillMotion {
    /// Reduce Motion is in effect: no turning, no breathing, no wave animation, instant expand and collapse.
    public static func reduces(_ motion: LintelRingMotion, system: Bool) -> Bool {
        motion == .reduced || (motion == .system && system)
    }

    /// Anything animates at all (`.frozen` is a picture: the moving look, no animation).
    public static func animates(_ motion: LintelRingMotion, system: Bool) -> Bool {
        motion != .frozen && !reduces(motion, system: system)
    }
}
