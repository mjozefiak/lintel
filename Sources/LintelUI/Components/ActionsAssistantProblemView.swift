import LintelKit
import SwiftUI

/// Where the help for Claude Code is. The notes' settings and the actions use these.
public enum ClaudeCodeHelp {
    public static let installURL = URL(string: "https://code.claude.com/docs/en/setup")
    public static let releasesURL = URL(string: "https://github.com/mjozefiak/lintel/releases")
    public static let loginCommand = "claude auth login"
}

/// Why Claude cannot find the actions, and the one next step where there is one. Settings → Meetings and the meeting's
/// Actions tab both show this view, so the words are in one place. Choosing or trying again is the host's button.
public struct ActionsAssistantProblemView: View {
    /// What the one button does.
    public enum Step: Equatable, Sendable {
        case open(URL?)
        case copy(String)
    }

    public static func title(of problem: ActionAssistantProblem) -> LocalizedStringResource {
        let name = "Claude Code"
        return switch problem {
        case .notInstalled:
            LocalizedStringResource(
                "\(name) not found", comment: "Settings → Meetings banner: the provider's CLI is missing")
        case .notSignedIn:
            LocalizedStringResource(
                "Sign in to \(name)", comment: "Settings → Meetings banner: the provider's CLI is not signed in")
        case .outdated:
            LocalizedStringResource(
                "This Claude Code is too old",
                comment: "Settings → Meetings banner: the provider's CLI version is too old")
        case .tooNew:
            LocalizedStringResource(
                "This Claude Code is newer than this Lintel supports.",
                comment: "Settings → Meetings banner: the provider's CLI is newer than Lintel knows")
        case .limitReached:
            LocalizedStringResource(
                "Your Claude plan’s limit is reached. Try again when it resets.",
                comment: "Actions: the limit of the user's Claude plan is reached, so the search failed")
        case .modelNotAvailable:
            LocalizedStringResource(
                "Claude says your plan doesn’t include the model Lintel uses.",
                comment: "Actions: Claude refused the model, so the search failed")
        }
    }

    /// `nil` where the title says it all.
    public static func detail(of problem: ActionAssistantProblem) -> LocalizedStringResource? {
        switch problem {
        case .notInstalled:
            LocalizedStringResource(
                "Lintel uses the Claude Code installed on your Mac.", comment: "Actions: Claude Code is missing")
        case .notSignedIn:
            LocalizedStringResource(
                "Run this command in Terminal, then try again.", comment: "Actions: how to sign in to Claude Code")
        case .outdated:
            LocalizedStringResource("Update it, then try again.", comment: "Actions: Claude Code is too old")
        case .tooNew, .limitReached, .modelNotAvailable: nil
        }
    }

    /// `nil` where Lintel has nothing to open or copy: the host's button tries again.
    public static func step(for problem: ActionAssistantProblem) -> Step? {
        switch problem {
        case .notInstalled, .outdated: .open(ClaudeCodeHelp.installURL)
        case .notSignedIn: .copy(ClaudeCodeHelp.loginCommand)
        case .tooNew: .open(ClaudeCodeHelp.releasesURL)
        case .limitReached, .modelNotAvailable: nil
        }
    }

    public static func stepTitle(for problem: ActionAssistantProblem) -> LocalizedStringResource? {
        switch problem {
        case .notInstalled:
            LocalizedStringResource(
                "How to Install", comment: "Settings → Meetings banner button: opens the install page")
        case .notSignedIn:
            LocalizedStringResource("Copy Command", comment: "Settings → Meetings: copies the sign-in command")
        case .outdated:
            LocalizedStringResource(
                "Update Claude Code", comment: "Settings → Meetings banner button: how to update the CLI")
        case .tooNew:
            LocalizedStringResource(
                "Update Lintel", comment: "Settings → Meetings banner button: get a newer Lintel")
        case .limitReached, .modelNotAvailable: nil
        }
    }

    private let problem: ActionAssistantProblem
    private let perform: @MainActor (Step) -> Void
    @Environment(\.lintelTextSize) private var textSize

    public init(problem: ActionAssistantProblem, perform: @escaping @MainActor (Step) -> Void) {
        self.problem = problem
        self.perform = perform
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(LintelBrand.statusAttention)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.title(of: problem)).fontWeight(.semibold)
                if let detail = Self.detail(of: problem) {
                    Text(detail).foregroundStyle(LintelBrand.secondaryText)
                }
                if let step = Self.step(for: problem), let title = Self.stepTitle(for: problem) {
                    if case .copy(let command) = step {
                        Text(verbatim: command).monospaced().textSelection(.enabled)
                    }
                    Button {
                        perform(step)
                    } label: {
                        Text(title).frame(minHeight: 18)
                    }
                    .buttonStyle(LintelSecondaryButtonStyle())
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(textSize.font(.callout))
    }
}
