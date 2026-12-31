import LintelUI
import Observation
import SwiftUI

/// What Settings → Dictation shows for the numbers of Start, beside the history: one switch and "Clear Numbers…" (spec
/// `2026-12-23-start-screen`, "Numbers"). Made only while Start is released; drawing it opens no file.
@MainActor @Observable
final class DictationNumbersModel {
    @ObservationIgnored private let numbers: DictationNumbers
    @ObservationIgnored private let settings: DictationSettings
    /// Counted up when the switch is pressed: the settings themselves are not observable.
    private var presses = 0
    private(set) var errorMessage: String?

    init(numbers: DictationNumbers, settings: DictationSettings) {
        self.numbers = numbers
        self.settings = settings
    }

    /// `DictationSettings.countsNow`: the history's switch does not change it.
    var countsWords: Bool {
        get {
            _ = presses
            return settings.countsNow
        }
        set {
            settings.setCountsNow(newValue)
            presses += 1
            numbers.switched()
        }
    }

    /// "Clear Numbers": every stored day goes. The returned task is the deletion.
    @discardableResult
    func clear() -> Task<Void, Never> {
        Task {
            do {
                try await numbers.clear()
                errorMessage = nil
            } catch {
                errorMessage = String(
                    localized: "The numbers could not be cleared.",
                    comment: "Dictation settings error when Clear Numbers fails")
            }
        }
    }
}

/// The Clear Numbers question.
enum DictationNumbersSection {
    static let confirmation = DestructiveConfirmation(
        prompt: LocalizedStringResource(
            "Clear the dictation numbers?", comment: "Dictation settings confirmation title"),
        detail: LocalizedStringResource(
            "This deletes the words and time counted for each day. Your dictation history stays. This can’t be undone.",
            comment: "Dictation settings: confirmation text of Clear Numbers"),
        confirmTitle: LocalizedStringResource("Clear Numbers", comment: "Dictation settings confirmation button"))
}

/// "Count words and minutes" and "Clear Numbers…" with its confirmation. Rows only: the card and its heading are the
/// page's.
struct DictationNumbersRows: View {
    @Bindable var model: DictationNumbersModel
    @Environment(\.lintelTextSize) private var textSize
    @State private var confirmsClear = false

    var body: some View {
        Toggle(isOn: $model.countsWords) {
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "Count words and minutes",
                    comment: "Settings → Dictation: switch that counts dictated words per day"
                )
                .font(textSize.font(.body))
                Text(
                    "Stores only each day’s numbers on this Mac, no text. They stay when the history goes.",
                    comment: "Settings → Dictation: help under Count words and minutes"
                )
                .settingsExplanation()
            }
        }
        // The confirmation hangs on the row that is always there.
        LabeledContent {
            Button(role: .destructive) {
                confirmsClear = true
            } label: {
                Text("Clear Numbers…", comment: "Dictation settings button that deletes the dictation numbers")
                    .font(textSize.font(.body))
            }
            .lintelDestructiveButton()
        } label: {
            Text("Numbers", comment: "Settings → Dictation: the row of Clear Numbers")
                .font(textSize.font(.body))
        }
        .destructiveConfirmation(
            isPresented: $confirmsClear, DictationNumbersSection.confirmation, onConfirm: { model.clear() })
        if let message = model.errorMessage {
            Text(message)
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.statusError)
                .settingsNote()
        }
    }
}
