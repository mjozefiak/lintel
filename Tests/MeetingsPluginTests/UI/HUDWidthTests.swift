import AppKit
import SwiftUI
import Testing

@testable import MeetingsPlugin

/// Every button of the meeting pill stands whole inside it, in every language of the catalog.
@MainActor
@Suite struct MeetingHUDWidthTests {
    /// The pill is 400 pt with 14 pt of padding on each side.
    private static let rowEnd: CGFloat = 386
    private static let clocks = [58, 754, 3_723, 36_123]
    private static let languages = ["en", "pl"]

    private typealias Change = (inout MeetingHUDState.Recording) -> Void

    private static let recordings: [(notice: MeetingHUDState.Notice?, change: Change)] = [
        (nil, { _ in }),
        (nil, { $0.recordsSystem = false }),
        (.lowDisk, { $0.lowDisk = true }),
        (.writeProblem, { $0.writeProblem = true }),
        (.detectionFailed, { $0.detectionFailed = true }),
        (.deviceDisconnected, { $0.lost = [.mic] }),
        (.microphoneNotRecorded, { $0.unavailable = [.mic] }),
        (
            .microphoneFallback(.init(requested: "USB Microphone", using: "MacBook Pro Microphone")),
            { $0.microphoneFallback = .init(requested: "USB Microphone", using: "MacBook Pro Microphone") }
        ),
        (
            .retryingMicrophone,
            {
                $0.unavailable = [.mic]
                $0.retryingMicrophone = true
            }
        ),
        (.systemAudioLost, { $0.lost = [.system] }),
        (.noSystemAudio, { $0.noSystemAudio = true }),
        (.noMicrophoneAudio, { $0.noMicrophoneAudio = true }),
        (.limitCountdown(120), { $0.secondsLeft = 120 }),
        (.modelUnavailable(busy: false), { $0.modelUnavailable = false }),
        (.modelUnavailable(busy: true), { $0.modelUnavailable = true }),
        (.loadingModel, { $0.loadingModel = true }),
        (.consent, { $0.showsConsent = true }),
    ]

    private static let otherStates: [MeetingHUDState] = [
        .allowMicrophone, .finishing, .processing(.transcribing(remaining: 12)), .processing(.recognisingSpeakers),
        .processing(.closing), .saved, .savedIncomplete, .problem(.modelMissing), .problem(.modelUnavailable),
        .problem(.libraryUnavailable), .problem(.microphoneDenied(offersSystemOnly: false)),
        .problem(.microphoneDenied(offersSystemOnly: true)), .problem(.noAudioInput), .problem(.lowDiskAtStart),
        .problem(.stillProcessing), .problem(.modelBeingRemoved), .problem(.nothingHeard), .problem(.couldNotStart),
        .problem(.failed),
    ]

    @Test func everyButtonOfTheRecordingPillIsWhole() throws {
        for language in Self.languages {
            let words = try Words(language)
            for (notice, change) in Self.recordings {
                for seconds in Self.clocks {
                    var recording = MeetingHUDState.Recording(elapsedSeconds: seconds)
                    change(&recording)
                    try #require(recording.notice == notice)
                    expectWholeButtons(.recording(recording), words, "\(language) \(seconds) s")
                }
            }
        }
    }

    @Test func everyButtonOfTheOtherPillsIsWhole() throws {
        for language in Self.languages {
            let words = try Words(language)
            for state in Self.otherStates {
                if state == .problem(.microphoneDenied(offersSystemOnly: true)) {
                    withKnownIssue("LIN-145: the microphone question with three buttons") {
                        expectWholeButtons(state, words, language)
                    }
                } else {
                    expectWholeButtons(state, words, language)
                }
            }
        }
    }

    @Test func theLevelMetersGiveWayOnlyWhenTheRowIsTooNarrow() throws {
        for language in Self.languages {
            let words = try Words(language)
            #expect(try showsMeters(words) { _ in })
        }
        let polish = try Words("pl")
        #expect(try !showsMeters(polish) { $0.noMicrophoneAudio = true })
    }

    private func expectWholeButtons(_ state: MeetingHUDState, _ words: Words, _ context: String) {
        let frames = Frames()
        _ = pill(state, words) { frames.value[$0] = $1 }
        #expect(Set(frames.value.keys) == Set(state.actions), "\(context): \(state)")
        for (action, frame) in frames.value {
            #expect(
                frame.minX >= 0 && frame.maxX <= Self.rowEnd + 0.5,
                "\(context): \(action) spans \(frame.minX)–\(frame.maxX) in \(state)")
        }
    }

    /// Whether the levels change the picture: they do only while a meter is drawn.
    private func showsMeters(_ words: Words, _ change: Change) throws -> Bool {
        var recording = MeetingHUDState.Recording(elapsedSeconds: 754)
        change(&recording)
        func picture(level: Float) throws -> Data {
            recording.micLevel = level
            recording.systemLevel = level
            let view = pill(.recording(recording), words)
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return try #require(bitmap.representation(using: .png, properties: [:]))
        }
        return try picture(level: 0) != picture(level: 1)
    }

    private func pill(
        _ state: MeetingHUDState, _ words: Words,
        onButtonLayout: @escaping (MeetingHUDState.Action, CGRect) -> Void = { _, _ in }
    ) -> NSView {
        let model = MeetingHUDModel()
        model.state = state
        model.reducesMotion = true
        var view = MeetingHUDView(model: model)
        view.words = words.of
        view.onButtonLayout = onButtonLayout
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 400, height: state.pillHeight)
        host.layoutSubtreeIfNeeded()
        return host
    }
}

private final class Frames {
    var value: [MeetingHUDState.Action: CGRect] = [:]
}

/// The catalog's words of one language, looked up by the English text `swift test` shows.
private struct Words {
    private let values: [String: String]

    init(_ language: String) throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Resources/Localizable.xcstrings")
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: Any])
        values = strings.compactMapValues { entry in
            let localizations = (entry as? [String: Any])?["localizations"] as? [String: Any]
            let unit = (localizations?[language] as? [String: Any])?["stringUnit"] as? [String: Any]
            return unit?["value"] as? String
        }
        for key in [
            "End recording", "Open Settings", "Open Privacy settings", "Try again", "Copy message",
            "Record system audio only", "Cancel", "Me", "System",
        ] {
            try #require(values[key] != nil, "\(key) has no \(language)")
        }
    }

    func of(_ english: String) -> String { values[english] ?? english }
}
