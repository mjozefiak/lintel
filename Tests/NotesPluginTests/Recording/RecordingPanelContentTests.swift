import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// LIN-145: "status and details → what the panel says", one test per state and reason of the mockup.
@Suite struct RecordingPanelContentTests {
    private let key = NoteKey(pluginID: "meetings", id: "now")
    private let since = Date(timeIntervalSince1970: 1_000)

    private func recording(
        _ hearing: LiveRecordingStatus.Hearing = .everyone, _ warning: LiveRecordingStatus.Warning? = nil,
        details: LiveRecordingDetails? = LiveRecordingDetails()
    ) throws -> RecordingPanelContent {
        try #require(
            RecordingPanelContent.make(
                status: .recording(key: key, since: since, hearing: hearing, warning: warning), details: details,
                failure: nil))
    }

    private static let everyone = "Lintel hears you and the other people in this call."
    private static let cannotHear = "Lintel can’t hear the other people in this call."
    private static let others = "Lintel keeps recording only the others."
    private static let othersOnly = "Lintel records only the others."

    @Test func starting() throws {
        let content = try #require(RecordingPanelContent.make(status: .starting, details: nil, failure: nil))
        #expect(content.ring == .work)
        #expect(content.title == "Starting the recording…")
        #expect(content.fix == nil)
        // No row, no My notes and no end button until the meeting is saved.
        #expect(content.recording == nil)
    }

    @Test(arguments: [true, false])
    func recordingThatHearsEveryone(reminds: Bool) throws {
        var details = LiveRecordingDetails()
        details.remindsToTellOthers = reminds
        let content = try recording(details: details)
        #expect(content.ring == .live)
        #expect(content.title == Self.everyone)
        #expect(content.detail == nil)
        #expect(content.fix == nil)
        #expect(content.microphoneFallback == nil)
        #expect(content.recording?.key == key)
        #expect(content.recording?.since == since)
        #expect(content.recording?.remindsToTellOthers == reminds)
    }

    @Test(arguments: [true, false])
    func theEndButtonSaysWhetherNotesFollow(writesNotes: Bool) throws {
        var details = LiveRecordingDetails()
        details.writesNotes = writesNotes
        let content = try recording(details: details)
        #expect(content.recording?.endTitle == (writesNotes ? "Stop and Write Notes" : "Stop Recording"))
    }

    @Test func withoutDetailsNothingIsPromised() throws {
        let content = try recording(details: nil)
        #expect(content.recording?.endTitle == "Stop Recording")
        #expect(content.recording?.remindsToTellOthers == false)
    }

    @Test(
        arguments: [
            (LiveRecordingStatus.Hearing.everyone, LiveRecordingStatus.Warning.silence),
            (.everyone, .callAudioMissing), (.microphoneOnly, nil),
        ] as [(LiveRecordingStatus.Hearing, LiveRecordingStatus.Warning?)])
    func theOthersAreNotHeard(hearing: LiveRecordingStatus.Hearing, warning: LiveRecordingStatus.Warning?) throws {
        let content = try recording(hearing, warning)
        #expect(content.ring == .warning)
        #expect(content.title == Self.cannotHear)
        #expect(content.detail == "Allow call audio, or check that the call isn’t muted.")
        #expect(content.fix == .init(action: .fixCallAudio, title: "Fix Call Audio"))
    }

    @Test func theMicrophoneIsDisconnected() throws {
        let content = try recording(.everyone, .microphoneLost)
        #expect(content.title == "Microphone disconnected")
        #expect(content.detail == Self.others)
        #expect(content.fix == .init(action: .retryMicrophone, title: "Try Again"))
        // With the call not recorded either, nothing says the others still are.
        #expect(try recording(.microphoneOnly, .microphoneLost).detail == nil)
    }

    @Test func theMicrophoneWasNeverRecorded() throws {
        let content = try recording(.callOnly)
        #expect(content.title == "Your microphone is not being recorded")
        #expect(content.detail == Self.others)
        #expect(content.fix?.action == .retryMicrophone)
        let quiet = try recording(.callOnly, .silence)
        #expect(quiet.title == "Your microphone is not being recorded")
        #expect(quiet.detail == nil)
    }

    /// "Only the others" is what the user asked for, not a failure: a calm state, and no button that does nothing.
    @Test func theUserLeftTheMicrophoneOut() throws {
        var details = LiveRecordingDetails()
        details.microphoneLeftOut = true
        let content = try recording(.callOnly, details: details)
        #expect(content.ring == .live)
        #expect(content.title == Self.othersOnly)
        #expect(content.detail == nil)
        #expect(content.fix == nil)
        // The others are all this recording has, so a quiet call is the warning it always is.
        for warning in [LiveRecordingStatus.Warning.silence, .callAudioMissing] {
            let unheard = try recording(.callOnly, warning, details: details)
            #expect(unheard.ring == .warning)
            #expect(unheard.title == Self.cannotHear)
            #expect(unheard.fix?.action == .fixCallAudio)
        }
    }

    @Test func theMicrophoneIsSilent() throws {
        let content = try recording(.everyone, .microphoneSilent)
        #expect(content.title == "No microphone audio – check the microphone permission and input")
        #expect(content.detail == Self.others)
        #expect(content.fix == .init(action: .microphoneSettings, title: "Open Privacy settings"))
    }

    @Test func anotherMicrophoneIsUsed() throws {
        var details = LiveRecordingDetails()
        details.microphoneFallback = .init(chosen: "Desk", used: "MacBook Pro")
        let named = try recording(details: details)
        #expect(named.microphoneFallback == "Chosen microphone unavailable – using “MacBook Pro”")
        #expect(named.title == Self.everyone)
        details.microphoneFallback = .init(chosen: "Desk", used: nil)
        #expect(
            try recording(details: details).microphoneFallback
                == "Chosen microphone unavailable – using the system input")
    }

    @Test(
        arguments: [
            (LiveRecordingFailure.microphoneDenied, "Lintel needs the microphone to record.", "Allow Microphone"),
            (.libraryUnavailable, "Lintel can’t open your meetings right now.", "Try Again"),
            (.modelMissing, "Lintel has to download speech recognition first.", "Download"),
            (.lowDisk, "Not enough free disk space to record", "Try Again"),
            (.stillProcessing, "The previous meeting is still being processed", "Try Again"),
            (.noAudioInput, "No audio source could be started", "Try Again"),
            (.modelBusy, "A speech model is being removed – try again in a moment", "Try Again"),
            (.alreadyRecording, "A recording is already running", nil),
            (.noteRecording, "A note is being recorded", "Try Again"),
            (.other, "The recording could not start", "Try Again"),
        ] as [(LiveRecordingFailure, String, String?)])
    func eachReasonARecordingCannotStart(reason: LiveRecordingFailure, title: String, button: String?) throws {
        let content = try #require(RecordingPanelContent.make(status: .idle, details: nil, failure: reason))
        #expect(content.ring == .error)
        #expect(content.title == title)
        #expect(content.fix?.title == button)
        #expect(content.recording == nil)
    }

    @Test func theReasonsThatSayMore() throws {
        func detail(_ reason: LiveRecordingFailure) -> String? {
            RecordingPanelContent.make(status: .idle, details: nil, failure: reason)?.detail
        }
        #expect(detail(.libraryUnavailable) == "Nothing was deleted.")
        #expect(detail(.modelMissing) == "About 600 MB.")
        #expect(detail(.lowDisk) == nil)
    }

    /// It is said, and there is nothing to press about it.
    @Test func aDiscardedRecordingIsNotARefusedStart() throws {
        let content = try #require(RecordingPanelContent.make(status: .idle, details: nil, failure: .discarded))
        #expect(content.title == "Nothing heard")
        #expect(content.ring == .warning)
        #expect(content.fix == nil)
        #expect(content.recording == nil)
    }

    @Test func aRecordingOutranksAnOlderRefusal() throws {
        let content = try #require(
            RecordingPanelContent.make(
                status: .recording(key: key, since: since, hearing: .everyone, warning: nil), details: nil,
                failure: .lowDisk))
        #expect(content.title == Self.everyone)
    }

    @Test func nothingToShowOtherwise() {
        let statuses: [LiveRecordingStatus] = [.idle, .failed(key: key, reason: .other)]
        for status in statuses {
            #expect(RecordingPanelContent.make(status: status, details: nil, failure: nil) == nil)
        }
    }

    /// `swift test` compiles no catalog and runs in English, so a key the catalog lost still reads right here and
    /// shows its English on a Polish Mac.
    @Test func everyTextOfThePanelHasItsPolish() throws {
        var root = URL(filePath: #filePath).deletingLastPathComponent()
        while root.path != "/", !FileManager.default.fileExists(atPath: root.appending(path: "Package.swift").path) {
            root = root.deletingLastPathComponent()
        }
        let file = "Sources/NotesPlugin/UI/Recording/RecordingPanelContent.swift"
        let source = try String(contentsOf: root.appending(path: file), encoding: .utf8)
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        let polish = Set(strings.filter { ($0.value["localizations"] as? [String: Any])?["pl"] != nil }.keys)
        // The literal after each `localized:`; an interpolation stands in its key as %@ or %lld.
        let literals = source.matches(of: /localized:\s*"((?:\\\([^)]*\)|[^"\\])*)"/).map { String($0.output.1) }
        #expect(literals.count == source.components(separatedBy: "localized:").count - 1)
        for literal in literals {
            let found = ["%@", "%lld"].contains { polish.contains(literal.replacing(/\\\([^)]*\)/, with: $0)) }
            #expect(found, "\(literal) has no Polish text in the catalog")
        }
    }
}
