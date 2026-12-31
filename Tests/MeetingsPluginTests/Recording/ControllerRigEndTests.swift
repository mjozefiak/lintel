import Testing

@testable import MeetingsPlugin

/// `.endsControllerRigs`: whatever still holds a controller after its test lets go of a closed database.
@MainActor
@Suite struct ControllerRigEndTests {
    @Test func theDatabaseOfARigIsClosedWhenItsTestEnds() async throws {
        let kept = Shared<MeetingsStore?>(nil)
        try await EndsControllerRigs().provideScope(for: try #require(Test.current), testCase: Test.Case.current) {
            try await MainActor.run {
                let store = try #require(try ControllerRig().library.store)
                _ = try store.meetingCount()
                kept.update { $0 = store }
            }
        }
        let store = try #require(kept.get())
        #expect(throws: (any Error).self) { try store.meetingCount() }
    }
}
