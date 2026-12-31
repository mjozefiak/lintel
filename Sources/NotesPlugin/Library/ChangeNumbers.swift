import LintelKit

/// What was read under another number is not shown again. Each source has its own; one more is shared by all of
/// them, for Notes' data being erased and for the set of sources changing.
struct ChangeNumbers: Equatable, Sendable {
    private var shared = 0
    private var sources: [PluginID: Int] = [:]

    func of(_ source: PluginID) -> Int { shared + sources[source, default: 0] }

    /// `source` keeps the number it had in `old`: what is shown of it was read under that one.
    mutating func keep(_ source: PluginID, from old: ChangeNumbers) {
        sources[source] = old.of(source) - shared
    }

    /// `nil` raises the shared number.
    mutating func raise(_ changed: Set<PluginID>?) {
        guard let changed else {
            shared += 1
            return
        }
        for source in changed { sources[source, default: 0] += 1 }
    }
}
