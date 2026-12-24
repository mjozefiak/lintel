import Testing

@testable import LintelSpeech

/// Silence is kept as a length and read back as zeros on the same timeline.
@Suite struct SampleStoreSilenceTests {
    @Test func aStretchOfSilenceKeepsEveryPosition() {
        var store = SampleStore()
        store.append([1, 2])
        store.appendSilence(3)
        store.appendSilence(2)
        store.append([3, 4])
        #expect(store.count == 9)
        #expect(store.slice(0..<9) == [1, 2, 0, 0, 0, 0, 0, 3, 4])
        #expect(store.slice(1..<3) == [2, 0])
        #expect(store.slice(6..<20) == [0, 3, 4])
        #expect(store.slice(3..<3) == [])
    }

    @Test func droppingCutsThroughSilenceAsThroughSound() {
        var store = SampleStore()
        store.append([1, 2])
        store.appendSilence(5)
        store.append([3, 4])
        store.discard(before: 4)
        #expect(store.base == 4)
        #expect(store.heldCount == 5)
        #expect(store.slice(0..<9) == [0, 0, 0, 3, 4])
        store.discard(before: 8)
        #expect(store.slice(0..<9) == [4])
        store.discard(before: 100)
        #expect(store.heldCount == 0)
        #expect(store.count == 9)
    }

    /// Hours of silence cost a length, not the samples.
    @Test func hoursOfSilenceAreHeldAsALength() {
        var store = SampleStore()
        store.appendSilence(3 * 3600 * 16_000)
        store.append([1])
        #expect(store.count == 172_800_001)
        #expect(store.slice(172_799_998..<172_800_001) == [0, 0, 1])
    }
}
