#if DEBUG
import SwiftUI

/// DEBUG only: the design gallery scene of Lintel's settings container (LIN-147 step 1a). It draws the real
/// `LintelFormStyle` in a `Form` over fictional rows; no pane uses the style yet. The controls keep their own state, so
/// the live gallery can be used to check that they answer.
@MainActor enum SettingsFormGallery {
    static var scene: GalleryScene {
        GalleryScene(id: "ui.settings-form", title: "Settings container: cards and rows", states: states)
    }

    private static var states: [GalleryState] {
        [
            state(
                "rows",
                "Sections as cards: a title, one card with its rows and hairlines, a footer. Switches, a segmented choice, a state in words with a button, explanations under the labels."
            ) { SettingsFormRowsSheet() },
            state(
                "control-under-label",
                "Controls that do not fit beside their label stand under it on the leading edge, in as many lines as they need. No button breaks its text."
            ) { SettingsFormUnderSheet() },
            state(
                "notes",
                "A note belongs to the row above it: no hairline between them and no minimum height. A footer, an error under a field and an explanation."
            ) { SettingsFormNotesSheet() },
            state(
                "to-edges",
                "A list marked \"to the edges\": the selected row reaches both edges of the card and keeps the card's corners."
            ) { SettingsFormEdgesSheet() },
            state(
                "collapsed",
                "A collapsed section is its title only, with no empty card under it."
            ) { SettingsFormCollapsedSheet() },
            state(
                "disabled",
                "A section that is switched off: its rows are dimmed and do not answer, the card stays."
            ) { SettingsFormDisabledSheet() },
        ]
    }

    private static func state<Content: View>(
        _ id: String, _ summary: String, content: @escaping @MainActor @Sendable () -> Content
    ) -> GalleryState {
        let width = SettingsLayout.formColumnWidth + 2 * SettingsLayout.formSideMargin
        return GalleryState(id: id, summary: summary, presentation: .window(width: width)) {
            AnyView(SettingsFormSheet(content: content()))
        }
    }

    /// `en` or `pl`, from the process (`GalleryRenderer.processLanguage`): fictional texts, not the app's catalog.
    fileprivate static func text(_ english: String, _ polish: String) -> String {
        GalleryRenderer.processLanguage == "pl" ? polish : english
    }
}

/// The form as a pane has it, in the column with its side margins, on the window's background.
private struct SettingsFormSheet<Content: View>: View {
    let content: Content

    var body: some View {
        Form { content }
            .formStyle(LintelFormStyle())
            .lintelFormSurfaces()
            .frame(maxWidth: SettingsLayout.formColumnWidth)
            .padding(.horizontal, SettingsLayout.formSideMargin)
            .frame(maxWidth: .infinity)
            .background(LintelBrand.windowBackground)
    }
}

@MainActor private func t(_ english: String, _ polish: String) -> String {
    SettingsFormGallery.text(english, polish)
}

/// A section title as a pane marks it, so it stays a heading; the look is the form's own.
private struct SampleTitle: View {
    let title: String

    var body: some View {
        Text(verbatim: title)
            .accessibilityAddTraits(.isHeader)
            .containerValue(\.lintelSettingsSectionTitle, true)
    }
}

/// A text in the rows' font, as a pane names it: a row outside a label gets none from the form.
private struct SampleText: View {
    let text: String

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Text(verbatim: text).font(textSize.lintelFont(.body))
    }
}

/// A title over its explanation, as a row label.
private struct TitledLabel: View {
    let title: String
    let explanation: String

    var body: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.xxs) {
            Text(verbatim: title)
            Text(verbatim: explanation).settingsExplanation()
        }
    }
}

private struct SampleButton: View {
    let title: String
    var isPrimary = false

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        let label = Text(verbatim: title).font(textSize.font(.callout))
        if isPrimary {
            Button {
            } label: {
                label
            }
            .buttonStyle(LintelPrimaryButtonStyle())
        } else {
            Button {
            } label: {
                label
            }
            .buttonStyle(LintelSecondaryButtonStyle())
        }
    }
}

private struct SettingsFormRowsSheet: View {
    @Environment(\.lintelTextSize) private var textSize
    @State private var opensAtLogin = true
    @State private var showsInDock = false
    @State private var countsWords = true
    @State private var textSizeChoice = TextSize.medium

    var body: some View {
        Section {
            Toggle(isOn: $opensAtLogin) { Text(verbatim: t("Open at login", "Uruchamiaj przy logowaniu")) }
            Toggle(isOn: $showsInDock) { Text(verbatim: t("Show icon in the Dock", "Pokaż ikonę w Docku")) }
            LabeledContent {
                Picker(selection: $textSizeChoice) {
                    ForEach(TextSize.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text(verbatim: t("Text size", "Rozmiar tekstu"))
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            } label: {
                Text(verbatim: t("Text size", "Rozmiar tekstu"))
            }
        }
        Section {
            LabeledContent {
                Label {
                    Text(verbatim: t("Allowed", "Dozwolone"))
                } icon: {
                    Image(systemName: "checkmark").foregroundStyle(LintelBrand.statusOk)
                }
                .settingsValue()
            } label: {
                Text(verbatim: t("Microphone", "Mikrofon"))
            }
            LabeledContent {
                Label(t("Not allowed", "Brak zgody"), systemImage: "exclamationmark.triangle")
                    .font(textSize.lintelFont(.body))
                    .foregroundStyle(LintelBrand.statusAttention)
                SampleButton(title: t("Allow…", "Zezwól…"), isPrimary: true)
            } label: {
                TitledLabel(
                    title: t("Call audio", "Dźwięk rozmówców"),
                    explanation: t("Without it Lintel hears only you.", "Bez tego Lintel słyszy tylko Ciebie."))
            }
        } header: {
            SampleTitle(title: t("Permissions", "Uprawnienia"))
        }
        Section {
            Toggle(isOn: $countsWords) {
                TitledLabel(
                    title: t("Count words and minutes", "Licz słowa i minuty"),
                    explanation: t("Only the numbers of each day, no text.", "Tylko liczby z każdego dnia, bez tekstu.")
                )
            }
            LabeledContent {
                SampleButton(title: t("Export…", "Eksportuj…"))
            } label: {
                Text(verbatim: t("Export all notes", "Eksportuj wszystkie notatki"))
            }
        } header: {
            SampleTitle(title: t("Your data", "Twoje dane"))
        } footer: {
            Text(verbatim: t("Everything stays on this Mac.", "Wszystko zostaje na tym Macu."))
        }
    }
}

private struct SettingsFormUnderSheet: View {
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Section {
            LabeledContent {
                SampleButton(title: t("Allow Microphone", "Zezwól na mikrofon"), isPrimary: true)
                SampleButton(title: t("Open System Settings", "Otwórz Ustawienia systemu"))
                SampleButton(title: t("Test System Audio", "Przetestuj dźwięk systemu"))
            } label: {
                TitledLabel(
                    title: t("System audio recording", "Nagrywanie dźwięku systemu"),
                    explanation: t("Needed for: Meetings", "Potrzebne dla: Spotkania"))
            }
            LabeledContent {
                Text(
                    verbatim: t(
                        "A long value that does not fit beside its label and wraps under it",
                        "Długa wartość, która nie mieści się obok etykiety i zawija się pod nią")
                )
                .settingsValue()
            } label: {
                Text(verbatim: t("Where the recordings are", "Gdzie są nagrania"))
            }
            // A row built by hand on the same layout.
            SettingsRowLayout(textSize: textSize) {
                TitledLabel(
                    title: t("Signed in to the provider", "Zalogowano u dostawcy"),
                    explanation: t("The text of the meeting leaves this Mac.", "Tekst spotkania opuszcza ten Mac.")
                )
                .font(textSize.lintelFont(.body))
                .settingsRowLabel()
                SampleButton(title: t("Check Again", "Sprawdź ponownie"))
                SampleButton(title: t("Use Local", "Użyj Lokalnie"), isPrimary: true)
            }
            SettingsRowLayout(textSize: textSize) {
                SampleButton(title: t("Add App…", "Dodaj aplikację…"))
                SampleButton(title: t("Restore Defaults", "Przywróć domyślne"))
            }
        }
    }
}

private struct SettingsFormNotesSheet: View {
    @Environment(\.lintelTextSize) private var textSize
    @State private var restoresClipboard = true
    @State private var name = "Ada"

    var body: some View {
        Section {
            Toggle(isOn: $restoresClipboard) {
                Text(verbatim: t("Restore the clipboard after pasting", "Przywracaj schowek po wklejeniu"))
            }
            Text(
                verbatim: t(
                    "Lintel pastes through the clipboard and puts back what was there.",
                    "Lintel wkleja przez schowek i przywraca to, co w nim było.")
            )
            .settingsExplanation()
            .settingsNote()
            LabeledContent {
                TextField(text: $name) { Text(verbatim: t("Your name", "Twoje imię")) }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(textSize.lintelFont(.body))
                    .settingsField()
            } label: {
                TitledLabel(
                    title: t("Your name", "Twoje imię"),
                    explanation: t(
                        "Used in notes so tasks get an owner.", "Trafia do notatek, żeby zadania miały osobę."))
            }
            Label {
                Text(verbatim: t("The name could not be saved.", "Nie udało się zapisać imienia."))
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(LintelBrand.statusError)
            }
            .font(textSize.lintelFont(.body))
            .settingsNote()
            LabeledContent {
                Text(verbatim: "3").settingsValue()
            } label: {
                Text(verbatim: t("Kept recordings", "Zachowane nagrania"))
            }
        } footer: {
            Text(verbatim: t("Audio of kept recordings stays on this Mac.", "Dźwięk nagrań zostaje na tym Macu."))
        }
    }
}

private struct SettingsFormEdgesSheet: View {
    private let words = ["Kowalski", "Lintel", "Verdigris"]

    var body: some View {
        Section {
            list(selected: 0).settingsRowToEdges()
        } header: {
            SampleTitle(title: t("Vocabulary", "Słownik"))
        }
        Section {
            SampleText(text: t("A row above the list", "Wiersz nad listą"))
            list(selected: 2).settingsRowToEdges()
        }
    }

    /// Entries with an inset of their own, so only the selection reaches the edges.
    private func list(selected: Int) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                SampleText(text: word)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, SettingsLayout.rowInset)
                    .padding(.vertical, LintelSpacing.s)
                    .background(index == selected ? LintelBrand.windowSelectionTint : .clear)
            }
        }
    }
}

private struct SettingsFormCollapsedSheet: View {
    @State private var expanded = false
    @State private var keeps = true

    var body: some View {
        Section {
            Toggle(isOn: $keeps) { Text(verbatim: t("Keep a history", "Zapisuj historię")) }
        }
        SettingsDisclosureSection(isExpanded: $expanded) {
            Text(verbatim: t("Capture diagnostics", "Diagnostyka nagrywania"))
        } label: {
            Text(verbatim: t("Advanced", "Zaawansowane"))
        }
        Section {
            LabeledContent {
                Text(verbatim: t("None", "Brak")).settingsValue()
            } label: {
                Text(verbatim: t("Apps you muted", "Wyciszone aplikacje"))
            }
        } header: {
            SampleTitle(title: t("Suggestions", "Podpowiedzi"))
        }
    }
}

private struct SettingsFormDisabledSheet: View {
    @State private var keeps = false
    @State private var records = true

    var body: some View {
        Section {
            Toggle(isOn: $keeps) { Text(verbatim: t("Keep a history", "Zapisuj historię")) }
        }
        Section {
            Toggle(isOn: $records) { Text(verbatim: t("Keep images", "Zapisuj obrazy")) }
            LabeledContent {
                SampleButton(title: t("Clear…", "Wyczyść…"))
            } label: {
                Text(verbatim: t("Images in the history", "Obrazy w historii"))
            }
        } header: {
            SampleTitle(title: t("What is kept", "Co jest zapisywane"))
        }
        .disabled(true)
        .opacity(0.5)
    }
}
#endif
