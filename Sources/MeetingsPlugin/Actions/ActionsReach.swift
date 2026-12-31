/// Where the post-meeting actions would take the text of a meeting whose notes are written on this Mac. Settings →
/// Meetings says nothing about what stays on the Mac that this does not allow.
enum ActionsReach: Equatable, Sendable {
    /// The actions are not released, or switched off.
    case off
    /// The actions are on, and nothing is chosen that sends by itself: the model on this Mac, or no writer. An action
    /// the user approves can still go to another app.
    case noWriterOutside
    /// Claude finds them: the text goes to Anthropic.
    case claude
    /// The user's own server finds them. It listens on this Mac, but its model may run somewhere else.
    case server

    /// The text goes on from here without another click.
    var sends: Bool { self == .claude || self == .server }
}

/// What the notes provider's notice and its list say about the actions (`ClaudeNotesConsent`), so that they match what
/// leaves the Mac. Everything is `false` while the actions are not released or switched off.
struct NotesChoiceActions: Equatable, Sendable {
    /// The choice for the notes covers the notes only.
    var saysNotesOnly = false
    /// Claude finds actions with these settings: what that sends is listed.
    var listsWhatActionsSend = false
    /// The choice for the notes is the consent for those actions: the short notice names both.
    var noticeNamesActions = false
}
