import Foundation

/// Where to cut speech longer than the speech model's window: at the quietest place near the window's end, never at
/// a fixed sample. Pure; every length is in samples, `Int16` or `Float`.
public struct QuietCut: Sendable, Equatable {
    /// The window: no piece is longer.
    public var longest: Int
    /// How far back from `longest` the quiet place is looked for, so a piece cut from a long stretch is at least
    /// `longest - search` long.
    public var search: Int
    /// The width whose energy is compared.
    public var quiet: Int
    /// How far apart the compared places are.
    public var step: Int

    public init(longest: Int, search: Int, quiet: Int, step: Int = AudioFormat.sampleRate / 100) {
        self.longest = max(1, longest)
        self.search = min(max(0, search), self.longest)
        self.quiet = max(1, quiet)
        self.step = max(1, step)
    }

    /// The middle of the quietest `quiet` samples of `samples`, counted from their start; of equally quiet places,
    /// the latest. The end of `samples` when they are shorter than that.
    public func point(in samples: some RandomAccessCollection<Float>) -> Int {
        quietest(samples.count) { start in
            samples.dropFirst(start).prefix(quiet).reduce(into: 0) { $0 += Double($1) * Double($1) }
        }
    }

    public func point(in samples: some RandomAccessCollection<Int16>) -> Int {
        quietest(samples.count) { start in
            samples.dropFirst(start).prefix(quiet).reduce(into: 0) { $0 += Double($1) * Double($1) }
        }
    }

    /// `range` of `samples` as pieces that touch: no sample is left out and none is in two, and none is longer than
    /// `longest`. Only the searched part of each window is read, and nothing is copied.
    public func pieces(of range: Range<Int>, in samples: [Float]) -> [Range<Int>] {
        pieces(of: range) { point(in: samples[$0]) }
    }

    public func pieces(of range: Range<Int>, in samples: [Int16]) -> [Range<Int>] {
        pieces(of: range) { point(in: samples[$0]) }
    }

    private func quietest(_ count: Int, energy: (_ start: Int) -> Double) -> Int {
        var point = count
        var least = Double.infinity
        for start in stride(from: 0, through: count - quiet, by: step) {
            let energy = energy(start)
            if energy <= least {
                least = energy
                point = start + quiet / 2
            }
        }
        return point
    }

    private func pieces(of range: Range<Int>, point: (Range<Int>) -> Int) -> [Range<Int>] {
        var pieces: [Range<Int>] = []
        var lower = range.lowerBound
        while range.upperBound - lower > longest {
            let from = lower + longest - search
            let cut = max(lower + 1, from + point(from..<(lower + longest)))
            pieces.append(lower..<cut)
            lower = cut
        }
        if range.upperBound > lower { pieces.append(lower..<range.upperBound) }
        return pieces
    }
}
