import SwiftUI

/// What the sidebar's Record button offers. `recording` covers a start in progress and a running recording: both are
/// stopped from the pill, so the button only says so and takes no press.
public enum SidebarRecordState: Equatable, Sendable {
    case ready
    case recording
}

/// The Record button at the top of the main window's sidebar (LIN-144): an accent capsule with its word on the left
/// and a still wave on the right; in the slim rail an accent circle with the wave as its symbol. While a recording
/// runs it is neutral (`fill`, not the selection tint, so it does not read as a second selected row).
public struct SidebarRecordButton: View {
    /// The colours of one state: the capsule, its word and its wave.
    struct Colors: Equatable {
        var background: Color
        var word: Color
        var wave: Color
    }

    static func colors(for state: SidebarRecordState) -> Colors {
        switch state {
        case .ready: Colors(background: LintelBrand.accent, word: LintelBrand.onAccent, wave: LintelBrand.onAccent)
        case .recording: Colors(background: LintelBrand.fill, word: LintelBrand.ink, wave: LintelBrand.accentText)
        }
    }

    private let state: SidebarRecordState
    private let action: () -> Void
    @Environment(\.lintelTextSize) private var textSize
    @Environment(\.lintelSidebarRail) private var rail

    public init(state: SidebarRecordState, action: @escaping () -> Void) {
        self.state = state
        self.action = action
    }

    /// The word on the button, and in the rail its tooltip and what VoiceOver says.
    public static func title(for state: SidebarRecordState) -> String {
        switch state {
        case .ready:
            String(localized: "sidebar.record", defaultValue: "Record", comment: "Main window sidebar: record button")
        case .recording:
            String(
                localized: "sidebar.recording", defaultValue: "Recording",
                comment: "Main window sidebar: the record button while a recording runs")
        }
    }

    public var body: some View {
        let title = Self.title(for: state)
        Group {
            if rail {
                Button(action: action) {
                    Image(systemName: "waveform")
                }
                .buttonStyle(
                    LintelCircleButtonStyle(
                        accessibilityLabel: Text(verbatim: title), look: state == .ready ? .accent : .status)
                )
                .help(title)
                .frame(maxWidth: .infinity)
            } else {
                Button(action: action) {
                    HStack(spacing: LintelSpacing.s) {
                        Text(verbatim: title)
                        Spacer(minLength: 0)
                        RecordWave()
                            .foregroundStyle(Self.colors(for: state).wave)
                    }
                    // The style adds its own margin above and below: 36 pt at Medium, as in the design.
                    .frame(maxWidth: .infinity, minHeight: LintelButtonMetrics.height(textSize))
                }
                .buttonStyle(SidebarRecordButtonStyle(state: state))
            }
        }
        .disabled(state == .recording)
    }
}

/// Ready: the accent capsule. Recording: the neutral one, which stays readable although the button takes no press.
private struct SidebarRecordButtonStyle: ButtonStyle {
    let state: SidebarRecordState

    func makeBody(configuration: Configuration) -> some View {
        let colors = SidebarRecordButton.colors(for: state)
        LintelCapsuleButton(
            configuration: configuration,
            appearance: LintelCapsuleAppearance(
                text: colors.word, fill: colors.background, hoverOpacity: 0.9, dimsWhenDisabled: state == .ready))
    }
}

/// The wave on the Record button: a picture of sound that never moves and says nothing.
private struct RecordWave: View {
    private static let heights: [CGFloat] = [5, 9, 14, 8, 12, 6, 10, 4]
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(spacing: 1.8 * textSize.scale) {
            ForEach(Array(Self.heights.enumerated()), id: \.offset) { _, height in
                LintelButtonMetrics.capsule
                    .frame(width: 2.6 * textSize.scale, height: height * textSize.scale)
            }
        }
        .accessibilityHidden(true)
    }
}
