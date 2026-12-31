import CoreGraphics

/// How the panel shares its height between what stands above My notes and My notes (LIN-145). Pure.
struct RecordingPanelLayout: Equatable {
    /// Not everything fits: the sentence above the pad is not drawn and My notes take less.
    var isShort: Bool
    /// Even then the reminder would be cut below the state: it stands above it, so it is never scrolled away.
    var reminderFirst: Bool
    /// So short that the title and the reminder do not fit together, as under the list in a narrow window at a large
    /// text size (LIN-144): the reminder stands above the title.
    var reminderOnTop = false
    /// A warning that would be scrolled away where it stands: the state, with its button, goes first, above the
    /// reminder and the title, and takes what it needs from My notes (LIN-144).
    var statusFirst = false
    /// The height of the part above My notes. It scrolls when what stands there is taller.
    var topHeight: CGFloat

    /// The least height of My notes at Medium: heading, the line above the pad, a few lines of text.
    static let notesMinimumHeight: CGFloat = 130
    /// The same without the line above the pad: heading and two lines of text.
    static let shortNotesMinimumHeight: CGFloat = 75

    /// `header`, `status` and `reminder` are the heights of the parts, which do not depend on their order; `reminder`
    /// is `nil` when nobody has to be told. `warningInset` is the space above the state when it stands first, and
    /// `nil` when the state is no warning.
    static func make(
        height: CGFloat, header: CGFloat, status: CGFloat, reminder: CGFloat?, spacing: CGFloat, scale: CGFloat,
        warningInset: CGFloat? = nil
    ) -> RecordingPanelLayout {
        let above = header + spacing + status + (reminder.map { spacing + $0 } ?? 0)
        guard above + spacing + notesMinimumHeight * scale > height else {
            return RecordingPanelLayout(isShort: false, reminderFirst: false, topHeight: above)
        }
        // Never nothing above, however short the panel: the state is what the user has to see.
        let room = max(height * 0.4, height - shortNotesMinimumHeight * scale - spacing)
        let reminderFirst = reminder != nil && above > room
        if let warningInset {
            let statusEnd = header + spacing + status + (reminderFirst ? spacing + (reminder ?? 0) : 0)
            if statusEnd > min(above, room) {
                return RecordingPanelLayout(
                    isShort: true, reminderFirst: false, statusFirst: true,
                    topHeight: min(above + warningInset, height, max(room, warningInset + status)))
            }
        }
        return RecordingPanelLayout(
            isShort: true, reminderFirst: reminderFirst,
            reminderOnTop: reminderFirst && header + spacing + (reminder ?? 0) > room, topHeight: min(above, room))
    }
}
