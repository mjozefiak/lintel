import AppKit

/// Hum on the 32 grid, for 32 to 47 pt: the numbers of the brand sheet's `tools/geometry.mjs` (`SMALL`). The orb
/// stays the same size in every pose, so poses swap in place.
nonisolated enum HumSmallGeometry {
    static let side: CGFloat = 32

    /// `nil` for a pose this grid does not draw.
    static func elements(for pose: HumPose) -> [HumElement]? {
        switch pose {
        case .idle:
            [orb, eye(10, 12, 3, 6), eye(19, 12, 3, 6)]
        case .listening:
            [ripple, orb, eye(9, 12, 4, 6), eye(19, 12, 4, 6)]
        case .thinking:
            // Looks up, one eye squints.
            [workingArc, orb, eye(12, 9, 3, 6), eye(21, 11, 3, 3)]
        case .done(let showsCheck):
            [orb, happyEyes] + (showsCheck ? check : [])
        case .error:
            // Dazed: an open ring in the error colour, the orb and its face tilted.
            [errorArc] + [orb, dot(12, 15, 1.75), dot(20, 15, 1.25), wavyMouth].map(tilted)
        case .sleeping:
            nil
        }
    }

    private static var orb: HumElement {
        HumElement(shape: .circle(x: 16, y: 16, radius: 11), tone: .body)
    }

    private static var ripple: HumElement {
        HumElement(
            shape: .circle(x: 16, y: 16, radius: 14), tone: .body, paint: .stroke(width: 2), opacity: 0.55,
            role: .halo)
    }

    /// Half a ring, from -105 degrees: what turns while thinking and what stands still under Reduce Motion.
    private static var workingArc: HumElement {
        HumElement(
            shape: .ringArc(x: 16, y: 16, radius: 14, start: -105, span: 180), tone: .ink, paint: .stroke(width: 2),
            role: .workingArc)
    }

    /// A 120 degree cut (33.3 of 100) centred on the upper left.
    private static var errorArc: HumElement {
        HumElement(
            shape: .ringArc(x: 16, y: 16, radius: 14, start: -75, span: 66.7 * 3.6), tone: .error,
            paint: .stroke(width: 2))
    }

    private static func eye(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> HumElement {
        let radius = min(width, height) / 2
        return HumElement(
            shape: .bar(CGRect(x: x, y: y, width: width, height: height), radiusX: radius, radiusY: radius),
            tone: .on, role: .eye)
    }

    private static func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> HumElement {
        HumElement(shape: .circle(x: x, y: y, radius: radius), tone: .on)
    }

    private static var happyEyes: HumElement {
        HumElement(
            shape: .outline([
                .move(10, 17), .line(10, 16), .arc(to: CGPoint(x: 14, y: 16), radius: 2, sweep: true), .line(14, 17),
                .move(18, 17), .line(18, 16), .arc(to: CGPoint(x: 22, y: 16), radius: 2, sweep: true), .line(22, 17),
            ]), tone: .on, paint: .stroke(width: 2))
    }

    /// The badge with its ✓.
    private static var check: [HumElement] {
        [
            HumElement(shape: .circle(x: 26, y: 25, radius: 5), tone: .ink),
            HumElement(
                shape: .outline([.move(23.75, 25), .line(25.5, 26.75), .line(28.5, 23.25)]), tone: .page,
                paint: .stroke(width: 1.75)),
        ]
    }

    private static var wavyMouth: HumElement {
        HumElement(
            shape: .outline([
                .move(12, 21), .quad(control: CGPoint(x: 14, y: 19), to: CGPoint(x: 16, y: 21)),
                .quad(control: CGPoint(x: 18, y: 23), to: CGPoint(x: 20, y: 21)),
            ]), tone: .on, paint: .stroke(width: 1.75))
    }

    /// `rotate(-10 16 16)`.
    static let tilt = CGAffineTransform(translationX: 16, y: 16).rotated(by: -10 * .pi / 180)
        .translatedBy(x: -16, y: -16)

    private static func tilted(_ element: HumElement) -> HumElement {
        var element = element
        element.transform = tilt
        return element
    }
}
