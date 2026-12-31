import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Synchronization
import Testing

@testable import DictationPlugin
@testable import FilesPlugin
@testable import LintelApp

/// The plugins' lines above the results, in the real `StatusRow` at the panel's width with their real buttons: the
/// whole text shows, and the row is as tall as `PanelModel` counts it (`Metrics.statusHeight`), in both languages and
/// at every text size. No window is made. `swift test` has no compiled string catalog, so the texts of both languages
/// are read from the catalog by the keys of the plugins' own resources.
@Suite struct StatusRowFitTests {
    private enum Language: String, CaseIterable {
        case english = "en"
        case polish = "pl"

        var locales: [Locale] {
            switch self {
            case .english: [Locale(identifier: "en_US"), Locale(identifier: "en_GB")]
            case .polish: [Locale(identifier: "pl_PL")]
            }
        }
    }

    /// The width the panel gives a row: the list's padding on both sides of the result list.
    private static let rowWidth = PanelModel.Metrics.width - 2 * PanelModel.Metrics.listPadding

    @Test func theDictationHistoryNoticeIsWholeAtEverySize() throws {
        let catalog = try Catalog()
        for language in Language.allCases {
            for locale in language.locales {
                for size in TextSize.allCases {
                    let day = Self.widestDay(locale, size: size)
                    for count in [1, 128, 1000] {
                        let notice = DictationHistoryNotice(count: count, date: Date())
                        let status = notice.status(openSettings: {}, dismiss: {})
                        let message = String(
                            format: try catalog.value(status.message.key, language.rawValue), locale: locale,
                            day as NSString, count)
                        try Self.expectWhole(
                            try catalog.localized(status, message: message, language.rawValue), size: size,
                            "\(locale.identifier) \(size.rawValue) \(count)")
                    }
                }
            }
        }
    }

    @Test func theFileSearchLinesAreWholeAtEverySize() throws {
        let catalog = try Catalog()
        for language in Language.allCases {
            let locale = language.locales[0]
            for size in TextSize.allCases {
                for status in Self.fileStatuses() {
                    var message = try catalog.value(status.message.key, language.rawValue)
                    if message.contains("%@") {
                        message = String(
                            format: message, locale: locale, 8_888_888.formatted(.number.locale(locale)) as NSString)
                    }
                    try Self.expectWhole(
                        try catalog.localized(status, message: message, language.rawValue), size: size,
                        "\(status.id) \(language.rawValue) \(size.rawValue)")
                }
            }
        }
    }

    /// The setup notice, both progress lines and the Full Disk Access notice, as the plugin builds them.
    private static func fileStatuses() -> [SearchStatus] {
        func statuses(_ phase: IndexStatus.Phase, setupCompleted: Bool, access: PermissionStatus) -> [SearchStatus] {
            FilesPlugin.statuses(
                status: IndexStatus(phase: phase, count: 8_888_888), setupCompleted: setupCompleted,
                fullDiskAccess: access, noticeDismissed: false, openAccessSettings: {}, dismissNotice: {})
        }
        return statuses(.waiting, setupCompleted: false, access: .denied)
            + statuses(.loading, setupCompleted: true, access: .granted)
            + statuses(.scanning, setupCompleted: true, access: .denied)
    }

    /// The longest "day and month" of a year as this size draws it.
    private static func widestDay(_ locale: Locale, size: TextSize) -> String {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size.nsFont(.subheadline).pointSize, weight: .regular)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt).day().month(.wide)
        let start = Date(timeIntervalSince1970: 1_798_804_800 + 43_200)
        let days = (0..<365).map { start.addingTimeInterval(Double($0) * 86_400).formatted(format) }
        return days.max { $0.size(withAttributes: [.font: font]).width < $1.size(withAttributes: [.font: font]).width }
            ?? ""
    }

    private static func expectWhole(
        _ status: SearchStatus, size: TextSize, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let drawn = try draw(status, size: size)
        // The message and every button title were drawn and probed.
        #expect(drawn.texts.count >= 1 + status.actions.count, comment, sourceLocation: sourceLocation)
        let truncated = drawn.texts.filter(\.isTruncated).count
        #expect(truncated == 0, comment, sourceLocation: sourceLocation)
        // Only the message may take a second line, so no button is squeezed.
        let wrapped = drawn.texts.filter { $0.lines > 1 }.count
        #expect(wrapped <= 1, comment, sourceLocation: sourceLocation)
        // The hosting view rounds the height up to a whole point.
        #expect(
            abs(drawn.height - PanelModel.Metrics.statusHeight * size.scale) < 1,
            "\(comment): \(drawn.height) pt", sourceLocation: sourceLocation)
    }

    private static func draw(_ status: SearchStatus, size: TextSize) throws -> (texts: [DrawnText], height: CGFloat) {
        let log = DrawLog()
        let row = StatusRow(status: PanelStatus(pluginID: "test", status: status), textSize: size) { _ in }
            .textRenderer(TruncationProbe(log: log))
            .dynamicTypeSize(size.dynamicTypeSize)
            .frame(width: rowWidth)
            .fixedSize(horizontal: false, vertical: true)
        let hosting = NSHostingView(rootView: row)
        let height = hosting.fittingSize.height
        hosting.frame = NSRect(x: 0, y: 0, width: rowWidth, height: height)
        hosting.layoutSubtreeIfNeeded()
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        return (log.texts, height)
    }

    private struct Catalog {
        private let strings: [String: [String: Any]]

        init() throws {
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Resources/Localizable.xcstrings")
            let catalog = try #require(
                try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            strings = try #require(catalog["strings"] as? [String: [String: Any]])
        }

        func value(_ key: String, _ language: String) throws -> String {
            let localizations = try #require(strings[key]?["localizations"] as? [String: [String: Any]], "\(key)")
            let unit = localizations[language]?["stringUnit"] as? [String: Any]
            return try #require(unit?["value"] as? String, "\(key) \(language)")
        }

        /// The plugin's line in one language: the given message and the catalog's button titles.
        func localized(_ status: SearchStatus, message: String, _ language: String) throws -> SearchStatus {
            SearchStatus(
                id: status.id, symbolName: status.symbolName, message: Self.verbatim(message), style: status.style,
                actions: try status.actions.map {
                    SearchStatusAction(
                        id: $0.id, title: Self.verbatim(try value($0.title.key, language)), kind: $0.kind)
                })
        }

        /// A resource with no catalog entry shows its key, which is the text itself.
        private static func verbatim(_ text: String) -> LocalizedStringResource {
            LocalizedStringResource(String.LocalizationValue(text))
        }
    }
}

private struct DrawnText: Sendable {
    var isTruncated: Bool
    var lines: Int
}

private nonisolated final class DrawLog: Sendable {
    private let storage = Mutex<[DrawnText]>([])
    var texts: [DrawnText] { storage.withLock { $0 } }
    func add(_ text: DrawnText) { storage.withLock { $0.append(text) } }
}

/// Reports what SwiftUI laid out for every `Text` under it, then draws it unchanged.
private nonisolated struct TruncationProbe: TextRenderer {
    let log: DrawLog

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        log.add(DrawnText(isTruncated: layout.isTruncated, lines: layout.count))
        for line in layout { context.draw(line) }
    }
}
