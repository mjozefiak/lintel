import AppKit
import SwiftUI
import Testing

@testable import LintelUI

/// The layers: each motion is a layer animation on the right shapes, and none runs under Reduce Motion, in a still
/// picture or outside a window.
@MainActor @Suite struct HumLayerTests {
    private let poses: [HumPose] = [
        .idle, .listening, .thinking, .done(showsCheck: true), .done(showsCheck: false), .error, .sleeping,
    ]

    private func window() -> NSWindow {
        NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 38, height: 38), styleMask: [.borderless], backing: .buffered,
            defer: true)
    }

    private func layerView(_ pose: HumPose, size: CGFloat = 38, moves: Bool = true) -> HumLayerView {
        let view = HumLayerView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        view.configure(drawing: HumDrawing(pose: pose, size: size), moves: moves)
        view.layout()
        return view
    }

    private func hosted(_ pose: HumPose, moves: Bool = true) -> (HumLayerView, NSWindow) {
        let window = window()
        let view = layerView(pose, moves: moves)
        window.contentView = view
        return (view, window)
    }

    private func expectedLoops(_ pose: HumPose) -> Set<String> {
        switch pose {
        case .idle: [HumLayerView.blinkKey]
        case .listening: [HumLayerView.breatheKey]
        case .thinking: [HumLayerView.turnKey]
        case .done, .error, .sleeping: []
        }
    }

    @Test func eachPoseRunsItsOwnLoopAndNoOther() {
        for pose in poses {
            let (view, window) = hosted(pose)
            #expect(view.runningAnimationKeys == expectedLoops(pose), "\(pose)")
            #expect(view.shapeLayers.count == HumDrawing(pose: pose, size: 38).elements.count, "\(pose)")
            withExtendedLifetime(window) {}
        }
    }

    @Test func theTurnTheBreathAndTheBlinkHaveTheSpecsTimes() throws {
        let (thinking, window1) = hosted(.thinking)
        let turn = try #require(thinking.shapeLayers.compactMap { $0.animation(forKey: HumLayerView.turnKey) }.first)
        #expect(turn.duration == 1.1 && turn.repeatCount == .infinity)
        // Layers are y-up, so one turn clockwise on screen is a negative angle.
        let end = try #require((turn as? CABasicAnimation)?.toValue as? NSNumber)
        #expect(end.doubleValue == -2 * .pi)
        let (listening, window2) = hosted(.listening)
        let breathe = try #require(
            listening.shapeLayers.compactMap { $0.animation(forKey: HumLayerView.breatheKey) as? CABasicAnimation }
                .first)
        #expect(breathe.keyPath == "opacity" && breathe.duration == 2 && breathe.autoreverses, "4 s in and out")
        let low = try #require(breathe.toValue as? NSNumber)
        #expect(low.floatValue == 0.45, "the halo dims and stays visible")
        let (idle, window3) = hosted(.idle)
        let blinks = idle.shapeLayers.compactMap { $0.animation(forKey: HumLayerView.blinkKey) }
        #expect(blinks.count == 2 && blinks.allSatisfy { $0.duration == 5.5 }, "both eyes")
        // Each eye shuts around its own middle.
        for layer in idle.shapeLayers where layer.animation(forKey: HumLayerView.blinkKey) != nil {
            #expect(layer.bounds.width < 8 && layer.bounds.height < 10, "\(layer.bounds)")
        }
        withExtendedLifetime((window1, window2, window3)) {}
    }

    @Test func nothingRunsInAStillPicture() {
        for pose in poses {
            let (view, window) = hosted(pose, moves: false)
            #expect(view.runningAnimationKeys.isEmpty, "\(pose)")
            withExtendedLifetime(window) {}
        }
    }

    @Test func nothingRunsOutsideAWindowAndTheLoopComesBackWithIt() {
        for pose in poses {
            #expect(layerView(pose).runningAnimationKeys.isEmpty, "\(pose) without a window")
        }
        let (view, window) = hosted(.thinking)
        window.contentView = NSView()
        view.removeFromSuperview()
        #expect(view.runningAnimationKeys.isEmpty, "left the window")
        let other = self.window()
        other.contentView = view
        #expect(view.runningAnimationKeys == [HumLayerView.turnKey])
        withExtendedLifetime((window, other)) {}
    }

    @Test func aChangeOfFaceCrossFadesOnlyWhereHumMoves() throws {
        let (view, window) = hosted(.listening)
        #expect(view.faceTransition == nil, "the first face appears at once")
        view.configure(drawing: HumDrawing(pose: .thinking, size: 38), moves: true)
        let fade = try #require(view.faceTransition)
        #expect(fade.duration == 0.15 && fade.type == .fade)
        #expect(view.runningAnimationKeys == [HumLayerView.faceKey, HumLayerView.turnKey])

        // Reduce Motion comes on: the fade and the loop stop, and the next face comes at once.
        view.configure(drawing: HumDrawing(pose: .thinking, size: 38), moves: false)
        #expect(view.runningAnimationKeys.isEmpty)
        view.configure(drawing: HumDrawing(pose: .error, size: 38), moves: false)
        #expect(view.runningAnimationKeys.isEmpty)
        #expect(view.shapeLayers.count == HumDrawing(pose: .error, size: 38).elements.count)

        let detached = layerView(.idle)
        detached.configure(drawing: HumDrawing(pose: .done(showsCheck: true), size: 38), moves: true)
        #expect(detached.runningAnimationKeys.isEmpty, "no fade outside a window")
        withExtendedLifetime(window) {}
    }

    /// A layout pass, a theme change or a new size on the same grid must not start the loop from zero again.
    @Test func aLayoutPassOrAThemeChangeDoesNotRestartTheLoop() {
        let (view, window) = hosted(.thinking)
        let restarts = view.animationRestarts
        view.layout()
        view.viewDidChangeEffectiveAppearance()
        view.configure(drawing: HumDrawing(pose: .thinking, size: 32), moves: true)
        #expect(view.animationRestarts == restarts)
        #expect(view.runningAnimationKeys == [HumLayerView.turnKey])
        withExtendedLifetime(window) {}
    }

    private func layerViews(in view: NSView) -> [HumLayerView] {
        (view as? HumLayerView).map { [$0] } ?? view.subviews.flatMap(layerViews(in:))
    }

    private func hostedSwiftUI(_ view: some View) async throws -> (HumLayerView, NSWindow) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 120), styleMask: [.borderless], backing: .buffered,
            defer: true)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (try #require(layerViews(in: host).first), window)
    }

    /// `_accessibilityReduceMotion` is SwiftUI's settable twin of `accessibilityReduceMotion`, so these tests do not
    /// depend on how this Mac is set.
    private func thinking(motion: LintelRingMotion, systemReduces: Bool) -> some View {
        HumView(.thinking, size: 38)
            .environment(\.lintelRingMotion, motion)
            .environment(\._accessibilityReduceMotion, systemReduces)
    }

    /// `lintelRingMotion` reaches the layers: the same knob that stops the ring stops Hum.
    @Test func theMotionKnobOfTheRingStopsHum() async throws {
        for motion in [LintelRingMotion.reduced, .frozen] {
            let (view, window) = try await hostedSwiftUI(thinking(motion: motion, systemReduces: false))
            #expect(view.runningAnimationKeys.isEmpty, "\(motion)")
            withExtendedLifetime(window) {}
        }
    }

    @Test func theSystemsReduceMotionStopsHum() async throws {
        let (moving, window1) = try await hostedSwiftUI(thinking(motion: .system, systemReduces: false))
        #expect(moving.runningAnimationKeys == [HumLayerView.turnKey])
        let (still, window2) = try await hostedSwiftUI(thinking(motion: .system, systemReduces: true))
        #expect(still.runningAnimationKeys.isEmpty)
        withExtendedLifetime((window1, window2)) {}
    }

    @Test func theViewIsASquareOfItsSizeAndNeverSmallerThan32() {
        for (asked, side) in [(16, 32), (32, 32), (38, 38), (112, 112)] as [(CGFloat, CGFloat)] {
            let host = NSHostingView(rootView: HumView(.idle, size: asked).fixedSize())
            #expect(host.fittingSize == CGSize(width: side, height: side), "\(asked)")
        }
    }
}

/// Hum is decoration only, so it is always hidden from VoiceOver: the text beside it says what it shows. SwiftUI
/// builds its accessibility tree only for a connected client, so this scans the view's source, like the pill's test.
@Suite struct HumAccessibilitySourceScanTests {
    private func hides(_ source: String) -> Bool {
        let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        let labels = [".accessibilityLabel", ".accessibilityElement", ".accessibilityAddTraits", ".accessibilityValue"]
        return code.contains(".accessibilityHidden(true)") && !labels.contains(where: code.contains)
    }

    @Test func theViewIsHiddenAndCarriesNoLabel() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/LintelUI/Brand/HumView.swift")
        #expect(hides(try String(contentsOf: url, encoding: .utf8)))
    }

    @Test func theScanSeesAMutation() {
        #expect(hides("x.accessibilityHidden(true)"))
        #expect(!hides("x.frame(width: 32)"))
        #expect(!hides("x.accessibilityHidden(true).accessibilityLabel(\"Hum\")"))
    }
}
