import CoreGraphics
import Testing

@testable import LintelUI

/// Hum's shapes against the numbers of the brand sheet (`docs/brand/hum/tools/geometry.mjs` of the website
/// repository), written out here so a changed number in the app fails a test.
@Suite struct HumSmallGeometryTests {
    private func elements(_ pose: HumPose) throws -> [HumElement] {
        try #require(HumSmallGeometry.elements(for: pose), "\(pose)")
    }

    private let orb = HumElement(shape: .circle(x: 16, y: 16, radius: 11), tone: .body)

    private func eye(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat) -> HumElement {
        HumElement(
            shape: .bar(CGRect(x: x, y: y, width: width, height: height), radiusX: radius, radiusY: radius),
            tone: .on, role: .eye)
    }

    @Test func idleIsTheOrbWithTwoBarEyes() throws {
        #expect(try elements(.idle) == [orb, eye(10, 12, 3, 6, radius: 1.5), eye(19, 12, 3, 6, radius: 1.5)])
    }

    @Test func listeningHasWiderEyesAndOneRipple() throws {
        let ripple = HumElement(
            shape: .circle(x: 16, y: 16, radius: 14), tone: .body, paint: .stroke(width: 2), opacity: 0.55,
            role: .halo)
        #expect(try elements(.listening) == [ripple, orb, eye(9, 12, 4, 6, radius: 2), eye(19, 12, 4, 6, radius: 2)])
    }

    @Test func thinkingLooksUpBehindAHalfRing() throws {
        let arc = HumElement(
            shape: .ringArc(x: 16, y: 16, radius: 14, start: -105, span: 180), tone: .ink, paint: .stroke(width: 2),
            role: .workingArc)
        #expect(try elements(.thinking) == [arc, orb, eye(12, 9, 3, 6, radius: 1.5), eye(21, 11, 3, 3, radius: 1.5)])
    }

    @Test func doneHasHappyEyesAndTheCheckOnlyWhenAsked() throws {
        let happy = HumElement(
            shape: .outline([
                .move(10, 17), .line(10, 16), .arc(to: CGPoint(x: 14, y: 16), radius: 2, sweep: true), .line(14, 17),
                .move(18, 17), .line(18, 16), .arc(to: CGPoint(x: 22, y: 16), radius: 2, sweep: true), .line(22, 17),
            ]), tone: .on, paint: .stroke(width: 2))
        let badge = HumElement(shape: .circle(x: 26, y: 25, radius: 5), tone: .ink)
        let check = HumElement(
            shape: .outline([.move(23.75, 25), .line(25.5, 26.75), .line(28.5, 23.25)]), tone: .page,
            paint: .stroke(width: 1.75))
        #expect(try elements(.done(showsCheck: false)) == [orb, happy])
        #expect(try elements(.done(showsCheck: true)) == [orb, happy, badge, check])
    }

    @Test func errorIsAnOpenRingAroundATiltedDazedFace() throws {
        let error = try elements(.error)
        let arc = try #require(error.first)
        #expect(
            arc.shape == .ringArc(x: 16, y: 16, radius: 14, start: -75, span: 66.7 * 3.6) && arc.tone == .error
                && arc.paint == .stroke(width: 2) && arc.transform == .identity)
        let mouth = HumStep.quad(control: CGPoint(x: 14, y: 19), to: CGPoint(x: 16, y: 21))
        let second = HumStep.quad(control: CGPoint(x: 18, y: 23), to: CGPoint(x: 20, y: 21))
        #expect(
            error.dropFirst().map(\.shape) == [
                .circle(x: 16, y: 16, radius: 11), .circle(x: 12, y: 15, radius: 1.75),
                .circle(x: 20, y: 15, radius: 1.25), .outline([.move(12, 21), mouth, second]),
            ])
        // `rotate(-10 16 16)`: the centre stays, a point to the right of it goes up.
        for element in error.dropFirst() {
            #expect(element.transform == HumSmallGeometry.tilt)
        }
        let centre = CGPoint(x: 16, y: 16).applying(HumSmallGeometry.tilt)
        let right = CGPoint(x: 26, y: 16).applying(HumSmallGeometry.tilt)
        #expect(abs(centre.x - 16) < 0.001 && abs(centre.y - 16) < 0.001)
        #expect(abs(right.x - 25.848) < 0.001 && abs(right.y - 14.2635) < 0.001)
    }

    @Test func thisGridHasNoSleepingFace() {
        #expect(HumSmallGeometry.elements(for: .sleeping) == nil)
    }

    @Test func theArcsAreOpenWhereTheBrandSheetCutsThem() throws {
        func covers(_ pose: HumPose, degrees: Double) throws -> Bool {
            let arc = try #require(try elements(pose).first)
            let line = arc.path.copy(strokingWithWidth: 1, lineCap: .butt, lineJoin: .round, miterLimit: 1)
            return line.contains(
                CGPoint(x: 16 + 14 * cos(degrees * .pi / 180), y: 16 + 14 * sin(degrees * .pi / 180)))
        }
        // The error ring is cut for 120 degrees around the upper left (225).
        #expect(try !covers(.error, degrees: 225) && !covers(.error, degrees: 175) && !covers(.error, degrees: 275))
        #expect(try covers(.error, degrees: 45) && covers(.error, degrees: 160) && covers(.error, degrees: 290))
        // The working half ring runs from just left of the top, through the right, to just right of the bottom.
        #expect(try covers(.thinking, degrees: -90) && covers(.thinking, degrees: 0) && covers(.thinking, degrees: 60))
        #expect(try !covers(.thinking, degrees: 90) && !covers(.thinking, degrees: 180))
    }

    /// An SVG arc comes out on the side the brand sheet draws it: the happy eyes arch upwards.
    @Test func theHappyEyesArchUpwards() throws {
        let bounds = try #require(try elements(.done(showsCheck: false)).last).path.boundingBoxOfPath
        #expect(abs(bounds.minY - 14) < 0.01 && abs(bounds.maxY - 17) < 0.01, "\(bounds)")
        #expect(abs(bounds.minX - 10) < 0.01 && abs(bounds.maxX - 22) < 0.01, "\(bounds)")
    }
}

@Suite struct HumFullGeometryTests {
    private func elements(_ pose: HumPose) throws -> [HumElement] {
        try #require(HumFullGeometry.elements(for: pose), "\(pose)")
    }

    private let shadow = HumElement(
        shape: .ellipse(x: 64, y: 121, radiusX: 30, radiusY: 4), tone: .ink, opacity: 0.14)

    private func eye(_ x: CGFloat) -> HumElement {
        HumElement(
            shape: .bar(CGRect(x: x, y: 51, width: 12, height: 22), radiusX: 6, radiusY: 6), tone: .on, role: .eye)
    }

    @Test func idleIsTheShadowTheOrbWithItsLightsAndTwoCapsuleEyes() throws {
        let idle = try elements(.idle)
        #expect(idle.count == 7)
        #expect(idle[0] == shadow)
        #expect(idle[1] == HumElement(shape: .circle(x: 64, y: 64, radius: 44), tone: .body))
        #expect(idle[2] == HumElement(shape: .circle(x: 82, y: 50, radius: 20), tone: .light, opacity: 0.13))
        #expect(idle[3] == HumElement(shape: .circle(x: 48, y: 84, radius: 13), tone: .light, opacity: 0.08))
        #expect(idle[4].tone == .light && idle[4].opacity == 0.55)
        // Centred at x 50 and 78, y 62.
        #expect(Array(idle.suffix(2)) == [eye(44), eye(72)])
        let highlight = idle[4].path.boundingBoxOfPath
        #expect(abs(highlight.minX - 32) < 0.5 && abs(highlight.minY - 31) < 0.5, "\(highlight)")
        // The round lower end of the crescent: radius 4 grows to half its chord (4.12) around (36, 55).
        #expect(abs(highlight.maxX - 57) < 1.5 && abs(highlight.maxY - 59.12) < 0.1, "\(highlight)")
    }

    @Test func doneSmilesSparklesAndHasTheCheckOnlyWhenAsked() throws {
        let with = try elements(.done(showsCheck: true))
        let without = try elements(.done(showsCheck: false))
        let badge = HumElement(shape: .circle(x: 101, y: 98, radius: 12), tone: .ink)
        let check = HumElement(
            shape: .outline([.move(95.5, 98), .line(99.5, 102), .line(107, 94.5)]), tone: .page,
            paint: .stroke(width: 3.5))
        #expect(with.filter { !without.contains($0) } == [badge, check])
        #expect(without.allSatisfy(with.contains))
        #expect(without.count == 8 && with.count == 10)
        // Shadow, orb (four shapes), happy eyes, smile, sparkles.
        #expect(without[5].paint == .stroke(width: 5) && without[6].paint == .stroke(width: 5))
        #expect(without[7].tone == .body && without[7].paint == .fill)
        let sparkles = without[7].path.boundingBoxOfPath
        #expect(abs(sparkles.minX - 4.5) < 0.01 && abs(sparkles.maxX - 115.5) < 0.01, "\(sparkles)")
        #expect(abs(sparkles.minY - 12.5) < 0.01 && abs(sparkles.maxY - 85.5) < 0.01, "\(sparkles)")
    }

    @Test func sleepingSinksTheOrbByFourAndKeepsTheShadowAndTheZs() throws {
        let sleeping = try elements(.sleeping)
        #expect(sleeping.count == 8 && sleeping[0] == shadow)
        for element in sleeping[1...5] {
            #expect(element.transform == CGAffineTransform(translationX: 0, y: 4))
        }
        #expect(sleeping[5].paint == .stroke(width: 5) && sleeping[5].tone == .on)
        #expect(
            sleeping[6].shape == .outline([.move(100, 30), .line(107, 30), .line(100, 38), .line(107, 38)])
                && sleeping[6].paint == .stroke(width: 3))
        #expect(
            sleeping[7].shape == .outline([.move(110, 8), .line(119, 8), .line(110, 19), .line(119, 19)])
                && sleeping[7].paint == .stroke(width: 3.5))
        #expect(sleeping.suffix(2).allSatisfy { $0.tone == .quiet && $0.transform == .identity })
    }

    /// Every curve number for number: a box cannot see an arc bent the other way or a moved smile.
    @Test func theFullOutlinesAreTheBrandSheetsNumbers() throws {
        func stroke(_ steps: [HumStep], width: CGFloat = 5) -> HumElement {
            HumElement(shape: .outline(steps), tone: .on, paint: .stroke(width: width))
        }
        let highlight = HumElement(
            shape: .outline([
                .move(32, 54), .arc(to: CGPoint(x: 53, y: 31), radius: 34, sweep: true),
                .arc(to: CGPoint(x: 56, y: 38), radius: 4, sweep: true),
                .arc(to: CGPoint(x: 40, y: 56), radius: 27, sweep: false),
                .arc(to: CGPoint(x: 32, y: 54), radius: 4, sweep: true), .close,
            ]), tone: .light, opacity: 0.55)
        let happy = stroke([
            .move(43, 65), .quad(control: CGPoint(x: 50, y: 56), to: CGPoint(x: 57, y: 65)),
            .move(71, 65), .quad(control: CGPoint(x: 78, y: 56), to: CGPoint(x: 85, y: 65)),
        ])
        let smile = stroke([.move(58, 81), .quad(control: CGPoint(x: 64, y: 86), to: CGPoint(x: 70, y: 81))])
        let sparkles = HumElement(
            shape: .outline([
                .move(18, 18), .line(20.2, 23.8), .line(26, 26), .line(20.2, 28.2), .line(18, 34),
                .line(15.8, 28.2), .line(10, 26), .line(15.8, 23.8), .close,
                .move(110, 12.5), .line(111.5, 16.5), .line(115.5, 18), .line(111.5, 19.5), .line(110, 23.5),
                .line(108.5, 19.5), .line(104.5, 18), .line(108.5, 16.5), .close,
                .move(10, 74.5), .line(11.5, 78.5), .line(15.5, 80), .line(11.5, 81.5), .line(10, 85.5),
                .line(8.5, 81.5), .line(4.5, 80), .line(8.5, 78.5), .close,
            ]), tone: .body)
        var closed = stroke([
            .move(43, 68), .quad(control: CGPoint(x: 50, y: 74), to: CGPoint(x: 57, y: 68)),
            .move(71, 68), .quad(control: CGPoint(x: 78, y: 74), to: CGPoint(x: 85, y: 68)),
        ])
        closed.transform = CGAffineTransform(translationX: 0, y: 4)

        #expect(try elements(.idle)[4] == highlight)
        let done = try elements(.done(showsCheck: false))
        #expect(done[5] == happy)
        #expect(done[6] == smile)
        #expect(done[7] == sparkles)
        #expect(try elements(.sleeping)[5] == closed)
    }

    @Test func thisGridDrawsOnlyIdleDoneAndSleeping() {
        for pose in [HumPose.listening, .thinking, .error] {
            #expect(HumFullGeometry.elements(for: pose) == nil, "\(pose)")
        }
    }
}

@Suite struct HumDrawingTests {
    private let poses: [HumPose] = [
        .idle, .listening, .thinking, .done(showsCheck: true), .done(showsCheck: false), .error, .sleeping,
    ]

    @Test func humIsNeverSmallerThan32Points() {
        for size in [-10, 0, 1, 16, 31.9, CGFloat.nan, .infinity] {
            #expect(HumDrawing(pose: .idle, size: size).size == 32, "\(size)")
        }
        #expect(HumDrawing(pose: .idle, size: 32).size == 32)
        #expect(HumDrawing(pose: .idle, size: 38).size == 38)
    }

    @Test func theFullDrawingStartsAt48Points() {
        #expect(HumDrawing(pose: .idle, size: 32).grid == .small)
        #expect(HumDrawing(pose: .idle, size: 47).grid == .small)
        #expect(HumDrawing(pose: .idle, size: 48).grid == .full)
        #expect(HumDrawing(pose: .idle, size: 112).grid == .full)
    }

    /// A pose that the grid of the size lacks is scaled from the other one: nothing is invented.
    @Test func everyPoseHasADrawingAtEverySize() {
        for pose in poses {
            for size: CGFloat in [32, 38, 84, 112] {
                #expect(!HumDrawing(pose: pose, size: size).elements.isEmpty, "\(pose) \(size)")
            }
        }
        for pose in [HumPose.listening, .thinking, .error] {
            #expect(HumDrawing(pose: pose, size: 112).grid == .small, "\(pose)")
        }
        #expect(HumDrawing(pose: .sleeping, size: 32).grid == .full)
    }

    @Test func everyShapeStaysInsideItsGrid() {
        for pose in poses {
            for size: CGFloat in [32, 112] {
                let drawing = HumDrawing(pose: pose, size: size)
                let box = CGRect(x: 0, y: 0, width: drawing.grid.side, height: drawing.grid.side)
                for element in drawing.elements {
                    var bounds = element.path.boundingBoxOfPath
                    if case .stroke(let width) = element.paint {
                        bounds = bounds.insetBy(dx: -width / 2, dy: -width / 2)
                    }
                    #expect(box.contains(bounds), "\(pose) \(size): \(bounds)")
                }
            }
        }
    }

    @Test func onlyTheHaloBreathesTheArcTurnsAndIdleBlinks() {
        for pose in poses {
            let motion = HumMotion(pose: pose, moves: true)
            #expect(motion.haloBreathes == (pose == .listening), "\(pose)")
            #expect(motion.arcTurns == (pose == .thinking), "\(pose)")
            #expect(motion.eyesBlink == (pose == .idle), "\(pose)")
            let still = HumMotion(pose: pose, moves: false)
            #expect(!still.haloBreathes && !still.arcTurns && !still.eyesBlink, "\(pose)")
        }
    }
}
