import Foundation

/// The one mouse of the test process. Every test that sends clicks to a window holds it from the press to the release.
///
/// AppKit and SwiftUI keep one state for a pressed button in a process, and suites run beside each other. A test that
/// pressed while a click of another test was still down lost its own click: the control never answered. A person has
/// one mouse and cannot do that, so the next click waits here for the release of the one before. The wait suspends the
/// test and blocks no thread.
@MainActor
public enum SharedMouse {
    private static var isHeld = false
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    /// Runs `click`, a press, its release and the turns the window needs after each, while no other click runs.
    public static func hold(_ click: @MainActor () async -> Void) async {
        if isHeld {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            isHeld = true
        }
        await click()
        // Handed to the test that has waited longest, so nobody takes it in between.
        if waiting.isEmpty { isHeld = false } else { waiting.removeFirst().resume() }
    }
}
