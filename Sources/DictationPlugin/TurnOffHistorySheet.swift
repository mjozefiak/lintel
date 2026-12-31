import LintelUI
import SwiftUI

/// The question asked when the history is switched off and has entries: keep them (they still age out) or delete
/// them. Three buttons one under the other: side by side they do not fit in Polish or at the largest text.
struct TurnOffHistorySheet: View {
    /// How many entries the history holds, the ones in Recently deleted included.
    let entries: Int
    /// "Keep for": how long a kept entry stays.
    let days: Int
    /// Copies of dictations that Notes keeps whatever is chosen here.
    let keptCopies: Int
    /// Notes cannot be opened, so its copies cannot be counted.
    let copiesUnreadable: Bool
    let keep: () -> Void
    let delete: () -> Void
    let cancel: () -> Void

    @Environment(\.lintelTextSize) private var textSize

    /// One paragraph of three sentences.
    static func detail(entries: Int, days: Int) -> String {
        [
            String(
                localized: "There are \(entries) entries.",
                comment: "Turn-off-history question: how many dictations the history holds"),
            String(
                localized: "Entries you keep are removed \(days) days after they were dictated.",
                comment: "Turn-off-history question: when the kept entries go"),
            String(
                localized: "Deleted entries can’t be restored.",
                comment: "Turn-off-history question: what deleting the old entries means"),
        ].joined(separator: " ")
    }

    /// What the question says of Notes: that it is locked, or how many copies stay; `nil` with no copy.
    static func notesLine(keptCopies: Int, copiesUnreadable: Bool) -> String? {
        if copiesUnreadable { return String(localized: DestructiveConfirmation.notesLocked) }
        guard keptCopies > 0 else { return nil }
        return String(
            localized: "\(keptCopies) copies in Notes are kept. They stay until you delete them there.",
            comment: "Confirmation sheet: how many edited or commented copies stay in Notes")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LintelSpacing.m) {
            Text(
                "Turn off dictation history?",
                comment: "Settings → Dictation: question asked when the history is switched off and has entries"
            )
            .font(textSize.font(.headline))
            .fixedSize(horizontal: false, vertical: true)
            explanation(Text(verbatim: Self.detail(entries: entries, days: days)))
            if let line = Self.notesLine(keptCopies: keptCopies, copiesUnreadable: copiesUnreadable) {
                explanation(Text(verbatim: line))
            }
            VStack(spacing: LintelSpacing.s) {
                Button(action: keep) {
                    Text(
                        "Keep Old Entries",
                        comment: "Turn-off-history question: the default button, the history goes off and entries stay"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(LintelPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                Button(role: .destructive, action: delete) {
                    Text(
                        "Delete Old Entries",
                        comment: "Turn-off-history question: the history goes off and every entry is deleted"
                    )
                    .frame(maxWidth: .infinity)
                }
                .lintelDestructiveButton()
                Button(action: cancel) {
                    Text("Cancel", comment: "Confirmation sheet button that keeps everything as it is")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(LintelSecondaryButtonStyle())
            }
        }
        // Escape cancels, also when a focused control swallows the shortcut.
        .background {
            Button(action: cancel) { EmptyView() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onExitCommand(perform: cancel)
        .padding(20)
        .frame(width: 380)
        .presentationBackground(LintelBrand.windowBackground)
    }

    private func explanation(_ text: Text) -> some View {
        text
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}
