import AppKit
import SwiftUI
import Testing

@testable import LintelUI

/// The pure part of the HUD pill (spec `2026-11-25-minimal-hud`, Phase 1): what it offers to VoiceOver, which family
/// member it is, its sizes and how it follows Reduce Motion.
@Suite struct PillContentTests {
    static let record = PillAction(id: "record", title: "Record", style: .primary)
    static let mute = PillAction(
        id: "mute", title: "Don't ask again", accessibilityName: "Don't ask again for Google Chrome", style: .link)
    static let stop = PillAction(id: "stop", title: "", accessibilityName: "End recording", style: .stop)
    static let end = PillAction(id: "end", title: "End")

    static let suggestion = PillContent(
        glyph: .person, text: "Meeting in Google Chrome", action: record, hoverActions: [mute],
        close: PillClose(id: "notNow", accessibilityName: "Not now"), accessibilityLabel: "Meeting in Google Chrome")
    static let meeting = PillContent(
        glyph: .live(dot: true), live: [.clock("12:34", amber: false)],
        hoverLevels: [PillLevel(name: "You", level: 0.5)], hoverActions: [end], stop: stop,
        accessibilityLabel: "Recording a meeting, 12:34.")
    static let dictation = PillContent(
        glyph: .live(dot: false), live: [.wave(level: 0.4)], hoverText: "0:12",
        close: PillClose(id: "cancel", accessibilityName: "Cancel dictation", visibility: .onHover),
        accessibilityLabel: "Dictation, recording, 0:12. Esc cancels.")

    @Test func everyButtonIsAnAccessibilityActionInTheOrderItStandsHoverOnlyOnesIncluded() {
        #expect(
            Self.suggestion.accessibilityActions == [
                PillAccessibilityAction(id: "record", name: "Record"),
                PillAccessibilityAction(id: "mute", name: "Don't ask again for Google Chrome"),
                PillAccessibilityAction(id: "notNow", name: "Not now"),
            ])
        #expect(Self.meeting.accessibilityActions.map(\.id) == ["end", "stop"])
        #expect(Self.meeting.accessibilityActions.last?.name == "End recording")
        // The dictation ✕ is drawn only on hover, but VoiceOver always has it.
        #expect(!Self.dictation.showsClose(expanded: false))
        #expect(
            Self.dictation.accessibilityActions == [PillAccessibilityAction(id: "cancel", name: "Cancel dictation")])
        #expect(PillContent(glyph: .done, text: "Saved", accessibilityLabel: "Saved").accessibilityActions.isEmpty)
    }

    @Test func anActionWithoutItsOwnAccessibilityNameIsCalledByItsTitle() {
        #expect(PillAction(id: "fix", title: "Fix").accessibilityName == "Fix")
        #expect(Self.mute.accessibilityName == "Don't ask again for Google Chrome")
    }

    @Test func theCloseButtonShowsAlwaysOrOnlyWhileExpanded() {
        #expect(Self.suggestion.showsClose(expanded: false) && Self.suggestion.showsClose(expanded: true))
        #expect(!Self.dictation.showsClose(expanded: false) && Self.dictation.showsClose(expanded: true))
        #expect(!Self.meeting.showsClose(expanded: true))
    }

    @Test func hoverContentIsKnownSoAPillWithoutItNeverExpands() {
        #expect(Self.dictation.hasHoverContent && Self.meeting.hasHoverContent && Self.suggestion.hasHoverContent)
        #expect(!PillContent(glyph: .done, text: "Saved", accessibilityLabel: "Saved").hasHoverContent)
        #expect(PillContent(glyph: .working(dot: true), hoverText: "Saving", accessibilityLabel: "").hasHoverContent)
        // A ✕ that shows only on hover is hover content by itself (without it the pill would never expand to show it);
        // one that is always drawn is not.
        let hoverClose = PillContent(
            glyph: .done, text: "Saved", close: PillClose(id: "x", accessibilityName: "Close", visibility: .onHover),
            accessibilityLabel: "Saved")
        let alwaysClose = PillContent(
            glyph: .done, text: "Saved", close: PillClose(id: "x", accessibilityName: "Close"),
            accessibilityLabel: "Saved")
        #expect(hoverClose.hasHoverContent)
        #expect(!alwaysClose.hasHoverContent)
    }

    @Test func theVariantFollowsTheSpecsFamilyTable() {
        #expect(Self.dictation.variant == .live)
        #expect(Self.meeting.variant == .live)
        #expect(Self.suggestion.variant == .prompt)
        #expect(PillContent(glyph: .working(dot: true), accessibilityLabel: "").variant == .working)
        #expect(PillContent(glyph: .error, text: "No speech model", accessibilityLabel: "").variant == .message)
        let undo = PillContent(
            glyph: .done, text: "Deleted “A long title”", truncation: .middle,
            action: PillAction(id: "undo", title: "Undo"), accessibilityLabel: "Deleted “A long title”")
        #expect(undo.variant == .message && undo.close == nil && undo.truncation == .middle)
    }

    @Test func onlyAWorkingPillWithNothingElseIsACircle() {
        let working = PillContent(glyph: .working(dot: true), hoverText: "Transcribing, 3 left", accessibilityLabel: "")
        #expect(working.isCircle(expanded: false))
        #expect(!working.isCircle(expanded: true))
        #expect(!Self.dictation.isCircle(expanded: false))
    }

    @Test func everyGlyphHasItsFaceAndItsSign() {
        struct Row {
            var glyph: PillGlyph
            var text: String?
            var hum: HumPose
            var sign: PillGlyph?
        }
        let rows = [
            Row(glyph: .live(dot: false), text: nil, hum: .listening, sign: nil),
            Row(glyph: .live(dot: true), text: "A line", hum: .listening, sign: nil),
            Row(glyph: .working(dot: false), text: nil, hum: .thinking, sign: nil),
            Row(glyph: .working(dot: true), text: "A line", hum: .thinking, sign: nil),
            // Never two ✓: with a line the pill draws its own, without one the drawing has it.
            Row(glyph: .done, text: nil, hum: .done(showsCheck: true), sign: nil),
            Row(glyph: .done, text: "Saved", hum: .done(showsCheck: false), sign: .done),
            Row(glyph: .attention, text: "A line", hum: .idle, sign: .attention),
            Row(glyph: .microphone, text: "A line", hum: .idle, sign: .microphone),
            Row(glyph: .error, text: "A line", hum: .error, sign: .error),
            Row(glyph: .person, text: "Meeting in Zoom", hum: .idle, sign: nil),
        ]
        for row in rows {
            let content = PillContent(glyph: row.glyph, text: row.text, accessibilityLabel: "")
            #expect(content.hum == row.hum, "\(row.glyph) \(row.text ?? "no text")")
            #expect(content.sign == row.sign, "\(row.glyph) \(row.text ?? "no text")")
        }
    }

    @Test func onlyALivePillHasTheAmberDot() {
        #expect(PillContent(glyph: .live(dot: false), badge: true, accessibilityLabel: "").showsDot)
        #expect(!PillContent(glyph: .live(dot: false), accessibilityLabel: "").showsDot)
        for glyph in [PillGlyph.working(dot: true), .attention, .error, .microphone, .done, .person] {
            #expect(!PillContent(glyph: glyph, badge: true, accessibilityLabel: "").showsDot, "\(glyph)")
        }
    }

    @Test func aFinishedPillWithoutTextIsACircle() {
        let pasted = PillContent(glyph: .done, accessibilityLabel: "Pasted")
        #expect(pasted.isCircle(expanded: false) && pasted.isCircle(expanded: true))
        #expect(!PillContent(glyph: .done, text: "Saved", accessibilityLabel: "").isCircle(expanded: false))
        let undo = PillContent(glyph: .done, action: PillAction(id: "undo", title: "Undo"), accessibilityLabel: "")
        #expect(!undo.isCircle(expanded: false))
        #expect(!PillContent(glyph: .person, accessibilityLabel: "").isCircle(expanded: false))
    }

    @Test func theTrailingPaddingFollowsTheLastElement() {
        let undo = PillContent(
            glyph: .done, text: "Deleted", action: PillAction(id: "undo", title: "Undo"), accessibilityLabel: "")
        #expect(undo.endsWithButton(expanded: false))
        #expect(Self.suggestion.endsWithButton(expanded: false) && Self.suggestion.endsWithButton(expanded: true))
        #expect(Self.meeting.endsWithButton(expanded: false) && Self.meeting.endsWithButton(expanded: true))
        // The wave is last until the hover adds the ✕.
        #expect(!Self.dictation.endsWithButton(expanded: false))
        #expect(Self.dictation.endsWithButton(expanded: true))
        #expect(!PillContent(glyph: .done, text: "Saved", accessibilityLabel: "").endsWithButton(expanded: false))
        // A hover text or meters after the button make the text the last thing; hover buttons make a button it.
        var line = undo
        line.hoverText = "0:12"
        #expect(line.endsWithButton(expanded: false) && !line.endsWithButton(expanded: true))
        line.hoverText = nil
        line.hoverLevels = [PillLevel(name: "You", level: 0.5)]
        #expect(!line.endsWithButton(expanded: true))
        line.hoverActions = [Self.end]
        #expect(line.endsWithButton(expanded: true))
    }

    /// The dot's centre is on the outer edge of the listening halo, up and to the right, and the disc under it stays
    /// inside the pill at every text size.
    @Test func theAmberDotStandsOnTheHalosEdgeAndInsideThePill() throws {
        let elements = try #require(HumSmallGeometry.elements(for: .listening))
        let halo = try #require(elements.first { $0.role == .halo })
        guard case .circle(let x, let y, let radius) = halo.shape, case .stroke(let width) = halo.paint else {
            Issue.record("the halo is not a stroked circle")
            return
        }
        for size in TextSize.allCases {
            let unit = PillMetrics.hum(size) / HumSmallGeometry.side
            let centre = PillMetrics.dotCenter(size)
            let (dx, dy) = (centre.x - x * unit, centre.y - y * unit)
            #expect(abs(hypot(dx, dy) - (radius + width / 2) * unit) < 0.001, "\(size): on the edge")
            #expect(dx > 0 && abs(dx + dy) < 0.001, "\(size): up and to the right at 45 degrees")
            let top = (PillMetrics.height(size) - PillMetrics.hum(size)) / 2 + centre.y - PillMetrics.dotRingSize / 2
            #expect(top >= 0, "\(size): the disc starts \(top) pt below the pill's top edge")
            #expect(PillMetrics.leadingPadding(size) + centre.x - PillMetrics.dotRingSize / 2 >= 0, "\(size)")
        }
    }

    @Test func theGlyphsDrawLintelRingAndOnlyALiveRingCarriesTheAmberDot() {
        #expect(PillGlyph.live(dot: true).ring(badge: false)! == (.listening, .meeting))
        #expect(PillGlyph.live(dot: false).ring(badge: false)! == (.listening, .dictation))
        #expect(PillGlyph.live(dot: false).ring(badge: true)! == (.warning, .dictation))
        #expect(PillGlyph.live(dot: true).ring(badge: true)! == (.warning, .meeting))
        #expect(PillGlyph.working(dot: true).ring(badge: true)! == (.processing(progress: nil), .meeting))
        for glyph in [PillGlyph.attention, .error, .microphone, .done, .person] {
            #expect(glyph.ring(badge: true) == nil, "\(glyph)")
        }
    }

    @Test func theSizesFollowTheTextSize() {
        #expect(TextSize.allCases.map(PillMetrics.height) == [34, 38, 42, 46])
        #expect(TextSize.allCases.map(PillMetrics.hum) == [32, 32, 35, 38])
        #expect(TextSize.allCases.map(PillMetrics.leadingPadding) == [1, 3, 3.5, 4])
        #expect(TextSize.allCases.map(PillMetrics.control) == [24, 26, 28, 30])
        #expect(TextSize.allCases.map(PillMetrics.fontSize) == [12, 13, 14, 15])
        #expect(TextSize.allCases.map(PillMetrics.glyph) == [16, 16, 17.6, 19])
        #expect(TextSize.allCases.map { PillMetrics.maxWidth($0, expanded: false) } == [400, 400, 430, 450])
        #expect(TextSize.allCases.map { PillMetrics.maxWidth($0, expanded: true) } == [520, 520, 550, 570])
        // The widest hovered pill and the tallest one still fit the fixed panel.
        for size in TextSize.allCases {
            #expect(PillMetrics.maxWidth(size, expanded: true) <= PillMetrics.panelSize.width, "\(size)")
            #expect(PillMetrics.height(size) <= PillMetrics.panelSize.height, "\(size)")
            #expect(PillMetrics.hum(size) >= HumGrid.smallestSize, "\(size)")
            #expect(PillMetrics.control(size) + 2 <= PillMetrics.height(size), "\(size): the ✕'s hit area")
        }
    }

    @Test func reduceMotionComesFromTheRingsKnobOrTheSystem() {
        #expect(PillMotion.reduces(.reduced, system: false))
        #expect(PillMotion.reduces(.system, system: true))
        #expect(!PillMotion.reduces(.system, system: false))
        #expect(!PillMotion.reduces(.frozen, system: true))
        #expect(!PillMotion.animates(.frozen, system: false))
        #expect(!PillMotion.animates(.reduced, system: false))
        #expect(PillMotion.animates(.system, system: false))
    }

    /// Under `LintelRingMotion.reduced` every ring the pill draws is the Reduce Motion look: nothing turns or breathes
    /// and the working ring is the static part ring with its track.
    @Test func underReducedMotionNoRingOfThePillMoves() throws {
        for glyph in [PillGlyph.live(dot: true), .live(dot: false), .working(dot: true), .working(dot: false)] {
            for badge in [false, true] {
                let ring = try #require(glyph.ring(badge: badge))
                let reduce = PillMotion.reduces(.reduced, system: false)
                let look = LintelRingAppearance(state: ring.state, mark: ring.mark, reduceMotion: reduce)
                #expect(!look.animates, "\(glyph) badge \(badge)")
            }
        }
        let working = LintelRingAppearance(
            state: .processing(progress: nil), mark: .meeting, reduceMotion: PillMotion.reduces(.reduced, system: false)
        )
        #expect(working.showsTrack && working.sweep == LintelRingAppearance.reducedIndeterminateSweep)
    }

    @Test func theWaveFollowsTheLevelAndStaysFlatUnderReduceMotion() {
        let quiet = PillWave.height(level: 0, profile: 1, reduced: false)
        let loud = PillWave.height(level: 1, profile: 1, reduced: false)
        #expect(loud > quiet && loud <= PillWave.maxHeight)
        let flat = PillWave.profile.map { PillWave.height(level: 0.8, profile: $0, reduced: true) }
        #expect(Set(flat).count == 1)
        #expect(PillWave.height(level: .nan, profile: 1, reduced: false) == quiet)
        #expect(PillWave.height(level: 7, profile: 1, reduced: false) == loud)
    }
}

/// The pill drawn: it hugs its content, never grows past the width limit, never wraps, and its rings follow the motion
/// it is given.
@MainActor
@Suite(.serialized)
struct LintelPillLayoutTests {
    private func size(
        _ content: PillContent, _ textSize: TextSize = .medium, expanded: Bool = false
    ) -> CGSize {
        let host = NSHostingView(
            rootView: LintelPill(content, expanded: expanded).lintelTextSize(textSize)
                .environment(\.lintelRingMotion, .frozen))
        return host.fittingSize
    }

    private static let long = PillContent(
        glyph: .attention,
        text: String(repeating: "A very long line that would never fit ", count: 4),
        action: PillAction(id: "fix", title: "Fix"),
        close: PillClose(id: "dismiss", accessibilityName: "Dismiss"),
        accessibilityLabel: "long")

    @Test func aLongLineIsShortenedAtTheWidthLimitAndStaysOneLine() {
        for textSize in TextSize.allCases {
            let drawn = size(Self.long, textSize)
            #expect(drawn.width <= PillMetrics.maxWidth(textSize, expanded: false) + 0.5, "\(textSize)")
            // A shortened line ends on a whole glyph, so the pill may stop a few points short of the limit.
            #expect(drawn.width >= PillMetrics.maxWidth(textSize, expanded: false) - 30, "\(textSize): \(drawn.width)")
            #expect(abs(drawn.height - PillMetrics.height(textSize)) < 0.5, "\(textSize): \(drawn.height)")
        }
    }

    /// "Transcribing" hovered is "Transcribing, 3 left", not one after the other.
    @Test func theHoverTextTakesTheLinesPlace() {
        var both = PillContent(glyph: .working(dot: true), text: "Transcribing", accessibilityLabel: "")
        both.hoverText = "Transcribing, 3 left"
        var hoverOnly = both
        hoverOnly.text = nil
        #expect(size(both, expanded: true).width == size(hoverOnly, expanded: true).width)
        var line = both
        line.hoverText = nil
        // Not hovered, the line is drawn as without any hover text; with no hover text it stays when hovered.
        #expect(size(both).width == size(line).width)
        #expect(size(line, expanded: true).width == size(line).width)
    }

    @Test func theWaveStepsAsideForTheMetersBesideWords() {
        var content = PillContent(glyph: .live(dot: false), accessibilityLabel: "")
        content.hoverLevels = [PillLevel(name: "You", level: 0.5)]
        var wordsAlone = content
        content.live = [.words("Tell people you are recording"), .wave(level: 0.4)]
        wordsAlone.live = [.words("Tell people you are recording")]
        #expect(size(content, expanded: true).width == size(wordsAlone, expanded: true).width)
        #expect(size(content).width > size(wordsAlone).width)
        // Beside the time the wave stays.
        content.live = [.clock("12:34", amber: false), .wave(level: 0.4)]
        wordsAlone.live = [.clock("12:34", amber: false)]
        #expect(size(content, expanded: true).width > size(wordsAlone, expanded: true).width)
    }

    @Test func wordsInPlaceOfTheTimeAreNeverShortened() {
        var content = PillContent(glyph: .live(dot: false), accessibilityLabel: "")
        content.live = [.words("Tell people you are recording")]
        let drawn = size(content).width
        content.live = [.words("Tell people you are recording, all of them, before anything is said")]
        #expect(size(content).width > drawn)
    }

    @Test func aButtonDrawnTwiceIsOneAccessibilityAction() {
        var content = PillContent(glyph: .live(dot: true), accessibilityLabel: "")
        content.stop = PillAction(id: "stop", title: "", accessibilityName: "End recording", style: .stop)
        content.hoverActions = [PillAction(id: "stop", title: "End", accessibilityName: "End recording")]
        #expect(content.accessibilityActions.map(\.id) == ["stop"])
    }

    @Test func aShortLineHugsItsContent() {
        let saved = PillContent(glyph: .done, text: "Saved", accessibilityLabel: "Saved")
        #expect(size(saved).width < 120)
    }

    /// Leading 3, Hum 32, spacing 8, the wave of seven bars 42, trailing 13 (at M).
    @Test func theDictationPillIsAbout98PointsAndAPillWithOnlyHumACircle() {
        #expect(abs(size(PillContentTests.dictation).width - 98) <= 1, "\(size(PillContentTests.dictation))")
        for glyph in [PillGlyph.working(dot: true), .done] {
            for textSize in TextSize.allCases {
                let drawn = size(PillContent(glyph: glyph, accessibilityLabel: ""), textSize)
                let side = PillMetrics.height(textSize)
                #expect(abs(drawn.width - side) < 0.5 && abs(drawn.height - side) < 0.5, "\(glyph) \(drawn)")
            }
        }
    }

    /// Hum (3 + 32 at M), spacing 8, a 26 pt button, then 6: the ✕'s larger hit area takes no room.
    @Test func aButtonAtTheEndStandsSixPointsFromIt() {
        let stop = PillContent(glyph: .live(dot: true), stop: PillContentTests.stop, accessibilityLabel: "")
        let close = PillContent(
            glyph: .live(dot: false), close: PillClose(id: "x", accessibilityName: "Close"), accessibilityLabel: "")
        #expect(abs(size(stop).width - 75) < 0.5, "\(size(stop))")
        #expect(abs(size(close).width - 75) < 0.5, "\(size(close))")
    }

    @Test func expandingAddsTheHoverContentWithinTheWiderLimit() {
        let collapsed = size(PillContentTests.meeting)
        let expanded = size(PillContentTests.meeting, expanded: true)
        #expect(expanded.width > collapsed.width)
        #expect(expanded.width <= PillMetrics.maxWidth(.medium, expanded: true))
        // Content without hover content does not change.
        let saved = PillContent(glyph: .done, text: "Saved", accessibilityLabel: "Saved")
        #expect(size(saved, expanded: true) == size(saved))
    }

    /// The drawn pill, not only the numbers: its amber pixels are a whole 8 pt dot where `PillMetrics.dotCenter` says.
    @Test func theAmberDotIsDrawnBesideHum() throws {
        let content = PillContent(glyph: .live(dot: false), badge: true, accessibilityLabel: "")
        for textSize in TextSize.allCases {
            let host = NSHostingView(
                rootView: LintelPill(content).lintelTextSize(textSize).environment(\.lintelRingMotion, .frozen))
            host.appearance = NSAppearance(named: .aqua)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            var amber = CGRect.null
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.9,
                        color.redComponent > 0.6, (0.3...0.46).contains(color.greenComponent),
                        color.blueComponent < 0.2
                    else { continue }
                    amber = amber.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            try #require(!amber.isNull, "\(textSize): no amber pixel")
            let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
            let hum = PillMetrics.hum(textSize)
            let centre = PillMetrics.dotCenter(textSize)
            let expected = CGPoint(
                x: PillMetrics.leadingPadding(textSize) + centre.x,
                y: (PillMetrics.height(textSize) - hum) / 2 + centre.y)
            #expect(abs(amber.midX / scale - expected.x) <= 1, "\(textSize): \(amber.midX / scale) \(expected.x)")
            #expect(abs(amber.midY / scale - expected.y) <= 1, "\(textSize): \(amber.midY / scale) \(expected.y)")
            #expect(abs(amber.width / scale - PillMetrics.dotSize) <= 1.5, "\(textSize): \(amber.width / scale)")
            #expect(abs(amber.height / scale - PillMetrics.dotSize) <= 1.5, "\(textSize): \(amber.height / scale)")
        }
    }

    /// Hosts the pill in an offscreen window and hands its layer views to `check` while the window still holds them:
    /// a layer view that leaves its window drops its animations.
    private func withLayerViews<Layers: NSView>(
        _ type: Layers.Type, _ content: PillContent, motion: LintelRingMotion, check: ([Layers]) -> Void
    ) {
        withLayerViews(type, LintelPill(content), motion: motion, check: check)
    }

    private func withLayerViews<Layers: NSView>(
        _ type: Layers.Type, _ view: some View, motion: LintelRingMotion, check: ([Layers]) -> Void
    ) {
        let host = NSHostingView(rootView: view.environment(\.lintelRingMotion, motion))
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 300, height: 60), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 60)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        CATransaction.flush()
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> [Layers] {
            (view as? Layers).map { [$0] } ?? view.subviews.flatMap(find)
        }
        check(find(host))
    }

    @Test func humLeadsThePillAndUnderReducedMotionItIsStill() {
        for content in [PillContentTests.meeting, PillContent(glyph: .working(dot: true), accessibilityLabel: "")] {
            withLayerViews(HumLayerView.self, content, motion: .reduced) { still in
                #expect(still.count == 1 && still.allSatisfy { $0.runningAnimationKeys.isEmpty })
                #expect(still.first?.drawing?.pose == content.hum)
            }
            // Without Reduce Motion the same Hum moves (the system setting of the test machine is off).
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                withLayerViews(HumLayerView.self, content, motion: .system) { moving in
                    #expect(moving.count == 1 && moving.allSatisfy { !$0.runningAnimationKeys.isEmpty })
                }
            }
        }
    }

    /// A pill that gave Hum to a newer one (`lintelHumAllowed`): the ring or the sign stands in Hum's place.
    @Test func aPillWithoutHumDrawsItsOwnRingOrSignInHumsPlace() {
        func width(_ content: PillContent, allowed: Bool) -> CGFloat {
            NSHostingView(
                rootView: LintelPill(content).environment(\.lintelRingMotion, .frozen)
                    .environment(\.lintelHumAllowed, allowed)
            ).fittingSize.width
        }
        // A person's sign takes Hum's square, so nothing moves.
        let suggestion = PillContent(glyph: .person, text: "Meeting in Zoom", accessibilityLabel: "")
        #expect(abs(width(suggestion, allowed: false) - width(suggestion, allowed: true)) < 0.5)
        // A sign that stood after Hum is drawn once, in Hum's place.
        let problem = PillContent(glyph: .attention, text: "Nothing heard", accessibilityLabel: "")
        let saved = width(problem, allowed: true) - width(problem, allowed: false)
        #expect(abs(saved - PillMetrics.glyph(.medium) - PillMetrics.spacing) < 0.5, "\(saved)")
        // A live pill draws its ring, a warning one for the amber dot; no Hum is left.
        let live = PillContent(glyph: .live(dot: true), badge: true, text: "End?", accessibilityLabel: "")
        let host = LintelPill(live).environment(\.lintelHumAllowed, false)
        withLayerViews(RingLayerView.self, host, motion: .reduced) { rings in
            #expect(rings.count == 1 && rings.first?.look?.dotTone == .attention)
        }
        withLayerViews(HumLayerView.self, host, motion: .reduced) { #expect($0.isEmpty) }
    }

    @Test func theSignOfAReconnectingLineIsStillTheRing() {
        let retrying = PillContent(
            glyph: .live(dot: true), lineGlyph: .working(dot: false), text: "Reconnecting the mic…",
            accessibilityLabel: "")
        withLayerViews(RingLayerView.self, retrying, motion: .reduced) { rings in
            #expect(rings.count == 1 && rings.allSatisfy { $0.look?.animates == false })
            #expect(rings.first?.look?.sweep == LintelRingAppearance.reducedIndeterminateSweep)
        }
        // No pill without that line has a ring.
        withLayerViews(RingLayerView.self, PillContentTests.meeting, motion: .reduced) { #expect($0.isEmpty) }
    }
}

/// The pill is ONE accessibility element: the label says everything and every button is an action of that element, so
/// VoiceOver does not walk into the ring, the clock or the buttons (spec "Accessibility"). SwiftUI builds its
/// accessibility tree only for a connected client, so a unit test cannot read it; this scans the view's source for
/// the modifiers that make it so.
@Suite struct PillAccessibilitySourceScanTests {
    private func code() throws -> String {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/LintelUI/Components/LintelPill.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        return source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    @Test func thePillIsOneElementThatIgnoresItsChildren() throws {
        let code = try code()
        #expect(code.components(separatedBy: ".accessibilityElement(").count == 2, "exactly one element modifier")
        #expect(code.contains(".accessibilityElement(children: .ignore)"))
        #expect(!code.contains("children: .contain") && !code.contains("children: .combine"))
    }

    @Test func itsLabelAndActionsAreSetOnThatElement() throws {
        let code = try code()
        let element = try #require(code.range(of: ".accessibilityElement(children: .ignore)"))
        let after = code[element.upperBound...]
        #expect(after.contains(".accessibilityLabel(Text(verbatim: content.accessibilityLabel))"))
        #expect(after.contains(".accessibilityActions {"))
        #expect(after.contains("ForEach(content.accessibilityActions)"))
    }

    @Test func theScanSeesAMutation() {
        let mutated = "x.accessibilityElement(children: .contain)"
        #expect(!mutated.contains(".accessibilityElement(children: .ignore)"))
    }
}
