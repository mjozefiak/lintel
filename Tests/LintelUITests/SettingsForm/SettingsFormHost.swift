import AppKit
import SwiftUI

@testable import LintelUI

/// A view in an invisible window, with what the settings form reported about itself and the frames of the probed views.
@MainActor final class SettingsFormHost {
    private nonisolated final class Seen: @unchecked Sendable {
        var sections: [SettingsFormReport.Section] = []
        var frames: [SettingsFormReport.Frame] = []
        var probes: [String: CGRect] = [:]
    }

    private let seen = Seen()
    private let window: NSWindow
    private let host: NSHostingView<AnyView>

    var sections: [SettingsFormReport.Section] { seen.sections }
    var cards: [CGRect] { seen.frames.filter { $0.kind == .card }.map(\.rect) }
    var rows: [CGRect] { seen.frames.filter { $0.kind == .row }.map(\.rect) }
    /// The frames of the views marked with `probe(_:)`, in the root's coordinates.
    var probes: [String: CGRect] { seen.probes }

    /// - Parameter offersItsHeight: the view is offered the window's height, as by a host that does not scroll (the
    ///   gallery); otherwise it takes the height it wants.
    init(
        width: CGFloat, height: CGFloat = 900, textSize: TextSize = .medium, offersItsHeight: Bool = false,
        _ view: some View
    ) {
        let seen = seen
        let root =
            view
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: !offersItsHeight)
            .frame(height: height, alignment: .top)
            .coordinateSpace(.named(ProbeKey.space))
            .environment(\.lintelTextSize, textSize)
            .onPreferenceChange(SettingsFormReport.SectionsKey.self) { seen.sections = $0 }
            .onPreferenceChange(SettingsFormReport.FramesKey.self) { seen.frames = $0 }
            .onPreferenceChange(ProbeKey.self) { seen.probes = $0 }
        host = NSHostingView(rootView: AnyView(root))
        window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: width, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
    }

    func layout() {
        host.layoutSubtreeIfNeeded()
    }

    /// The picture of the window's content at one pixel per point.
    func bitmap() throws -> NSBitmapImageRep {
        let size = host.bounds.size
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0,
                bitsPerPixel: 0)
        else { throw CocoaError(.featureUnsupported) }
        bitmap.size = size
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: bitmap)
        }
        return bitmap
    }

    func close() {
        window.contentView = nil
        window.close()
    }
}

struct ProbeKey: PreferenceKey {
    static let space = "settings.form.test"
    static var defaultValue: [String: CGRect] { [:] }
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Reports this view's frame under `name`.
    func probe(_ name: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: ProbeKey.self, value: [name: proxy.frame(in: .named(ProbeKey.space))])
            }
        }
    }
}
