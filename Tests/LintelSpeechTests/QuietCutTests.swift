import Testing

@testable import LintelSpeech

/// Where speech longer than the model's window is cut, on an artificial signal: loud samples, with silences.
@Suite struct QuietCutTests {
    private let second = 16_000
    private var cut: QuietCut {
        QuietCut(longest: 14 * second, search: 4 * second, quiet: second / 5, step: second / 100)
    }

    /// `seconds` of loud signal with 0 in every one of `silences`.
    private func signal(_ seconds: Int, silences: [Range<Int>] = []) -> [Float] {
        var samples = [Float](repeating: 0.25, count: seconds * second)
        for silence in silences {
            for index in silence { samples[index] = 0 }
        }
        return samples
    }

    private func silence(at seconds: Double, ms: Int) -> Range<Int> {
        let start = Int(seconds * Double(second))
        return start..<(start + ms * second / 1000)
    }

    private func pieces(of samples: [Float], in range: Range<Int>? = nil) -> [Range<Int>] {
        cut.pieces(of: range ?? 0..<samples.count, in: samples)
    }

    @Test func theCutLandsInTheMiddleOfASilenceOfTwoHundredMilliseconds() {
        let quiet = silence(at: 11.5, ms: 200)
        let cuts = pieces(of: signal(20, silences: [quiet]))
        #expect(cuts == [0..<(quiet.lowerBound + 1_600), (quiet.lowerBound + 1_600)..<(20 * second)])
    }

    @Test func aShorterGapAsInsideAWordDoesNotWinOverAPause() {
        let pause = silence(at: 11, ms: 200)
        let gap = silence(at: 13, ms: 80)
        #expect(pieces(of: signal(20, silences: [pause, gap])).first?.upperBound == pause.lowerBound + 1_600)
    }

    @Test func ofEquallyQuietPlacesTheLatestIsTaken() {
        let pauses = [silence(at: 10.5, ms: 200), silence(at: 13, ms: 200)]
        #expect(pieces(of: signal(20, silences: pauses)).first?.upperBound == pauses[1].lowerBound + 1_600)
    }

    @Test func aSilenceBeforeTheSearchedPartIsLeftAlone() {
        let early = silence(at: 5, ms: 200)
        let first = pieces(of: signal(20, silences: [early])).first
        #expect(first?.upperBound ?? 0 >= 10 * second)
    }

    @Test func withNoQuietPlaceThePiecesStillTouchAndRepeatNothing() {
        let range = 7..<(60 * second + 7)
        let cuts = pieces(of: signal(61), in: range)
        #expect(cuts.first?.lowerBound == range.lowerBound && cuts.last?.upperBound == range.upperBound)
        #expect(zip(cuts, cuts.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        #expect(cuts.allSatisfy { !$0.isEmpty && $0.count <= 14 * second })
        #expect(cuts.dropLast().allSatisfy { $0.count >= 10 * second })
    }

    @Test func onlyAStretchLongerThanTheWindowIsCut() {
        let samples = signal(15)
        #expect(pieces(of: samples, in: 0..<(14 * second)) == [0..<(14 * second)])
        #expect(pieces(of: samples, in: 0..<(14 * second + 1)).count == 2)
        #expect(pieces(of: samples, in: 0..<0).isEmpty)
    }

    @Test func samplesAsIntegersAreCutInTheSamePlaces() {
        let quiet = silence(at: 11.5, ms: 200)
        let floats = signal(30, silences: [quiet])
        let integers = floats.map { Int16($0 * 32_000) }
        #expect(cut.pieces(of: 0..<integers.count, in: integers) == pieces(of: floats))
    }

    @Test func thePlaceInAPartOfARecordingIsCountedFromItsStart() {
        let quiet = silence(at: 11.5, ms: 200)
        let samples = signal(20, silences: [quiet])
        let from = 10 * second
        #expect(cut.point(in: samples[from..<(14 * second)]) == quiet.lowerBound - from + 1_600)
        #expect(cut.point(in: samples[0..<100]) == 100)
    }

    /// Lengths that make no sense still give pieces that touch and end.
    @Test func oddLengthsNeitherLoopNorTrap() {
        let odd = QuietCut(longest: 10, search: 50, quiet: 30, step: 0)
        let samples = [Float](repeating: 1, count: 35)
        let cuts = odd.pieces(of: 0..<35, in: samples)
        #expect(cuts.map(\.count).reduce(0, +) == 35 && cuts.allSatisfy { !$0.isEmpty && $0.count <= 10 })
    }
}
