#if DEBUG
import SwiftUI

/// DEBUG only: the design gallery scene of the shared button styles (LIN-144). It draws the real styles over fictional
/// labels. The pointer and the keyboard focus are not in a picture: hover, press and the focus ring are checked on the
/// running app.
@MainActor enum LintelButtonsGallery {
    static var scene: GalleryScene {
        GalleryScene(id: "ui.buttons", title: "Lintel button styles", states: states)
    }

    /// `en` or `pl`, from the process (`GalleryRenderer.processLanguage`).
    private static func text(_ english: String, _ polish: String) -> String {
        GalleryRenderer.processLanguage == "pl" ? polish : english
    }

    /// Polish in both languages: the width the capsules have to survive.
    private static let longPolish = "Otwórz szkic wiadomości i sprawdź wszystkie załączniki przed wysłaniem"

    private static var states: [GalleryState] {
        [
            state(
                "normal",
                "Every button style at rest: primary, secondary, secondary with the destructive role, destructive, the filled destructive confirm, plain without a background, and the round icon button."
            ) { LintelButtonsSheet(label: text("Open draft", "Otwórz szkic")) },
            state("disabled", "Every button style switched off, at 0.45 of its opacity.") {
                LintelButtonsSheet(label: text("Open draft", "Otwórz szkic"), isDisabled: true)
            },
            state(
                "long-polish",
                "Every button style with a long Polish label: the capsule grows and the text wraps instead of being cut."
            ) { LintelButtonsSheet(label: longPolish) },
            state(
                "compact",
                "Two buttons in a column marked as compact: both take the same smaller side padding, so no word breaks."
            ) { LintelCompactSheet(first: text("Open", "Otwórz"), second: text("Copy", "Kopiuj")) },
            state(
                "default-ring",
                "The two buttons of a sheet: Cancel is the default button and carries the accent ring in the capsule's shape."
            ) { LintelDefaultRingSheet(cancel: text("Cancel", "Anuluj"), done: text("Done", "Gotowe")) },
        ]
    }

    private static func state<Content: View>(
        _ id: String, _ summary: String, content: @escaping @MainActor @Sendable () -> Content
    ) -> GalleryState {
        GalleryState(id: id, summary: summary, presentation: .window(width: 560)) { AnyView(content()) }
    }
}

private struct LintelButtonsSheet: View {
    let label: String
    var isDisabled = false

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.m) {
            row("primary") { Button(label) {}.buttonStyle(LintelPrimaryButtonStyle()) }
            row("secondary") { Button(label) {}.buttonStyle(LintelSecondaryButtonStyle()) }
            row("secondary, destructive role") {
                Button(label, role: .destructive) {}.buttonStyle(LintelSecondaryButtonStyle())
            }
            row("destructive") { Button(label) {}.lintelDestructiveButton() }
            row("destructive, filled") {
                Button(label) {}.buttonStyle(LintelDestructiveProminentButtonStyle())
            }
            row("plain") { Button(label) {}.buttonStyle(LintelPlainButtonStyle()) }
            row("round") {
                Button {
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(LintelCircleButtonStyle(accessibilityLabel: Text(verbatim: label)))
            }
        }
        .disabled(isDisabled)
        .padding(LintelSpacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LintelBrand.windowBackground)
    }

    private func row(_ name: String, @ViewBuilder button: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: LintelSpacing.xs) {
            Text(verbatim: name)
                .font(textSize.lintelFont(.caption))
                .foregroundStyle(LintelBrand.secondaryText)
            button()
        }
    }
}

private struct LintelCompactSheet: View {
    let first: String
    let second: String

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        HStack(spacing: LintelSpacing.s) {
            Button(first) {}.buttonStyle(LintelSecondaryButtonStyle())
            Button(second) {}.buttonStyle(LintelSecondaryButtonStyle())
        }
        .lintelCompactButtons()
        .frame(width: (150 * textSize.scale).rounded(), alignment: .leading)
        .padding(LintelSpacing.l)
        .background(LintelBrand.windowBackground)
    }
}

private struct LintelDefaultRingSheet: View {
    let cancel: String
    let done: String

    var body: some View {
        HStack(spacing: LintelSpacing.s) {
            Spacer()
            Button(cancel) {}
                .buttonStyle(LintelSecondaryButtonStyle())
                .lintelDefaultButtonRing()
            Button(done) {}
                .buttonStyle(LintelPrimaryButtonStyle())
        }
        .padding(LintelSpacing.l)
        .background(LintelBrand.windowBackground)
    }
}
#endif
