#if DEBUG
import AppKit
import LintelUI
import Testing

@testable import LintelApp

/// The gallery scenes of Settings → Connected apps, its connect sheets and the menu bar dot (LIN-57). The pictures are
/// compared by the app bundle in CI, not here; this suite checks the ids, that every state draws and that no two states
/// of a scene are the same picture.
@MainActor
@Suite(.serialized)
struct ConnectedAppsGalleryTests {
    private static let lightM = GalleryVariant(appearance: .light, textSize: .medium, language: "en")
    private static let darkM = GalleryVariant(appearance: .dark, textSize: .medium, language: "en")
    private static let lightXL = GalleryVariant(appearance: .light, textSize: .extraLarge, language: "en")

    private static let expectedStates: [String: [String]] = [
        "settings.connected-apps": ["connected", "not-connected", "sign-in-expired", "automations"],
        "settings.apps.sheet.google": ["start", "waiting", "failed", "limit"],
        "settings.apps.sheet.linear": ["start", "waiting", "failed"],
        "settings.apps.sheet.jira": ["start", "checking", "failed", "insecure"],
        "settings.apps.sheet.zapier": ["start", "failed", "connected"],
        "settings.apps.sheet.webhook": ["start", "insecure", "testing", "tested", "failed"],
        "settings.apps.sheet.webhook-edit": ["start", "testing", "tested", "failed"],
        "settings.apps.sheet.disconnect": ["google", "linear", "zapier"],
        "settings.apps.sheet.remove": ["jira", "webhook"],
        "settings.apps.sheet.missing": ["start"],
        "actions.menu-bar-dot": ["waiting", "none"],
        "settings.connected-account": [
            "not-connected", "connected", "no-team", "expired", "list-failed", "disconnect-failed", "long-names",
            "narrow", "narrow-expired", "narrow-list-failed",
        ],
        "settings.connected-account.window": [
            "consent", "waiting", "failed", "offline", "unfinished", "port", "choose", "chosen", "twelve-teams",
            "long-team", "no-team", "disconnect",
        ],
    ]

    private static var scenes: [GalleryScene] {
        ShellGallery.galleryScenes.filter { expectedStates[$0.id] != nil }
    }

    @Test func theScenesAreValidAndHaveTheirStates() {
        let scenes = Self.scenes
        #expect(GalleryScene.validationProblems(scenes).isEmpty, "\(GalleryScene.validationProblems(scenes))")
        #expect(Set(scenes.map(\.id)) == Set(Self.expectedStates.keys))
        for scene in scenes {
            #expect(scene.states.map(\.id) == Self.expectedStates[scene.id], "\(scene.id)")
        }
        #expect(GalleryScene.validationProblems(GalleryCatalog.scenes).isEmpty)
    }

    @Test func everyStateDrawsAndNoTwoStatesOfASceneLookTheSame() async throws {
        for scene in Self.scenes {
            var byPicture: [String: [String]] = [:]
            for state in scene.states {
                var pictures: [String] = []
                for variant in [Self.lightM, Self.darkM, Self.lightXL] {
                    let bitmap = try await GalleryRenderer.render(state, variant)
                    #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0, "\(scene.id)/\(state.id) is empty")
                    pictures.append(GalleryGoldens.sha256(try GalleryRenderer.pngData(bitmap)))
                }
                #expect(pictures[0] != pictures[1], "\(scene.id)/\(state.id) is the same in light and dark")
                byPicture[pictures[0], default: []].append(state.id)
            }
            #expect(
                byPicture.values.allSatisfy { $0.count == 1 },
                "\(scene.id): these states draw the same picture: \(byPicture.values.filter { $0.count > 1 })")
        }
    }

    /// "Connect" and "Add" are off while a check runs; faded they could not be read (1.5:1).
    @Test func theSheetsSwitchedOffButtonsStayReadable() throws {
        var root = URL(filePath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let parts = try String(
            contentsOf: root.appending(path: "Sources/LintelApp/Settings/ConnectedApps/ConnectedAppsSheetParts.swift"),
            encoding: .utf8)
        let row = try #require(parts.firstRange(of: "HStack(spacing: 8) {"))
        let frame = try #require(parts.firstRange(of: ".padding(20)"))
        #expect(parts[row.upperBound..<frame.lowerBound].contains(".lintelReadableDisabledButtons()"))
    }

    /// An intent carries tokens and webhook addresses: printing or dumping it must not show them.
    @Test func aSheetIntentNeverPrintsWhatWasTyped() {
        let intents: [ConnectSheetIntent] = [
            .connectJira(site: "s.example", email: "a@b.example", token: "secret-token"),
            .connectZapier(token: "secret-token"),
            .addWebhook(name: "n", address: "https://hooks.example/secret-token", secret: "secret-token"),
            .testWebhook(name: "n", address: "https://hooks.example/secret-token", secret: "secret-token"),
        ]
        for intent in intents {
            var dumped = ""
            dump(intent, to: &dumped)
            for text in ["\(intent)", String(reflecting: intent), dumped] {
                #expect(!text.contains("secret-token") && !text.contains("a@b.example"), "\(text)")
            }
        }
    }
}
#endif
