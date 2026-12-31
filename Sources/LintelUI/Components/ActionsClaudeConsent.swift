import SwiftUI

/// What the choice of a writer says before the choice is made, on every screen that offers it while the notes are
/// written on this Mac.
public enum ActionsWriterText {
    public static var chooseWhileNotesAreLocal: LocalizedStringResource {
        LocalizedStringResource(
            "Choose how Lintel finds actions. Your notes are still written on this Mac.",
            comment: "Writer choice: the notes are written on this Mac, whatever finds the actions")
    }

    /// What the model on this Mac misses: the one text of every place where it is chosen or downloaded, and of the
    /// card while it finds the actions.
    public static var modelWarning: LocalizedStringResource {
        LocalizedStringResource(
            "The model on this Mac misses some actions, and a card may have the wrong person or something that was called off. Check every card.",
            comment: "Where the actions model on this Mac is chosen or downloaded, and under its name once chosen")
    }

    /// Under "No actions in this meeting" when the model on this Mac looked.
    public static var modelMissesSome: LocalizedStringResource {
        LocalizedStringResource(
            "The model on this Mac misses some actions.",
            comment: "Actions tab: under no actions, when the model on this Mac looked")
    }

    /// Why a Mac with less memory has no model to choose; `gigabytes` is the least it needs.
    public static func memoryNeeded(_ gigabytes: Int) -> LocalizedStringResource {
        LocalizedStringResource(
            "The actions model needs a Mac with at least \(gigabytes) GB of memory.",
            comment: "Why a small Mac cannot download the actions model")
    }

    /// The title of the choice while Claude is the only one that can be chosen.
    public static var onlyClaudeTitle: LocalizedStringResource {
        LocalizedStringResource(
            "Only Claude can find actions", comment: "Writer choice: title while Claude is the only one to choose")
    }

    /// Under the paused line after "Not now", while Claude is the only one that can be chosen.
    public static var onlyClaudeCanFindThem: LocalizedStringResource {
        LocalizedStringResource(
            "Only Claude can find them, once you choose it for actions.",
            comment: "Settings → Meetings: under Actions are paused, while Claude is the only one to choose")
    }

    /// Under the title of the choice while Claude writes the notes and the information that it finds actions too is
    /// still to be shown: showing it starts the search, with no click.
    public static var startsWithTheNotice: LocalizedStringResource {
        LocalizedStringResource(
            "Claude writes your notes, so it will look for actions in new meetings too. It starts once the “New” message appears on Start or above the notes list. The transcript of each new meeting then goes to Anthropic once more. If you don’t want this, click “Not now”.",
            comment: "Writer choice: Claude writes the notes and the information about actions was not shown yet")
    }

    /// Under that title. The notes are named only while they are written on this Mac.
    public static func onlyClaude(notesOnThisMac: Bool) -> LocalizedStringResource {
        notesOnThisMac
            ? LocalizedStringResource(
                "Claude starts looking only after you agree. You see what is sent first. Your notes are still written on this Mac.",
                comment: "Writer choice: under Only Claude can find actions, with notes written on this Mac")
            : LocalizedStringResource(
                "Claude starts looking only after you agree. You see what is sent first.",
                comment: "Writer choice: under Only Claude can find actions, with notes written by Claude")
    }
}

/// Which meetings from before the choice of Claude (or of the user's server) go to it by themselves (spec
/// `2026-12-09-post-meeting-actions`; question 85 to the owner).
public enum ActionsBacklog {
    /// `false`: none. A meeting that ended before the choice goes only when the user asks for it on its Actions tab.
    /// `true`, after the owner's yes: also the waiting meetings that ended in the 24 hours before the choice, and the
    /// consent says so. This line is the whole switch.
    public static let sendsLastDay = false
}

/// The second question about a taken back promise (LIN-54): the transcript goes to Claude again, once per withdrawal.
public enum ActionsSecondQuestion {
    /// **The one switch of the second question, off** until its measurement has no miss. On, the list of what is sent
    /// says so.
    public static let isEnabled = false
}

/// What choosing Claude for the notes also allows for the post-meeting actions (spec
/// `2026-12-09-post-meeting-actions`, "Consent", owner decision of 2026-12-28: choosing a model is the consent).
/// `current` is the whole switch.
public enum ClaudeNotesConsent: CaseIterable, Sendable {
    /// The choice covers the notes only: a meeting with notes by Claude waits until the user says that Claude may
    /// find actions too.
    case notesOnly
    /// A choice made under words that name both covers both. An earlier one is told on screen, with no question, and
    /// covers the actions from then on.
    case newChoicesCoverActions
    /// Every choice covers both and nobody is told.
    case everyChoiceCoversActions

    public static let current = ClaudeNotesConsent.newChoicesCoverActions
}

/// The consent for Claude to find the actions of a meeting (spec `2026-12-09-post-meeting-actions`, "Consent"): the
/// title, one sentence and, behind "What exactly is sent", the whole list. Settings → Meetings and the meeting's
/// Actions tab both show this view, so the words are in one place. The buttons that consent or go back
/// are the host's.
public struct ActionsClaudeConsent: View {
    /// One thing the request carries. `ActionsConsentTextTests` holds every field of Lintel's text against one of
    /// these, and every one of these but the last against a field; the last is what the Claude program adds.
    public enum Item: CaseIterable, Sendable {
        case transcript, ownName, tasks, days, language, apps, claudeProgram

        public var text: LocalizedStringResource {
            switch self {
            case .transcript:
                LocalizedStringResource(
                    "The transcript: everything said, with the time and the speaker’s name",
                    comment: "Claude consent, list of what is sent")
            case .ownName:
                LocalizedStringResource(
                    "Which name in the transcript is yours", comment: "Claude consent, list of what is sent")
            case .tasks:
                LocalizedStringResource(
                    "Up to 20 tasks from this meeting’s notes", comment: "Claude consent, list of what is sent")
            // 20: the days of the prompt's list after the meeting day (`ActionsPrompt.calendarDays`), held by the test.
            case .days:
                LocalizedStringResource(
                    "The meeting date and a list of the next 20 days (dates only, nothing from your calendar)",
                    comment: "Claude consent, list of what is sent")
            case .language:
                LocalizedStringResource("The language of the meeting", comment: "Claude consent, list of what is sent")
            case .apps:
                LocalizedStringResource(
                    "The names of your apps (the connected ones, plus your mail app and Calendar on this Mac) and what Lintel can do in them",
                    comment: "Claude consent, list of what is sent")
            // Measured with `scripts/provider-canary`: what the CLI adds that no switch removes.
            case .claudeProgram: ClaudeProgramDisclosure.text
            }
        }
    }

    public static var title: LocalizedStringResource {
        LocalizedStringResource(
            "Your meeting’s transcript goes to Anthropic", comment: "Writer choice: what choosing Claude sends, title")
    }

    public static var summary: LocalizedStringResource {
        LocalizedStringResource(
            "The meeting transcript, speaker names and the tasks from your notes go to Anthropic to find actions. Choosing this is your consent.",
            comment: "Writer choice: what choosing Claude sends")
    }

    /// Said only with `ActionsBacklog.sendsLastDay`.
    public static var backlog: LocalizedStringResource {
        LocalizedStringResource(
            "This also covers meetings from the last 24 hours that are waiting for this choice.",
            comment: "Writer choice: earlier meetings the choice of Claude also sends")
    }

    /// In the list of what is sent only with `ActionsSecondQuestion.isEnabled`. The number is
    /// `ActionWithdrawalCheck.maxAsked`.
    public static var secondQuestion: LocalizedStringResource {
        LocalizedStringResource(
            "When something is called off in the meeting, the transcript may go to Claude once more for each promise taken back, at most 4 times. This way Lintel asks less often whether an action still stands.",
            comment: "Claude consent, list of what is sent")
    }

    /// The points the second question adds to a list of what is sent: none while it is off.
    public static func secondQuestionPoints(isEnabled: Bool) -> [LocalizedStringResource] {
        isEnabled ? [secondQuestion] : []
    }

    /// The sentences under the title, in order.
    public static func paragraphs(includesBacklog: Bool) -> [LocalizedStringResource] {
        includesBacklog ? [summary, backlog] : [summary]
    }

    public static var disclosure: LocalizedStringResource {
        LocalizedStringResource("What exactly is sent", comment: "Claude consent: opens the full list")
    }

    public static var staysOnThisMac: LocalizedStringResource {
        LocalizedStringResource(
            "These stay on this Mac: the audio, the meeting’s title and the rest of your notes.",
            comment: "Claude consent, under the list of what is sent")
    }

    @State private var isExpanded: Bool
    private let includesBacklog: Bool
    private let showsIntro: Bool
    private let includesSecondQuestion: Bool
    @Environment(\.lintelTextSize) private var textSize

    /// `showsIntro` off: only "What exactly is sent" and its list, under a question the host has asked itself.
    public init(
        startsExpanded: Bool = false, includesBacklog: Bool = ActionsBacklog.sendsLastDay, showsIntro: Bool = true,
        includesSecondQuestion: Bool = ActionsSecondQuestion.isEnabled
    ) {
        _isExpanded = State(initialValue: startsExpanded)
        self.includesBacklog = includesBacklog
        self.showsIntro = showsIntro
        self.includesSecondQuestion = includesSecondQuestion
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "lock.fill")
                .foregroundStyle(LintelBrand.secondaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if showsIntro {
                    Text(Self.title).fontWeight(.semibold)
                    let paragraphs = Self.paragraphs(includesBacklog: includesBacklog)
                    ForEach(paragraphs.indices, id: \.self) { index in
                        Text(paragraphs[index]).foregroundStyle(LintelBrand.secondaryText)
                    }
                }
                disclosureButton
                if isExpanded { list }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(textSize.font(.callout))
    }

    private var disclosureButton: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(textSize.font(.caption1, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
                Text(Self.disclosure).fontWeight(.medium)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(
            isExpanded
                ? Text("Expanded", comment: "Disclosure state, spoken")
                : Text("Collapsed", comment: "Disclosure state, spoken"))
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Item.allCases, id: \.self) { item in
                row(bullet: true) { Text(item.text) }
            }
            let more = Self.secondQuestionPoints(isEnabled: includesSecondQuestion)
            ForEach(more.indices, id: \.self) { index in row(bullet: true) { Text(more[index]) } }
            row(bullet: false) { Text(Self.staysOnThisMac).foregroundStyle(LintelBrand.secondaryText) }
                .padding(.top, 2)
        }
        .padding(.leading, 2)
    }

    /// A line of the list; without a bullet its place stays, so the text lines up with the items.
    private func row(bullet: Bool, @ViewBuilder text: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "•").opacity(bullet ? 1 : 0).accessibilityHidden(true)
            text()
        }
        .accessibilityElement(children: .combine)
    }
}
