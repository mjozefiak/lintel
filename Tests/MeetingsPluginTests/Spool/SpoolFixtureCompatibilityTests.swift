import Foundation
import LintelPersistence
import Testing

@testable import LintelAudio
@testable import MeetingsPlugin

/// Compatibility fixtures written by `MeetingsPlugin`'s original `SpoolWriter` before moving the format to
/// `LintelAudio`. Keeps unfinished and kept meeting recordings of existing installs readable across the move.
@Suite struct SpoolFixtureCompatibilityTests {
    static let masterKeyBytes = Data(repeating: 0x2A, count: 32)
    static let completeMeeting = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    static let interruptedMeeting = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
    static let completeSampleCount = SpoolFormat.samplesPerFrame + 250
    static let interruptedSampleCount = SpoolFormat.samplesPerFrame

    static func inventedSamples(_ count: Int) -> [Int16] {
        (0..<count).map { Int16(truncatingIfNeeded: ($0 &* 13) &+ 42) }
    }

    private func fixtureURL(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: "spool", subdirectory: "Fixtures/spool"))
    }

    private func keys() throws -> MeetingKeys {
        try MeetingKeys(#require(MasterKeys(master: Self.masterKeyBytes)))
    }

    private func readAll(_ reader: SpoolReader) throws -> [Int16] {
        var all: [Int16] = []
        while let chunk = try reader.nextSamples() { all += chunk }
        return all
    }

    @Test func readsCompleteFixtureWrittenByOldCode() throws {
        let url = try fixtureURL("complete-mic")
        let reader = try SpoolReader(
            file: url, meeting: Self.completeMeeting, track: .mic, keys: try keys(), requireCleanEnd: true)
        #expect(try readAll(reader) == Self.inventedSamples(Self.completeSampleCount))
        #expect(reader.endState == .complete)
    }

    @Test func readsInterruptedFixtureWrittenByOldCode() throws {
        let url = try fixtureURL("interrupted-mic")
        let reader = try SpoolReader(
            file: url, meeting: Self.interruptedMeeting, track: .mic, keys: try keys())
        #expect(try readAll(reader) == Self.inventedSamples(Self.interruptedSampleCount))
        #expect(reader.endState == .missingEndMarker)

        let strict = try SpoolReader(
            file: url, meeting: Self.interruptedMeeting, track: .mic, keys: try keys(), requireCleanEnd: true)
        #expect(try strict.nextSamples()?.count == Self.interruptedSampleCount)
        #expect(throws: SpoolError.endedEarly(.missingEndMarker)) { _ = try strict.nextSamples() }
    }

    @Test func rejectsFixturesWithWrongKey() throws {
        let wrong = try MeetingKeys(#require(MasterKeys(master: Data(repeating: 0x01, count: 32))))
        for (name, meeting) in [("complete-mic", Self.completeMeeting), ("interrupted-mic", Self.interruptedMeeting)] {
            let reader = try SpoolReader(
                file: try fixtureURL(name), meeting: meeting, track: .mic, keys: wrong)
            #expect(throws: SpoolError.authenticationFailed(frameIndex: 0)) { _ = try reader.nextSamples() }
        }
    }
}
