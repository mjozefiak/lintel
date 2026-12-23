/// Whether post-meeting actions may run at all (spec `2026-12-09-post-meeting-actions`, "Nothing runs before the
/// feature is visible"). Off until step 2.10, which flips it together with the provider notice: while it is off
/// `ActionsService` queues nothing, so no transcript is sent a second time, and the plugin offers no `ActionSource`.
/// A build has one value; only tests give the service another one.
enum ActionsReleaseGate {
    static let enabled = false
}
