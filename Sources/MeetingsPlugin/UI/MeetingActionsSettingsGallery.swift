#if DEBUG
import Foundation
import LintelSpeech
import LintelUI
import SwiftUI

/// DEBUG only: the gallery scene of the actions card of Settings → Meetings (spec `2026-12-09-post-meeting-actions`,
/// "Every screen and state of the prototype", `settings.meetings.actions`). Each state draws the real card over a
/// made-up value; no model is looked up or downloaded and no server is probed. The `app-` states offer what the running
/// app offers today, the others draw the whole design.
@MainActor enum MeetingActionsSettingsGallery {
    static let sceneID = "settings.meetings.actions"

    private static let modelName = "Qwen3.6 35B"
    private static let modelBytes: Int64 = 22_100_000_000

    private static func value(_ change: (inout MeetingActionsSettingsState) -> Void = { _ in })
        -> MeetingActionsSettingsState
    {
        var state = MeetingActionsSettingsState()
        state.modelName = modelName
        state.modelBytes = modelBytes
        change(&state)
        return state
    }

    /// As the running app builds it on a Mac with the model's memory: no own server, retention or calendar.
    private static func app(_ change: (inout MeetingActionsSettingsState) -> Void = { _ in })
        -> MeetingActionsSettingsState
    {
        value {
            $0.offers = .download
            $0.localModel = .downloadable
            $0.writer = .claude
            change(&$0)
        }
    }

    /// The running app on a Mac below the model's memory: Claude is the only one there is.
    private static func smallMac(_ change: (inout MeetingActionsSettingsState) -> Void = { _ in })
        -> MeetingActionsSettingsState
    {
        app {
            $0.localModel = .tooWeak
            change(&$0)
        }
    }

    /// The running app while nothing was chosen.
    private static func unchosen(_ state: inout MeetingActionsSettingsState) { state.writer = nil }

    /// A Mac without the model: nothing finds actions.
    private static func noModel(_ state: inout MeetingActionsSettingsState) {
        state.localModel = .downloadable
        state.writer = nil
    }

    private static func tooWeak(_ state: inout MeetingActionsSettingsState) {
        state.localModel = .tooWeak
        state.writer = nil
    }

    static var scene: GalleryScene {
        GalleryScene(
            id: sceneID, title: "Settings → Meetings → Actions",
            states: [
                state("app-on", "The app, switch on: Claude is chosen for the actions.", app()),
                state(
                    "app-tracker", "With Linear or Jira connected: the help under the switch speaks of tickets.",
                    app { $0.takesTasks = true }),
                state("app-off", "The app, switch off: only the switch.", app { $0.findsActions = false }),
                state(
                    "app-only-claude",
                    "A small Mac, nothing chosen: Only Claude can find actions and why, with Use Claude and Not now.",
                    smallMac { unchosen(&$0) }),
                state(
                    "app-offer",
                    "A Mac that can run the model, nothing chosen: the download, what the model misses, Use Claude.",
                    app { unchosen(&$0) }),
                state(
                    "app-model-ready",
                    "The model is here and nothing is chosen: what it misses, Use This Mac, Use Claude, Not now.",
                    app {
                        unchosen(&$0)
                        $0.localModel = .installed
                    }),
                state(
                    "app-model-chosen", "The model on this Mac is chosen: Ready, and under the row what it misses.",
                    app {
                        $0.writer = .thisMac
                        $0.localModel = .installed
                    }),
                state(
                    "app-paused-can-run-the-model", "After Not now on a Mac that can run the model: Choose….",
                    app {
                        unchosen(&$0)
                        $0.saidNotNow = true
                    }),
                state(
                    "app-only-claude-notes-away",
                    "The same while Claude writes the notes: nothing is said of this Mac.",
                    smallMac {
                        unchosen(&$0)
                        $0.notesOnThisMac = false
                    }),
                state(
                    "app-claude-writes-notes-before-the-news",
                    "Claude writes the notes and the news about actions was not shown yet: it says when it starts.",
                    smallMac {
                        unchosen(&$0)
                        $0.notesOnThisMac = false
                        $0.startsWithTheNotice = true
                    }),
                state(
                    "app-paused", "A small Mac after Not now: only Claude can find actions, with Change….",
                    smallMac {
                        unchosen(&$0)
                        $0.saidNotNow = true
                    }),
                state(
                    "app-consent", "A small Mac, Use Claude…: the consent before anything is chosen.",
                    smallMac {
                        unchosen(&$0)
                        $0.choiceStep = .claudeConsent
                    }),
                state(
                    "app-consent-checking", "Use Claude was clicked: Claude Code is looked at, nothing is stored yet.",
                    smallMac {
                        unchosen(&$0)
                        $0.choiceStep = .claudeConsent
                        $0.isChecking = true
                    }),
                state(
                    "app-consent-missing", "No Claude Code: what is missing and How to Install; nothing is stored.",
                    smallMac {
                        unchosen(&$0)
                        $0.choiceStep = .claudeConsent
                        $0.problem = .notInstalled
                    }),
                state(
                    "app-consent-signed-out", "Claude Code is not signed in: the command and Copy Command.",
                    smallMac {
                        unchosen(&$0)
                        $0.choiceStep = .claudeConsent
                        $0.problem = .notSignedIn
                    }),
                state(
                    "app-change", "The app, Change… with Claude chosen: Stop Using Claude.",
                    app { $0.isChanging = true }),
                state(
                    "app-server", "The app with the user's server on this Mac stored as the writer.",
                    app { $0.writer = .server("127.0.0.1:11434") }),
                state("strong", "The actions model is installed: This Mac, Ready.", value()),
                state(
                    "strongdl",
                    "A Mac that can run the model and has not downloaded it (R1): Download first, Claude, My server, Not now.",
                    value { noModel(&$0) }),
                state(
                    "downloading", "The download runs, with progress and Cancel.",
                    value {
                        noModel(&$0)
                        $0.localModel = .downloading(done: 9_100_000_000)
                    }),
                state(
                    "weak", "A Mac below the memory floor (D8): Claude, My server or Not now; no download.",
                    value { tooWeak(&$0) }),
                state(
                    "paused", "After Not now (I7): only the quiet \"Actions are paused\" bar.",
                    value {
                        tooWeak(&$0)
                        $0.saidNotNow = true
                    }),
                state(
                    "choice-claude", "Use Claude…: the consent before anything is chosen (D11), its list closed.",
                    value {
                        tooWeak(&$0)
                        $0.choiceStep = .claudeConsent
                    }),
                state(
                    "choice-claude-expanded", "The consent with \"What exactly is sent\" open.",
                    value {
                        tooWeak(&$0)
                        $0.choiceStep = .claudeConsent
                        $0.consentStartsExpanded = true
                    }),
                state(
                    "choice-server", "Use My Server…: the address on this Mac and what the probe found (D22).",
                    value {
                        tooWeak(&$0)
                        $0.choiceStep = .serverAddress("http://127.0.0.1:11434", modelsFound: 2)
                    }),
                state(
                    "claude", "Claude is chosen; the calendar switch is on and done actions stay forever.",
                    value {
                        $0.localModel = .tooWeak
                        $0.writer = .claude
                        $0.usesCalendar = true
                        $0.inboxDays = 0
                    }),
                state(
                    "server", "The user's server on this Mac is chosen; the calendar switch is off (default).",
                    value {
                        $0.localModel = .tooWeak
                        $0.writer = .server("127.0.0.1:11434")
                    }),
            ])
    }

    static let downloadSceneID = "settings.meetings.actions-download"

    /// As the running app builds it with the download of the model.
    private static func offering(_ change: (inout MeetingActionsSettingsState) -> Void) -> MeetingActionsSettingsState {
        value {
            $0.offers = .download
            noModel(&$0)
            change(&$0)
        }
    }

    static var downloadScene: GalleryScene {
        GalleryScene(
            id: downloadSceneID, title: "Settings → Meetings → Actions: the model download",
            states: [
                state("choice", "A Mac that can run the model: Download with its size first.", offering { _ in }),
                state(
                    "running", "The download runs: progress and Cancel.",
                    offering { $0.localModel = .downloading(done: 9_100_000_000) }),
                state(
                    "stopped", "Cancelled or closed part of the way: Continue Download with what is left.",
                    offering { $0.remainingBytes = 13_000_000_000 }),
                state(
                    "failed", "The network went away: why, and Try Again.",
                    offering {
                        $0.remainingBytes = 13_000_000_000
                        $0.downloadFailure = MeetingsModelMessages.message(for: URLError(.notConnectedToInternet))
                    }),
                state(
                    "no-space", "The disk is too full: what it needs, Check Again, no Download.",
                    offering { $0.spaceShortage = ModelSpaceCheck(needed: 23_100_000_000, available: 4_000_000_000) }),
                state(
                    "weak", "A Mac below the memory floor: why, and no Download.",
                    offering { $0.localModel = .tooWeak }),
                state(
                    "change", "Claude finds actions and Change… is open: the model can still be downloaded.",
                    offering {
                        $0.writer = .claude
                        $0.isChanging = true
                    }),
                state(
                    "running-claude", "The download runs while Claude is still the one that finds actions.",
                    offering {
                        $0.writer = .claude
                        $0.localModel = .downloading(done: 9_100_000_000)
                    }),
                state(
                    "installed", "The model is here and This Mac finds the actions: Ready, no sentence.",
                    offering {
                        $0.writer = .thisMac
                        $0.localModel = .installed
                    }),
                state(
                    "installed-claude",
                    "The model arrived and Claude is still chosen: one sentence, Use This Mac under it and nothing else to change.",
                    offering {
                        $0.writer = .claude
                        $0.localModel = .installed
                    }),
            ])
    }

    private static func state(_ id: String, _ summary: String, _ content: MeetingActionsSettingsState) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: SettingsLayout.mainColumnWidth)) {
            AnyView(
                SettingsPane {
                    MeetingActionsSection(actions: MeetingActionsSettings(state: content))
                }
                .environment(\.lintelRingMotion, .frozen))
        }
    }
}
#endif
