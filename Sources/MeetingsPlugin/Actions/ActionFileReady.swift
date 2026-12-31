/// Whether a mail whose only question is the file the user promised is ready (owner decision 88 A, 2026-12-28).
enum ActionFileReady {
    /// The one switch. On, such a mail stands as ready, keeps its "Add a file" note for good, opens as a draft only, also
    /// with a connected account, and its button says that the file is to add.
    static let isEnabled = true
}
