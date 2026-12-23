import AppKit

/// Hum on the 128 grid, for 48 pt and larger: the numbers of the brand sheet's `tools/geometry.mjs` (`POSES`). The
/// orb carries its highlight and inner light and stands on a flat ellipse.
nonisolated enum HumFullGeometry {
    static let side: CGFloat = 128

    /// `nil` for a pose this grid does not draw.
    static func elements(for pose: HumPose) -> [HumElement]? {
        switch pose {
        case .idle:
            [shadow] + orb + [eye(centerX: 50), eye(centerX: 78)]
        case .done(let showsCheck):
            [shadow] + orb + [happyEyes, smile] + (showsCheck ? check : []) + [sparkles]
        case .sleeping:
            // The orb and its closed eyes sink by 4; the z's stay.
            [shadow] + (orb + [closedEyes]).map(sunk) + [smallZ, largeZ]
        case .listening, .thinking, .error:
            nil
        }
    }

    private static var shadow: HumElement {
        HumElement(shape: .ellipse(x: 64, y: 121, radiusX: 30, radiusY: 4), tone: .ink, opacity: 0.14)
    }

    private static var orb: [HumElement] {
        [
            HumElement(shape: .circle(x: 64, y: 64, radius: 44), tone: .body),
            HumElement(shape: .circle(x: 82, y: 50, radius: 20), tone: .light, opacity: 0.13),
            HumElement(shape: .circle(x: 48, y: 84, radius: 13), tone: .light, opacity: 0.08),
            HumElement(
                shape: .outline([
                    .move(32, 54), .arc(to: CGPoint(x: 53, y: 31), radius: 34, sweep: true),
                    .arc(to: CGPoint(x: 56, y: 38), radius: 4, sweep: true),
                    .arc(to: CGPoint(x: 40, y: 56), radius: 27, sweep: false),
                    .arc(to: CGPoint(x: 32, y: 54), radius: 4, sweep: true), .close,
                ]), tone: .light, opacity: 0.55),
        ]
    }

    /// A capsule eye, 12 × 22, two units above the middle.
    private static func eye(centerX: CGFloat) -> HumElement {
        HumElement(
            shape: .bar(CGRect(x: centerX - 6, y: 51, width: 12, height: 22), radiusX: 6, radiusY: 6), tone: .on,
            role: .eye)
    }

    private static var happyEyes: HumElement {
        HumElement(
            shape: .outline([
                .move(43, 65), .quad(control: CGPoint(x: 50, y: 56), to: CGPoint(x: 57, y: 65)),
                .move(71, 65), .quad(control: CGPoint(x: 78, y: 56), to: CGPoint(x: 85, y: 65)),
            ]), tone: .on, paint: .stroke(width: 5))
    }

    private static var smile: HumElement {
        HumElement(
            shape: .outline([.move(58, 81), .quad(control: CGPoint(x: 64, y: 86), to: CGPoint(x: 70, y: 81))]),
            tone: .on, paint: .stroke(width: 5))
    }

    /// The badge with its ✓.
    private static var check: [HumElement] {
        [
            HumElement(shape: .circle(x: 101, y: 98, radius: 12), tone: .ink),
            HumElement(
                shape: .outline([.move(95.5, 98), .line(99.5, 102), .line(107, 94.5)]), tone: .page,
                paint: .stroke(width: 3.5)),
        ]
    }

    private static var sparkles: HumElement {
        HumElement(
            shape: .outline(
                [
                    .move(18, 18), .line(20.2, 23.8), .line(26, 26), .line(20.2, 28.2), .line(18, 34),
                    .line(15.8, 28.2), .line(10, 26), .line(15.8, 23.8), .close,
                ] + smallStar(x: 110, y: 12.5) + smallStar(x: 10, y: 74.5)), tone: .body)
    }

    /// A four-point star 11 wide and high, from its top point.
    private static func smallStar(x: CGFloat, y: CGFloat) -> [HumStep] {
        [
            .move(x, y), .line(x + 1.5, y + 4), .line(x + 5.5, y + 5.5), .line(x + 1.5, y + 7), .line(x, y + 11),
            .line(x - 1.5, y + 7), .line(x - 5.5, y + 5.5), .line(x - 1.5, y + 4), .close,
        ]
    }

    private static var closedEyes: HumElement {
        HumElement(
            shape: .outline([
                .move(43, 68), .quad(control: CGPoint(x: 50, y: 74), to: CGPoint(x: 57, y: 68)),
                .move(71, 68), .quad(control: CGPoint(x: 78, y: 74), to: CGPoint(x: 85, y: 68)),
            ]), tone: .on, paint: .stroke(width: 5))
    }

    private static var smallZ: HumElement {
        HumElement(
            shape: .outline([.move(100, 30), .line(107, 30), .line(100, 38), .line(107, 38)]), tone: .quiet,
            paint: .stroke(width: 3))
    }

    private static var largeZ: HumElement {
        HumElement(
            shape: .outline([.move(110, 8), .line(119, 8), .line(110, 19), .line(119, 19)]), tone: .quiet,
            paint: .stroke(width: 3.5))
    }

    private static func sunk(_ element: HumElement) -> HumElement {
        var element = element
        element.transform = CGAffineTransform(translationX: 0, y: 4)
        return element
    }
}
