import AppKit
import Foundation
import LintelKit
import LintelSpeech
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import MeetingsPlugin

/// Spec `2026-11-04-lintel-main-window`, step 5.2: the main window's Meetings pane on the `SettingsPane` template
/// (prototype `set-meetings`) and the plugin's own banner. No test here records, plays the system audio test or
/// shows a HUD.
@MainActor
@Suite struct MeetingsPaneTests {
    /// Counts the calls of a banner action.
    @MainActor final class Calls {
        var count = 0
    }

    private static let root: URL = {
        var url = URL(filePath: #filePath).deletingLastPathComponent()
        while url.path != "/", !FileManager.default.fileExists(atPath: url.appending(path: "Package.swift").path) {
            url = url.deletingLastPathComponent()
        }
        return url
    }()

    private static func paneSource() throws -> String {
        try String(
            contentsOf: root.appending(path: "Sources/MeetingsPlugin/UI/MeetingsSettingsPane.swift"), encoding: .utf8)
    }

    /// The view types a `body` value holds (the branch an `if` took is stored, the other is not).
    private static func typeNames(in value: Any, depth: Int = 0) -> Set<String> {
        guard depth < 60 else { return [] }
        let type = String(describing: Swift.type(of: value))
        var names: Set<String> = [type.components(separatedBy: "<").first ?? type]
        for child in Mirror(reflecting: value).children {
            names.formUnion(typeNames(in: child.value, depth: depth + 1))
        }
        return names
    }

    // MARK: Structure

    @Test func theMainWindowPaneUsesTheTemplateAndNoModelCards() throws {
        let rig = try SettingsRig()
        let pane = Self.typeNames(in: MeetingsPaneContent(model: rig.model, recorder: nil, isActive: false).body)
        // A `body` value holds the row views, not what they draw.
        let speech = Self.typeNames(in: MeetingsSpeechModelRows(model: rig.model, openModels: { _ in }).body)
        let types = pane.union(speech)
        #expect(pane.contains("SettingsPane"))
        #expect(speech.contains("ModelChoiceRow"))
        for legacy in [
            "MeetingsModelCard", "NotesOnThisMacRows", "MeetingsSuggestionsSection",
        ] {
            #expect(!types.contains(legacy), "\(legacy)")
        }
    }

    @Test func theRowsFollowThePrototypeOrder() throws {
        let source = try Self.paneSource()
        // The order in which the pane puts its row views together.
        let rows = [
            "MeetingsShortcutRow(recorder", "MeetingsWriteNotesRow(model", "\"Basics\"",
            "MeetingsSpeechModelRows(model", "MeetingsLanguagesRow(model", "MeetingsRetentionRow(model",
            "SpeakerNamesSection(model", "MeetingsInputDeviceRow(model",
            "MeetingsSuggestRows(model", "MeetingsSuggestionAppsRows(model", "SystemAudioTestRow(",
            "MeetingsDiagnosticsRow(model", "MeetingsReminderRow(model", "MeetingsClearLibraryRow(model",
            "MeetingsTemporaryRecordingsRow(model", "MeetingsKeepRecordingsRow(model",
            "MeetingsKeptRecordingsRows(model",
        ]
        var position = source.range(of: "struct MeetingsPaneContent")?.upperBound ?? source.startIndex
        for row in rows {
            let found = try #require(source.range(of: row, range: position..<source.endIndex), "\(row) out of order")
            position = found.upperBound
        }
        #expect(source.contains("\"Privacy and data\", comment:"))
        // The notes model is a choice here; its download lives in Models (no "Download (≈ …)" card).
        // The provider sections are one view (`NotesWrittenBySections`, which asks `surfacesProvider`), shared with the gallery.
        #expect(source.contains("NotesWrittenBySections("))
        #expect(!source.contains("Download ("))
        #expect(!source.contains("Try it on an example"))
    }

    /// The echo setting has no control; its stored value stays as it was.
    @Test func theEchoSettingHasNoControlAndKeepsItsValue() async throws {
        #expect(try !Self.paneSource().contains("voiceProcessing"))
        for stored in [SettingValue.bool(true), .bool(false), nil] {
            let key = "plugins.meetings.voiceProcessing"
            let rig = try SettingsRig(settings: stored.map { [key: $0] } ?? [:])
            await rig.model.refresh()
            #expect(rig.harness.settings.value(forKey: key) == stored)
        }
    }

    @Test func thePaneRendersAtEveryTextSize() throws {
        let rig = try SettingsRig()
        for size in [TextSize.small, .extraLarge] {
            let pane = MeetingsSettingsPane(model: rig.model, recorder: nil, isActive: false)
                .lintelTextSize(size)
                .frame(width: 680, height: 1200)
            #expect(ImageRenderer(content: pane).nsImage != nil)
        }
    }

    @Test func anInactiveMainWindowPaneReadsNothing() async throws {
        let rig = try SettingsRig()
        let window = OffScreenWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 600, height: 800), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: MeetingsSettingsPane(model: rig.model, recorder: nil, isActive: false))
        window.show()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.model.devices.isEmpty)
        #expect(rig.authorizer.requests == 0)
    }

    @Test func theNotesModelSummaryFollowsItsState() throws {
        let rig = try SettingsRig()
        #expect(rig.model.notes.choiceState == .notInstalled)
    }

    /// #298: with Local writing the notes, the Model row says when the model is missing, like the speech row.
    @Test func theLocalModelRowSaysWhenTheModelIsMissing() throws {
        #expect(NotesWrittenByRows.localModelHelp(state: .installed) == .usedForEveryMeeting)
        #expect(NotesWrittenByRows.localModelHelp(state: .customFolder) == .usedForEveryMeeting)
        #expect(NotesWrittenByRows.localModelHelp(state: .notInstalled) == .summary(.notInstalled))
        #expect(NotesWrittenByRows.localModelHelp(state: .downloading) == .summary(.downloading))
        let rig = try SettingsRig()
        let title = rig.model.notes.model.package.title
        let summary = ModelChoiceRow.summary(title: title, state: rig.model.notes.choiceState)
        #expect(summary == "\(title) · not installed")
        #expect(ModelChoiceRow.actionTitle(for: .notInstalled) == "Get it in Models")
    }

    @Test func theLocalModelRowFollowsTheForcedStates() throws {
        let rig = try SettingsRig()
        rig.model.notes.showQAState(.installed)
        #expect(NotesWrittenByRows.localModelHelp(state: rig.model.notes.choiceState) == .usedForEveryMeeting)
        rig.model.notes.showQAState(.missing)
        #expect(NotesWrittenByRows.localModelHelp(state: rig.model.notes.choiceState) == .summary(.notInstalled))
        rig.model.notes.showQAState(.downloading)
        #expect(NotesWrittenByRows.localModelHelp(state: rig.model.notes.choiceState) == .summary(.downloading))
    }

    @Test func thePaneGivesTheNotesSectionTheWayToModels() throws {
        let source = try Self.paneSource()
        #expect(source.contains("notes: model.notes, openModels: openModels)"))
    }

    // MARK: Banner

    private func status(
        location: ModelLocation = .installed(URL(filePath: "/tmp/model")),
        microphone: MicrophoneAccess = .granted,
        library: MeetingsLibrary.Status = .ready,
        denied: Int = 0,
        allow: @escaping @MainActor @Sendable () async -> Void = {},
        retry: @escaping @MainActor @Sendable () async -> Void = {}
    ) -> SettingsStatus? {
        MeetingsPlugin.settingsStatus(
            location: location, microphone: microphone, library: library, modelTitle: "Parakeet Ultra",
            packageID: ModelCatalog.parakeetUltra.id, deniedPermissions: denied, allowMicrophone: allow,
            retryLibrary: retry)
    }

    @Test func aFreshProfileHasTwoThingsToDoWithOneFixNextButton() async throws {
        let asked = Calls()
        let read = status(location: .missing, microphone: .notDetermined, allow: { asked.count += 1 })
        let banner = try #require(read)
        #expect(banner.level == .attention)
        #expect(banner.title.key == "2 things to do")
        #expect(banner.detail?.key == "Allow the microphone and get the speech model.")
        #expect(banner.fix.map(\.title.key) == ["Fix Next"])
        guard case .plugin(let id, let perform) = banner.fix.first?.destination else {
            Issue.record("not a plugin action")
            return
        }
        #expect(id == "allowMicrophone")
        #expect(asked.count == 0)
        await perform()
        #expect(asked.count == 1)
    }

    @Test func aMissingModelAloneOffersGetItInModels() throws {
        for location in [ModelLocation.missing, .partial(bytes: 10)] {
            let banner = try #require(status(location: location))
            #expect(banner.level == .attention)
            #expect(banner.title.key == "1 thing to do")
            #expect(banner.detail?.key == "The speech model isn’t installed.")
            #expect(banner.fix.map(\.title.key) == ["Get It in Models"])
            guard case .models(let packageID) = banner.fix.first?.destination else {
                Issue.record("not a Models action")
                return
            }
            #expect(packageID == ModelCatalog.parakeetUltra.id)
        }
        let gone = try #require(status(location: .customFolderUnavailable(URL(filePath: "/Volumes/Gone"))))
        #expect(gone.detail?.key == "The speech model’s folder isn’t available.")
    }

    @Test func aDeniedMicrophoneIsCountedWithTheMissingModel() throws {
        // The shell adds "Microphone: not allowed" to the detail, so the title counts it.
        let banner = try #require(status(location: .missing, microphone: .denied, denied: 1))
        #expect(banner.title.key == "2 things to do")
        #expect(banner.detail?.key == "The speech model isn’t installed.")
        #expect(status(microphone: .denied, denied: 1)?.title.key == "Ready")
    }

    @Test func anUnaskedMicrophoneAloneOffersAllowMicrophone() throws {
        let banner = try #require(status(microphone: .notDetermined))
        #expect(banner.title.key == "1 thing to do")
        #expect(banner.detail?.key == "Allow the microphone so Lintel can hear the meeting.")
        #expect(banner.fix.map(\.title.key) == ["Allow Microphone"])
    }

    @Test func aModelAndAnAnsweredMicrophoneAreReady() throws {
        for microphone in [MicrophoneAccess.granted, .denied] {
            for location in [ModelLocation.installed(URL(filePath: "/a")), .customFolder(URL(filePath: "/b"))] {
                // A denied microphone is the shell's derivation ("Microphone: not allowed"), not the plugin's.
                let banner = try #require(status(location: location, microphone: microphone))
                #expect(banner.level == .ok)
                #expect(banner.title.key == "Ready")
                #expect(banner.fix.isEmpty)
                #expect(banner.acknowledgedPermissions.isEmpty)
            }
        }
    }

    @Test func aLockedLibraryIsAnErrorWithTryAgainAndComesFirst() async throws {
        let retried = Calls()
        for library in [MeetingsLibrary.Status.unavailable(.denied), .failed] {
            let read = status(
                location: .missing, microphone: .notDetermined, library: library, retry: { retried.count += 1 })
            let banner = try #require(read)
            #expect(banner.level == .error)
            #expect(banner.title.key == "Meetings are paused")
            #expect(banner.fix.map(\.title.key) == ["Try Again (meetings library)"])
            guard case .plugin(let id, let perform) = banner.fix.first?.destination else {
                Issue.record("not a plugin action")
                return
            }
            #expect(id == "retry")
            await perform()
        }
        #expect(retried.count == 2)
    }

    // MARK: The plugin's banner

    /// Every file of `package` at its expected size, as sparse files: the model looks installed without a download
    /// and without using the disk space.
    private func installSparse(_ package: ModelPackage, in models: URL) throws {
        let folder = models.appending(path: "speech/\(package.id)", directoryHint: .isDirectory)
        for entry in package.files {
            let url = folder.appending(path: package.relativePath(of: entry.file, in: entry.source))
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(entry.file.size))
            try handle.close()
        }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }

    @Test func aFreshProfileReadsTwoThingsToDoAndFixNextAsksOnlyOnTheClick() async throws {
        let harness = try MeetingsHarness()
        let authorizer = FakeAuthorizer(.notDetermined)
        let plugin = MeetingsPlugin(context: harness.context, authorizer: authorizer)
        let center = NotificationCenter()
        plugin.appActivationCenter = center
        try await plugin.activate()

        // Reading changes nothing and asks for nothing.
        let changes = harness.changes.get()
        let first = try #require(plugin.settingsStatus)
        let second = try #require(plugin.settingsStatus)
        #expect(first.title.key == "2 things to do")
        #expect(second.title.key == "2 things to do")
        #expect(authorizer.requests == 0)
        #expect(harness.changes.get() == changes)

        // "Fix Next" asks for the microphone; the next fix is the speech model in Models.
        guard case .plugin(let id, let perform) = first.fix.first?.destination else {
            Issue.record("not a plugin action")
            return
        }
        #expect(id == "allowMicrophone")
        await perform()
        #expect(authorizer.requests == 1)
        #expect(harness.changes.get() > changes)
        let next = try #require(plugin.settingsStatus)
        #expect(next.title.key == "1 thing to do")
        #expect(next.detail?.key == "The speech model isn’t installed.")
        guard case .models(let packageID) = next.fix.first?.destination else {
            Issue.record("not a Models action")
            return
        }
        #expect(packageID == ModelCatalog.parakeetUltra.id)

        // The speech model arrives in Models; the speaker model is still missing and is not counted.
        try installSparse(ModelCatalog.parakeetUltra, in: harness.context.modelsDirectory)
        let beforeActivation = harness.changes.get()
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(await eventually { plugin.settingsStatus?.title.key == "Ready" })
        #expect(harness.changes.get() > beforeActivation)
        #expect(plugin.ui.model.diarization.isInstalled == false)

        await plugin.deactivate()
    }

    @Test func theBannerAndPaneStringsAreTranslated() throws {
        let url = Self.root.appending(path: "Resources/Localizable.xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = try #require(catalog?["strings"] as? [String: Any])
        for key in [
            "2 things to do", "1 thing to do", "Fix Next", "Allow the microphone and get the speech model.",
            "Allow the microphone so Lintel can hear the meeting.", "Meetings are paused",
            "Lintel can’t read the library’s key. Nothing was deleted.",
            "The library couldn’t be opened. Nothing was deleted.", "Try Again (meetings library)",
            "Privacy and data", "Library", "Notes model",
            "Press to start and again to stop.", "Summary, decisions, tasks. Needs the notes model.",
            "Remind me to say I am recording", "Temporary recordings", "Audio of interrupted meetings.",
            "Test (system audio)",
        ] {
            let entry = try #require(strings[key] as? [String: Any], "\(key) is missing from the catalog")
            let localizations = try #require(entry["localizations"] as? [String: Any], "\(key)")
            #expect(localizations["en"] != nil, "\(key) has no en")
            #expect(localizations["pl"] != nil, "\(key) has no pl")
        }
    }

    // MARK: A folder of the user's own (step 6.3c-fix-a)

    /// Models offers "Choose Folder…" for the speech and the speaker model but cannot see that a folder is set;
    /// the pane shows "Use Downloaded Model" for each while it is, and the speaker row only then.
    @Test func aChosenFolderOffersUseDownloadedModelForTheSpeechAndSpeakerModels() async throws {
        let rig = try SettingsRig()
        let settings = rig.harness.meetingsSettings
        func types() -> Set<String> {
            Self.typeNames(in: MeetingsSpeechModelRows(model: rig.model, openModels: { _ in }).body)
        }
        await rig.model.speech.refresh()
        await rig.model.diarization.refresh()
        #expect(!rig.model.speech.usesCustomFolder)
        #expect(!rig.model.diarization.usesCustomFolder)
        #expect(!types().contains("UseDownloadedModelButton"))

        let folder = rig.harness.pluginDirectory.appending(path: "mine", directoryHint: .isDirectory)
        settings.setSpeechModelFolder(folder)
        await rig.model.speech.refresh()
        #expect(rig.model.speech.usesCustomFolder)
        #expect(types().contains("UseDownloadedModelButton"))
        await rig.model.speech.useDownloadedModel()
        #expect(settings.speechModelFolder == nil)
        #expect(!rig.model.speech.usesCustomFolder)
        #expect(!types().contains("UseDownloadedModelButton"))

        settings.setDiarizationModelFolder(folder)
        await rig.model.diarization.refresh()
        #expect(rig.model.diarization.usesCustomFolder)
        #expect(types().contains("UseDownloadedModelButton"))
        await rig.model.diarization.useDownloadedModel()
        #expect(settings.diarizationModelFolder == nil)
        #expect(!types().contains("UseDownloadedModelButton"))
    }

    @Test func theSpeakerModelRowIsTranslated() throws {
        let source = try Self.paneSource()
        #expect(source.contains("if model.diarization.usesCustomFolder {"))
        #expect(source.contains("\"Speaker model\", comment:"))
        let catalog = try String(
            contentsOf: Self.root.appending(path: "Resources/Localizable.xcstrings"), encoding: .utf8)
        let data = try #require(catalog.data(using: .utf8))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: Any])
        for key in ["Speaker model", "Use Downloaded Model"] {
            let entry = try #require(strings[key] as? [String: Any], "\(key)")
            let localizations = try #require(entry["localizations"] as? [String: Any])
            #expect(localizations["en"] != nil && localizations["pl"] != nil, "\(key)")
        }
    }

    // MARK: Try it on an example (step 6.3c-fix-a)

    /// The prototype `set-meetings` has no "Try it on an example"; the old window's only caller went with step
    /// 6.3b, so the code is gone rather than unreachable.
    @Test func theNotesExampleIsGoneEverywhere() throws {
        let folder = Self.root.appending(path: "Sources/MeetingsPlugin")
        let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            for needle in ["runSample", "NotesSample", "func tryIt", "showsTryIt", "tryState"] {
                #expect(!source.contains(needle), "\(needle) in \(url.lastPathComponent)")
            }
        }
    }
}
