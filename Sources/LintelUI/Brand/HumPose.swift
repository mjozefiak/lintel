import AppKit
import SwiftUI

/// What Hum, Lintel's mascot, is doing (spec `2026-12-23-hum-pills`, "Hum in SwiftUI"). The drawing comes from the
/// brand sheet of the website repository (`docs/brand/hum/HUM.md`). Of its drawings the app has, on the small 32
/// grid, `idle`, `listening`, `thinking`, `done` and `error`, and on the full 128 grid `idle`, `done` and `sleeping`.
public nonisolated enum HumPose: Equatable, Sendable {
    case idle
    case listening
    case thinking
    /// `showsCheck` draws the ✓ of the drawing; a pill with its own ✓ beside Hum leaves it out, so there are never
    /// two.
    case done(showsCheck: Bool)
    case error
    case sleeping
}

/// A colour of the drawing. Every tone is a `LintelBrand` token.
nonisolated enum HumTone: Equatable, Sendable, CaseIterable {
    /// `accent`: the orb, the ripple of `listening` and the sparkles.
    case body
    /// `onAccent`: eyes and mouth.
    case on
    /// `ink`: the working arc, the badge of `done` and the shadow.
    case ink
    /// `secondaryText`: the z's.
    case quiet
    /// `statusError`: the error arc.
    case error
    /// `windowBackground`: the ✓ in the badge.
    case page
    /// `humLight`: the highlight and the inner light of the full drawing, cream in both themes.
    case light

    /// The colour as plain sRGB (for the contrast tests): the same values `LintelBrand` draws.
    func hex(dark: Bool) -> UInt32 {
        switch self {
        case .body: dark ? BrandPalette.accentDark : BrandPalette.accentLight
        case .on: dark ? BrandPalette.onAccentDark : BrandPalette.onAccentLight
        case .ink: dark ? BrandPalette.inkDark : BrandPalette.inkLight
        case .quiet: dark ? BrandPalette.secondaryTextDark : BrandPalette.secondaryTextLight
        case .error: dark ? BrandPalette.statusErrorDark : BrandPalette.statusErrorLight
        case .page: dark ? BrandPalette.windowDark : BrandPalette.windowLight
        case .light: BrandPalette.inkDark
        }
    }

    @MainActor var brandColor: NSColor {
        switch self {
        case .body: LintelBrand.accentColor
        case .on: LintelBrand.onAccentColor
        case .ink: LintelBrand.inkColor
        case .quiet: LintelBrand.secondaryTextColor
        case .error: LintelBrand.statusErrorColor
        case .page: LintelBrand.windowBackgroundColor
        case .light: LintelBrand.humLightColor
        }
    }
}

/// One step of an outline, in the coordinates of its grid (y points down, as in the brand sheet's SVG).
nonisolated enum HumStep: Equatable, Sendable {
    case move(CGFloat, CGFloat)
    case line(CGFloat, CGFloat)
    case quad(control: CGPoint, to: CGPoint)
    /// The short circular arc to `to`; `sweep` is SVG's flag (`true`: clockwise on screen).
    case arc(to: CGPoint, radius: CGFloat, sweep: Bool)
    case close
}

/// One shape of the drawing. The elements of a pose are listed back to front.
nonisolated struct HumElement: Equatable, Sendable {
    enum Shape: Equatable, Sendable {
        case circle(x: CGFloat, y: CGFloat, radius: CGFloat)
        case ellipse(x: CGFloat, y: CGFloat, radiusX: CGFloat, radiusY: CGFloat)
        /// A rounded rectangle with elliptical corners (an eye).
        case bar(CGRect, radiusX: CGFloat, radiusY: CGFloat)
        /// Part of a circle: from `start` over `span` degrees, clockwise on screen, 0 at three o'clock.
        case ringArc(x: CGFloat, y: CGFloat, radius: CGFloat, start: Double, span: Double)
        case outline([HumStep])
    }

    enum Paint: Equatable, Sendable {
        case fill
        /// A line with round caps and joins, `width` in grid units.
        case stroke(width: CGFloat)
    }

    /// Which motion the shape takes part in (`HumMotion` says whether it runs).
    enum Role: Equatable, Sendable {
        case still
        case halo
        case workingArc
        case eye
    }

    var shape: Shape
    var tone: HumTone
    var paint: Paint = .fill
    var opacity: CGFloat = 1
    var role: Role = .still
    /// A static rotation or shift of the brand sheet, in grid coordinates.
    var transform: CGAffineTransform = .identity

    /// The outline in grid coordinates, `transform` applied.
    var path: CGPath {
        let path = CGMutablePath()
        switch shape {
        case .circle(let x, let y, let radius):
            path.addEllipse(
                in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius),
                transform: transform)
        case .ellipse(let x, let y, let radiusX, let radiusY):
            path.addEllipse(
                in: CGRect(x: x - radiusX, y: y - radiusY, width: 2 * radiusX, height: 2 * radiusY),
                transform: transform)
        case .bar(let rect, let radiusX, let radiusY):
            path.addRoundedRect(
                in: rect, cornerWidth: min(radiusX, rect.width / 2), cornerHeight: min(radiusY, rect.height / 2),
                transform: transform)
        case .ringArc(let x, let y, let radius, let start, let span):
            // `clockwise: false` is the growing angle, which is clockwise on screen with y pointing down.
            path.addArc(
                center: CGPoint(x: x, y: y), radius: radius, startAngle: start * .pi / 180,
                endAngle: (start + span) * .pi / 180, clockwise: false, transform: transform)
        case .outline(let steps):
            Self.add(steps, to: path, transform: transform)
        }
        return path
    }

    private static func add(_ steps: [HumStep], to path: CGMutablePath, transform: CGAffineTransform) {
        var current = CGPoint.zero
        for step in steps {
            switch step {
            case .move(let x, let y):
                current = CGPoint(x: x, y: y)
                path.move(to: current, transform: transform)
            case .line(let x, let y):
                current = CGPoint(x: x, y: y)
                path.addLine(to: current, transform: transform)
            case .quad(let control, let end):
                current = end
                path.addQuadCurve(to: end, control: control, transform: transform)
            case .arc(let end, let radius, let sweep):
                addArc(to: path, from: current, to: end, radius: radius, sweep: sweep, transform: transform)
                current = end
            case .close:
                path.closeSubpath()
            }
        }
    }

    /// SVG's endpoint form of a circular arc (the short one) as a centre and two angles.
    private static func addArc(
        to path: CGMutablePath, from start: CGPoint, to end: CGPoint, radius: CGFloat, sweep: Bool,
        transform: CGAffineTransform
    ) {
        let half = CGPoint(x: (start.x - end.x) / 2, y: (start.y - end.y) / 2)
        let squared = half.x * half.x + half.y * half.y
        guard squared > 0 else { return }
        // A radius too short for the chord grows to half of it, as SVG says.
        let radius = max(radius, squared.squareRoot())
        let factor = (max(0, radius * radius - squared) / squared).squareRoot() * (sweep ? 1 : -1)
        let center = CGPoint(
            x: (start.x + end.x) / 2 + factor * half.y, y: (start.y + end.y) / 2 - factor * half.x)
        path.addArc(
            center: center, radius: radius, startAngle: atan2(start.y - center.y, start.x - center.x),
            endAngle: atan2(end.y - center.y, end.x - center.x), clockwise: !sweep, transform: transform)
    }
}

/// The drawing to use: the small 32 grid from 32 to 47 pt, the full 128 grid from 48 pt.
nonisolated enum HumGrid: Equatable, Sendable {
    case small
    case full

    /// Below this Hum is not drawn: a smaller size is raised to it (the brand's 16 grid is for icons only).
    static let smallestSize: CGFloat = 32
    static let fullFromSize: CGFloat = 48

    var side: CGFloat {
        switch self {
        case .small: HumSmallGeometry.side
        case .full: HumFullGeometry.side
        }
    }
}

/// A pose at a size: the clamped size, the grid and its shapes. A pose that the app lacks on the grid of the size
/// (`sleeping` below 48 pt; `listening`, `thinking` and `error` from 48 pt) is scaled from the other grid. The brand
/// sheet does draw those (`geometry.mjs`); the spec leaves them out of this work. A screen that needs one of them
/// adds the sheet's drawing instead of showing the scaled one.
nonisolated struct HumDrawing: Equatable, Sendable {
    let pose: HumPose
    let size: CGFloat
    let grid: HumGrid
    let elements: [HumElement]

    init(pose: HumPose, size: CGFloat) {
        let size = size.isFinite ? max(size, HumGrid.smallestSize) : HumGrid.smallestSize
        let small = HumSmallGeometry.elements(for: pose)
        let full = HumFullGeometry.elements(for: pose)
        let wantsFull = size >= HumGrid.fullFromSize
        let useFull = wantsFull ? full != nil : small == nil
        self.pose = pose
        self.size = size
        self.grid = useFull ? .full : .small
        self.elements = (useFull ? full : small) ?? []
    }
}

/// What moves: the listening halo breathes, the working arc turns, the eyes blink (`idle` only). Nothing moves under
/// Reduce Motion or in a still picture. These are Core Animation layer animations, so nothing redraws per frame.
nonisolated struct HumMotion: Equatable, Sendable {
    var haloBreathes: Bool
    var arcTurns: Bool
    var eyesBlink: Bool

    /// One breath, in and out.
    static let breatheSeconds = 4.0
    static let breatheLowOpacity: Float = 0.45
    static let turnSeconds = 1.1
    static let blinkSeconds = 5.5
    /// The blink of the brand sheet: shut to a tenth at 95 % of the loop, open again at its end.
    static let blinkKeyTimes: [Double] = [0, 0.93, 0.95, 1]
    static let blinkScales: [Double] = [1, 1, 0.1, 1]
    /// The cross-fade from one face to the next.
    static let faceSeconds = 0.15

    init(pose: HumPose, moves: Bool) {
        haloBreathes = moves && pose == .listening
        arcTurns = moves && pose == .thinking
        eyesBlink = moves && pose == .idle
    }
}
