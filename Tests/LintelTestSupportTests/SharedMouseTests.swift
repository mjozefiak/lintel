import LintelTestSupport
import Testing

@MainActor
@Suite("The one mouse of the test process")
struct SharedMouseTests {
    @Test func aPressWaitsForTheReleaseOfTheClickBefore() async {
        var events: [String] = []
        let clicks = ["one", "two", "three"].map { name in
            Task {
                await SharedMouse.hold {
                    events.append("\(name) down")
                    // The others get their turns while the button is down.
                    for _ in 0..<20 { await Task.yield() }
                    events.append("\(name) up")
                }
            }
        }
        for click in clicks { await click.value }
        #expect(events.count == 6)
        for press in stride(from: 0, to: events.count - 1, by: 2) {
            #expect(events[press].hasSuffix(" down"), "\(events)")
            #expect(events[press + 1] == events[press].replacing(" down", with: " up"), "\(events)")
        }
    }
}
