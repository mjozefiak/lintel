#if DEBUG
import SwiftUI

/// Whether a view of the state drawn says that what it shows is not there yet.
struct GalleryPendingKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// What the renderer heard last.
@MainActor final class GalleryPendingBox {
    var isPending = false

    /// Keeps `value` and draws nothing: what `GalleryRoot` puts behind its content.
    func hold(_ value: Bool) -> Color {
        isPending = value
        return .clear
    }
}

extension View {
    /// Says that what this state shows is not there yet, as a note still being read. `GalleryRenderer` takes no
    /// picture while it does (a skeleton does not change, so it would pass for settled) and fails the state by name
    /// when it never stops saying it.
    public func galleryPending(_ isPending: Bool) -> some View {
        preference(key: GalleryPendingKey.self, value: isPending)
    }
}
#endif
