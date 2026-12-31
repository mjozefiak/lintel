#if DEBUG
import LintelAudio
import LintelKit
import LintelSpeech
import LintelUI
import SwiftUI
import os

/// DEBUG only: Meetings' step of the welcome window, the REAL `MeetingsSetupView` on the shared page, with nothing done.
/// The library is never opened, the models' folder is an empty temporary one, the microphone is a made-up answer and
/// nothing is downloaded, asked or recorded.
@MainActor enum MeetingsWelcomeGallery {
    private struct Authorizer: MicrophoneAuthorizer {
        func status() -> MicrophoneAccess { .notDetermined }
        func requestAccess() async -> Bool { false }
    }

    private struct NoKeychain: KeychainClient {
        func readGenericPassword(service: String, account: String) throws(KeychainError) -> Data {
            throw .itemNotFound
        }
        func addGenericPassword(_ data: Data, service: String, account: String) throws(KeychainError) {
            throw .accessDenied
        }
        func deleteGenericPassword(service: String, account: String) throws(KeychainError) { throw .accessDenied }
    }

    private struct NoDownload: FileDownloading {
        func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Int) -> Void) async throws {
            throw URLError(.notConnectedToInternet)
        }
    }

    private struct NoTap: ProcessTapBackend {
        func startTap(
            excludingOwnProcess: Bool, onBuffer: @escaping @Sendable (TapBuffer) -> Void
        ) throws(SystemAudioError) -> any ProcessTapSession { throw .disabled }
        func observeOutputDeviceChanges(
            _ handler: @escaping @Sendable () -> Void
        ) throws(SystemAudioError) -> any OutputChangeObservation { throw .disabled }
    }

    private struct NoTone: TonePlayer {
        func play(duration: TimeInterval) async throws { throw CancellationError() }
    }

    static var scene: GalleryScene {
        GalleryScene(
            id: "meetings.welcome", title: "Welcome → Meetings",
            states: [
                state(
                    "nothing-yet",
                    "Nothing allowed or downloaded: the microphone, the system audio test, the two models, the notes "
                        + "model and the suggestions.",
                    maxHeight: .infinity),
                state(
                    "short-screen",
                    "The same on a screen with 700 pt: the content scrolls and the footer stays.", maxHeight: 700),
            ])
    }

    private static func state(_ id: String, _ summary: String, maxHeight: CGFloat) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: WelcomeLayout.width)) {
            AnyView(page(maxHeight: maxHeight))
        }
    }

    private static func page(maxHeight: CGFloat) -> some View {
        let model = model()
        return WelcomeStepLayout(
            heading: String(localized: "Meetings", comment: "Plugin name of meeting transcription"),
            text: String(localized: MeetingsSetupView.text), accessibilityLabel: "", maxHeight: maxHeight
        ) {
            MeetingsSetupView(model: model)
        } footer: {
            WelcomeFooterBar(
                skip: {}, back: {},
                primaryTitle: String(localized: "Continue", comment: "Onboarding button that goes to the next step")
            ) {}
        }
        .background(LintelBrand.windowBackground)
    }

    private static func model() -> MeetingsSettingsModel {
        let notes = NotesProviderGalleryRig(
            NotesProviderGalleryCase(
                notesModel: .missing, stored: ["plugins.meetings.qaNotesDownload": .string("missing")]))
        let directory = FileManager.default.temporaryDirectory.appending(
            path: "lintel-gallery-welcome-meetings", directoryHint: .isDirectory)
        let library = MeetingsLibrary(
            directory: directory, keychain: NoKeychain(), settings: notes.settings, clock: ContinuousClock(),
            logger: Logger(subsystem: "com.lintelapp", category: "gallery"))
        let manager = ModelManager(
            directory: directory.appending(path: "Models", directoryHint: .isDirectory), downloader: NoDownload())
        let usage = MeetingsModelUsage { _ in false }
        func card(_ package: ModelPackage) -> MeetingsModelCardModel {
            MeetingsModelCardModel(
                package: package, manager: manager, usage: usage, customFolder: { nil }, setCustomFolder: { _ in },
                pickFolder: { nil })
        }
        return MeetingsSettingsModel(
            settings: notes.settings, library: library,
            privacy: MeetingsPrivacyActions(
                library: library, spool: SpoolStorage(pluginDirectory: directory), activity: MeetingActivity(),
                changed: {}),
            speech: card(ModelCatalog.parakeetUltra), diarization: card(ModelCatalog.diarizationCommunity1),
            systemAudioTest: SystemAudioTestModel(makeTest: {
                SystemAudioSelfTest(backend: NoTap(), player: NoTone())
            }),
            notes: notes.notes, provider: notes.provider, authorizer: Authorizer(), listDevices: { [] },
            openURL: { _ in }, accountName: { "" })
    }
}
#endif
