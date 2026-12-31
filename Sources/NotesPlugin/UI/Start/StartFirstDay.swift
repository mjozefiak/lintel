import LintelKit
import LintelUI
import SwiftUI

/// The first day (mockup `vFirst`): "Where shall we start?" and one row per feature that is on, with the shortcut
/// the user really has. A shortcut that is not set leaves no key cap. The meeting and voice note rows are buttons
/// while their recorder is there, and each only starts a recording (`StartRecording`, `StartVoiceRecording`);
/// dictation is held down where the text goes.
struct StartFirstDay: View {
    let features: [StartContent.FirstDayFeature]
    let isNarrow: Bool
    let dictationShortcut: KeyShortcut?
    /// Only its shortcut is used: the command also stops a recording.
    let meetingCommand: CommandInfo?
    let recording: StartRecording
    let openSettings: () -> Void
    let voice: StartVoiceRecording
    /// Without one the voice note row is text.
    var voiceRecorder: (any VoiceRecording)?
    var voiceShortcut: KeyShortcut?

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(spacing: 0) {
            HumView(.idle, size: 112)
                .padding(.bottom, 14)
            Text("Where shall we start?", comment: "Start, first day: the heading")
                .font(textSize.lintelFont(.screenTitle))
                .foregroundStyle(LintelBrand.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(
                "Once you record something, your meetings and last notes show up here.",
                comment: "Start, first day: what the screen will hold"
            )
            .font(textSize.lintelFont(.noteBody))
            .foregroundStyle(LintelBrand.secondaryText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, LintelSpacing.xs * textSize.scale)
            .padding(.bottom, LintelSpacing.xl * textSize.scale)
            if features.isEmpty {
                Text(
                    "Turn on meetings or dictation in Settings.",
                    comment: "Explorer empty state: both recording features are off"
                )
                .font(textSize.lintelFont(.body))
                .foregroundStyle(LintelBrand.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                Button(action: openSettings) {
                    Text("Open Settings", comment: "Explorer empty state: opens Settings")
                }
                .buttonStyle(LintelSecondaryButtonStyle())
                .padding(.top, LintelSpacing.m * textSize.scale)
            } else {
                ForEach(features, id: \.self) { feature in
                    LintelDivider()
                    row(feature)
                }
                LintelDivider()
            }
        }
        .frame(maxWidth: 512 * textSize.scale)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func row(_ feature: StartContent.FirstDayFeature) -> some View {
        switch feature {
        case .dictation:
            content(
                symbol: "mic",
                title: Text("Dictate text in any app", comment: "Start, first day: the dictation row"),
                detail: Text("Hold the shortcut and speak", comment: "Start, first day: how dictation works"),
                shortcut: dictationShortcut
            )
            .accessibilityElement(children: .combine)
        case .meeting:
            let label = content(
                symbol: "person.2",
                title: Text("Record a meeting", comment: "Start, first day: the meeting row"),
                detail: Text(
                    "The notes are ready after the call", comment: "Start, first day: what a recorded meeting gives"),
                shortcut: meetingCommand?.shortcut)
            if recording.isAvailable {
                Button {
                    recording.press()
                } label: {
                    label.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(recording.isBusy)
                .background(OnScreenMarker(recording.place))
            } else {
                label.accessibilityElement(children: .combine)
            }
            if let failure = recording.failure { refusal(failure) }
        case .voiceNote:
            let label = content(
                symbol: "waveform",
                title: Text("Record a voice note", comment: "Start, first day: the voice note row"),
                detail: Text("Say what’s on your mind", comment: "Start, first day: what a voice note is for"),
                shortcut: voiceShortcut)
            if let voiceRecorder {
                Button {
                    voice.press(voiceRecorder)
                } label: {
                    label.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(voice.isBusy)
                if let busy = voice.busySentence { underRow { sentence(busy) } }
            } else {
                label.accessibilityElement(children: .combine)
            }
        }
    }

    /// Why the press did not start a recording, and the way to fix it where there is one.
    private func refusal(_ failure: LiveRecordingFailure) -> some View {
        underRow {
            sentence(StartRecording.sentence(failure))
            if let fix = StartRecording.fix(failure) {
                Button {
                    recording.fixFailure()
                } label: {
                    Text(verbatim: StartRecording.title(fix))
                }
                .buttonStyle(LintelSecondaryButtonStyle())
                .lintelCompactButtons()
                .accessibilityLabel(Text(verbatim: StartRecording.spokenTitle(fix)))
                // Voice Control also answers to the words on the button.
                .accessibilityInputLabels([
                    Text(verbatim: StartRecording.title(fix)), Text(verbatim: StartRecording.spokenTitle(fix)),
                ])
            }
        }
    }

    private func sentence(_ words: String) -> some View {
        Text(verbatim: words)
            .font(textSize.lintelFont(.supporting))
            .foregroundStyle(LintelBrand.ink)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// What is said under a row, level with the row's words, past the symbol.
    private func underRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: LintelSpacing.s * textSize.scale, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 18 * textSize.scale + LintelSpacing.m * textSize.scale)
            .padding(.bottom, 9 * textSize.scale)
    }

    private func content(symbol: String, title: Text, detail: Text, shortcut: KeyShortcut?) -> some View {
        HStack(spacing: LintelSpacing.m * textSize.scale) {
            Image(systemName: symbol)
                .font(textSize.lintelFont(.body))
                .foregroundStyle(LintelBrand.ink)
                .frame(width: 18 * textSize.scale)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: LintelSpacing.xxs * textSize.scale) {
                title
                    .font(textSize.lintelFont(.bodyMedium))
                    .foregroundStyle(LintelBrand.ink)
                    .fixedSize(horizontal: false, vertical: true)
                detail
                    .font(textSize.lintelFont(.supporting))
                    .foregroundStyle(LintelBrand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                // A narrow section has no room beside the words.
                if isNarrow, let shortcut { keyCap(shortcut) }
            }
            Spacer(minLength: 0)
            if !isNarrow, let shortcut { keyCap(shortcut) }
        }
        .padding(.vertical, 9 * textSize.scale)
        .multilineTextAlignment(.leading)
    }

    private func keyCap(_ shortcut: KeyShortcut) -> some View {
        Text(verbatim: NotesWorkspaceModel.display(shortcut))
            .font(textSize.lintelFont(.supportingStrong))
            .foregroundStyle(LintelBrand.ink)
            .fixedSize()
            .padding(.horizontal, LintelSpacing.s * textSize.scale)
            .padding(.vertical, LintelSpacing.xxs * textSize.scale)
            .background(LintelBrand.fill, in: RoundedRectangle(cornerRadius: LintelRadius.small))
    }
}
