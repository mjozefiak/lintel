import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Whether Hum may be drawn here (spec `2026-12-23-hum-pills`, "One Hum at a time"). Where it is `false`, a
    /// `HumView` keeps its place and draws nothing, so the screen never shows two and nothing moves around it.
    @Entry public var lintelHumAllowed = true
}

/// Hum, Lintel's mascot (spec `2026-12-23-hum-pills`, "Hum in SwiftUI"): a flat teal orb with a face, drawn as Core
/// Animation layers like `LintelRing`, so the motion runs on the render server. It follows `lintelRingMotion`: under
/// Reduce Motion and in a still picture nothing moves. It is decoration: always hidden from VoiceOver, so the text
/// beside it must say the same.
public struct HumView: View {
    private let pose: HumPose
    private let size: CGFloat

    @Environment(\.lintelHumAllowed) private var allowed
    @Environment(\.lintelRingMotion) private var motion
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    /// - Parameters:
    ///   - size: points, for width and height. Hum is never drawn smaller than 32 pt. The view does not follow the
    ///     text size by itself: the screen that places Hum chooses the size.
    public init(_ pose: HumPose, size: CGFloat) {
        self.pose = pose
        self.size = size
    }

    public var body: some View {
        let drawing = HumDrawing(pose: pose, size: size)
        // A `ZStack` keeps the frame when it is empty. The layers go too, so nothing animates unseen.
        ZStack {
            if allowed {
                HumLayers(drawing: drawing, moves: PillMotion.animates(motion, system: systemReduceMotion))
            }
        }
        .frame(width: drawing.size, height: drawing.size)
        .accessibilityHidden(true)
    }
}

private struct HumLayers: NSViewRepresentable {
    let drawing: HumDrawing
    let moves: Bool

    func makeNSView(context: Context) -> HumLayerView { HumLayerView() }

    func updateNSView(_ view: HumLayerView, context: Context) {
        view.configure(drawing: drawing, moves: moves)
    }
}

/// One shape layer per element of the drawing, inside one face layer that cross-fades when the pose changes.
@MainActor
final class HumLayerView: NSView {
    static let turnKey = "lintel.hum.turn"
    static let breatheKey = "lintel.hum.breathe"
    static let blinkKey = "lintel.hum.blink"
    /// Core Animation keeps a transition under this key, whatever key it is added with.
    static let faceKey = kCATransition

    private let faceLayer = CALayer()
    private(set) var shapeLayers: [CAShapeLayer] = []
    private(set) var drawing: HumDrawing?
    private var moves = true
    /// The elements `shapeLayers` were made for: the same elements keep their layers and their running animations.
    private var builtElements: [HumElement] = []
    private var appliedMotion: HumMotion?
    /// How many times the looping animations were (re)made, for tests.
    private(set) var animationRestarts = 0
    /// How many cross-fades were started, for tests: a fade itself is gone a moment after it began.
    private(set) var faceFades = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(faceLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The keys of the running animations, the cross-fade included, for tests.
    var runningAnimationKeys: Set<String> {
        var keys = Set(shapeLayers.flatMap { $0.animationKeys() ?? [] })
        keys.formUnion(faceLayer.animationKeys() ?? [])
        return keys
    }

    var faceTransition: CATransition? { faceLayer.animation(forKey: Self.faceKey) as? CATransition }

    func configure(drawing: HumDrawing, moves: Bool) {
        guard drawing != self.drawing || moves != self.moves else { return }
        let newFace = self.drawing != nil && self.drawing?.pose != drawing.pose
        self.drawing = drawing
        self.moves = moves
        if !moves || window == nil {
            faceLayer.removeAnimation(forKey: Self.faceKey)
        } else if newFace {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = HumMotion.faceSeconds
            faceLayer.add(fade, forKey: Self.faceKey)
            faceFades += 1
        }
        rebuild()
    }

    override func layout() {
        super.layout()
        rebuild()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { faceLayer.removeAnimation(forKey: Self.faceKey) }
        // A layer's animations do not survive leaving a window.
        applyAnimations()
    }

    private func rebuild() {
        guard let drawing, bounds.width > 0, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let side = min(bounds.width, bounds.height)
        faceLayer.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        if drawing.elements != builtElements {
            for shapeLayer in shapeLayers { shapeLayer.removeFromSuperlayer() }
            shapeLayers = drawing.elements.map { _ in CAShapeLayer() }
            for shapeLayer in shapeLayers { faceLayer.addSublayer(shapeLayer) }
            builtElements = drawing.elements
            appliedMotion = nil
        }
        // AppKit layers are y-up and the drawing is y-down: scale and flip once, here.
        let scale = side / drawing.grid.side
        let toLayer = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: side)
        for (element, shapeLayer) in zip(drawing.elements, shapeLayers) {
            apply(element, to: shapeLayer, toLayer: toLayer, scale: scale)
        }
        applyAnimations()
    }

    private func apply(_ element: HumElement, to layer: CAShapeLayer, toLayer: CGAffineTransform, scale: CGFloat) {
        var toLayer = toLayer
        var path = element.path.copy(using: &toLayer) ?? element.path
        var frame = faceLayer.bounds
        // An eye gets a layer of its own size, so a blink shuts it around its own middle. Everything else covers the
        // face, so the working arc turns around the centre of the orb.
        if element.role == .eye {
            frame = path.boundingBoxOfPath
            var toOrigin = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
            path = path.copy(using: &toOrigin) ?? path
        }
        layer.bounds = CGRect(origin: .zero, size: frame.size)
        layer.position = CGPoint(x: frame.midX, y: frame.midY)
        layer.path = path
        let color = cgColor(element.tone.brandColor, opacity: element.opacity)
        switch element.paint {
        case .fill:
            layer.fillColor = color
            layer.strokeColor = nil
        case .stroke(let width):
            layer.fillColor = nil
            layer.strokeColor = color
            layer.lineWidth = width * scale
            layer.lineCap = .round
            layer.lineJoin = .round
        }
    }

    private func applyAnimations() {
        guard let drawing else { return }
        let motion = HumMotion(pose: drawing.pose, moves: moves && window != nil)
        var expected: Set<String> = []
        if motion.haloBreathes { expected.insert(Self.breatheKey) }
        if motion.arcTurns { expected.insert(Self.turnKey) }
        if motion.eyesBlink { expected.insert(Self.blinkKey) }
        // A layout pass or a theme change must not start a loop from zero again.
        if motion == appliedMotion && runningAnimationKeys.subtracting([Self.faceKey]) == expected { return }
        appliedMotion = motion
        animationRestarts += 1
        for (element, layer) in zip(builtElements, shapeLayers) {
            layer.removeAllAnimations()
            switch element.role {
            case .halo where motion.haloBreathes: layer.add(Self.breathe, forKey: Self.breatheKey)
            case .workingArc where motion.arcTurns: layer.add(Self.turn, forKey: Self.turnKey)
            case .eye where motion.eyesBlink: layer.add(Self.blink, forKey: Self.blinkKey)
            case .still, .halo, .workingArc, .eye: break
            }
        }
    }

    private static var breathe: CABasicAnimation {
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 1
        breathe.toValue = HumMotion.breatheLowOpacity
        breathe.duration = HumMotion.breatheSeconds / 2
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        breathe.isRemovedOnCompletion = false
        return breathe
    }

    private static var turn: CABasicAnimation {
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        // Negative: layers are y-up, so this is the clockwise turn on screen.
        turn.toValue = -2 * Double.pi
        turn.duration = HumMotion.turnSeconds
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        return turn
    }

    private static var blink: CAKeyframeAnimation {
        let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
        blink.values = HumMotion.blinkScales
        blink.keyTimes = HumMotion.blinkKeyTimes.map { NSNumber(value: $0) }
        blink.duration = HumMotion.blinkSeconds
        blink.repeatCount = .infinity
        blink.isRemovedOnCompletion = false
        return blink
    }

    private func cgColor(_ color: NSColor, opacity: CGFloat) -> CGColor {
        var resolved = color.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        return resolved.copy(alpha: resolved.alpha * opacity) ?? resolved
    }
}
