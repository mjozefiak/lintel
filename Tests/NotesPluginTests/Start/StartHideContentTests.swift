import Foundation
import LintelKit
import Testing

@testable import NotesPlugin

/// Hide content on Start, and what a custom row owes to Accessibility.
@MainActor
@Suite("Start: hidden content")
struct StartHideContentTests {
    private static var sources: [(name: String, lines: [String])] {
        get throws {
            let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Sources/NotesPlugin/UI/Start", directoryHint: .isDirectory)
            let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            return try files.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }.map {
                ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n"))
            }
        }
    }

    /// The views draw a note's title in blocks, rows, tooltips, the "+N" menu and VoiceOver texts. Every one of
    /// them goes through `shown`, which the screen fills with the workspace's masking.
    @Test func titlesAreMaskedEverywhere() throws {
        var drawn = 0
        var masking = 0
        for file in try Self.sources where file.name.hasSuffix("View.swift") || file.name == "StartRecentNotes.swift" {
            for line in file.lines {
                if line.contains("shown: { workspace.shown($0) }") { masking += 1 }
                // The line under an event's title names its guests (LIN-57).
                for title in ["item.title", "presentation.title(", "card.subline", "card.spokenSubline"]
                where line.contains(title) {
                    drawn += 1
                    #expect(line.contains("shown(\(title)"), "\(file.name): \(line)")
                }
            }
        }
        #expect(drawn >= 5)
        #expect(masking == 3)

        let plugin = NotesPlugin(context: makeStartContext())
        #expect(plugin.workspace.shown("Salary talk") == "Salary talk")
        plugin.workspace.toggleHideContent()
        #expect(plugin.workspace.shown("Salary talk") == NotesWorkspaceModel.maskedTitle)
        // The strip with the way back, which Start draws itself.
        #expect(plugin.workspace.strips.contains { $0.id == "hidden" })
    }

    /// A row made pressable by hand is pressable through Accessibility only with an action of its own, so Start makes
    /// things pressable with `Button` and `Menu`, and an element that hides its children says it has nothing to press.
    @Test func everythingPressableIsAButton() throws {
        for file in try Self.sources {
            for (index, line) in file.lines.enumerated() {
                #expect(!line.contains(".onTapGesture"), "\(file.name):\(index + 1)")
                guard line.contains("children: .ignore") else { continue }
                let hasAction = file.lines[index..<min(index + 5, file.lines.count)]
                    .contains { $0.contains(".accessibilityAction") }
                #expect(line.contains("// static:") || hasAction, "\(file.name):\(index + 1)")
            }
        }
    }
}
