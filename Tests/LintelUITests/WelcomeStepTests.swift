import AppKit
import SwiftUI
import Testing

@testable import LintelUI

/// Step 6.6f: the welcome screen's shared single column (prototype `shell-welcome-*`).
@MainActor
@Suite struct WelcomeStepTests {
    private func size(_ view: some View) -> NSSize {
        NSHostingView(rootView: view).fittingSize
    }

    @Test func theLayoutHasItsMeasurements() {
        #expect(WelcomeLayout.width == 600)
        #expect(WelcomeLayout.minHeight == 388)
        #expect(WelcomeLayout.contentInset == 40)
        #expect(WelcomeLayout.humSize == 112)
    }

    @Test func aStepRendersAtTheColumnWidthAndAtLeastTheWindowHeight() {
        let page = WelcomeStepLayout(heading: "Dictation", text: "One line.", accessibilityLabel: "Step 3 of 5") {
            WelcomeStepColumn {
                WelcomeStepItem(Text(verbatim: "Allow the microphone.")) {
                    Button(action: {}, label: { Text(verbatim: "Allow Microphone") })
                }
                WelcomeStepItem(Text(verbatim: "Get the model."), isDone: true) { EmptyView() }
                WelcomeStepItem(Text(verbatim: "Never recorded."))
                WelcomeStepNote(Text(verbatim: "A note."))
            }
        } footer: {
            Text(verbatim: "Skip")
        }
        let rendered = size(page)
        #expect(rendered.width == WelcomeLayout.width)
        #expect(rendered.height >= WelcomeLayout.minHeight)
    }

    @Test func aPageWithoutTextOrControlsKeepsTheWindowHeight() {
        let page = WelcomeStepLayout(heading: "You’re set", text: nil, accessibilityLabel: "", hum: .idle) {
            EmptyView()
        } footer: {
            EmptyView()
        }
        #expect(size(page).height >= WelcomeLayout.minHeight)
    }

    /// Where the footer of a page stands, read from a view inside it.
    private final class FooterProbe: NSView {}

    private struct Probe: NSViewRepresentable {
        let view: FooterProbe
        func makeNSView(context: Context) -> FooterProbe { view }
        func updateNSView(_ nsView: FooterProbe, context: Context) {}
    }

    private func tall(maxHeight: CGFloat, footer: FooterProbe) -> some View {
        WelcomeStepLayout(
            heading: "Meetings", text: "One line.", accessibilityLabel: "Step 4 of 5", maxHeight: maxHeight
        ) {
            WelcomeStepColumn {
                ForEach(0..<20, id: \.self) { index in
                    WelcomeStepItem(Text(verbatim: "Row \(index)"))
                }
            }
        } footer: {
            Probe(view: footer).frame(height: 40)
        }
    }

    @Test func aPageHigherThanTheScreenStopsThereAndKeepsItsFooter() throws {
        let natural = size(tall(maxHeight: .infinity, footer: FooterProbe())).height
        #expect(natural > 1000)
        let footer = FooterProbe()
        let host = NSHostingView(rootView: tall(maxHeight: 500, footer: footer))
        #expect(host.fittingSize.height == 500)
        host.frame = NSRect(x: 0, y: 0, width: WelcomeLayout.width, height: 500)
        host.layoutSubtreeIfNeeded()
        let place = footer.convert(footer.bounds, to: host)
        #expect(place.height == 40)
        #expect(host.bounds.contains(place), "\(place)")
    }

    // MARK: Polish at the largest text

    /// One welcome step as the catalog words it: the keys of its rows and of the buttons beside them.
    private struct Step {
        let title: String
        let lead: String
        let rows: [Row]
    }

    private struct Row: Identifiable {
        let text: String
        let buttons: [String]
        var id: String { text }

        init(_ text: String, _ buttons: [String] = []) {
            self.text = text
            self.buttons = buttons
        }
    }

    private static let steps = [
        Step(
            title: "Shortcut",
            lead: "Press this shortcut anywhere to open Lintel. Keep the suggested one or record your own.",
            rows: [Row("Open Lintel")]),
        Step(
            title: "Dictation",
            lead:
                "Dictate in any app: press the shortcut, talk, and Lintel types the text where you are. The speech model runs on this Mac.",
            rows: [
                Row("Allow the microphone. Lintel listens only while you dictate.", ["Open Microphone Settings"]),
                Row("Get the speech model (about 0.7 GB), or point to one you already have.", ["Choose Folder…"]),
                Row(
                    "Allow Accessibility so Lintel can paste for you. Without it, the text is only copied.",
                    ["Open Accessibility Settings"]),
            ]),
        Step(
            title: "Meetings",
            lead:
                "Record meetings and get a transcript with the speakers told apart. By default everything runs on this Mac and nothing is uploaded.",
            rows: [
                Row("Allow the microphone. Lintel listens only while you record a meeting.", ["Allow Microphone"]),
                Row(
                    "Check that Lintel can hear the other side of a call. Nothing is asked until you press the button.",
                    ["Test System Audio"]),
                Row(
                    "Get the speech model and the speaker model, or point to ones you already have.",
                    ["Choose Folder…"]),
                Row(
                    "Meeting notes: by default, Lintel writes them on this Mac, without the internet.",
                    ["Check Again"]),
                Row(
                    "Optional: Lintel can suggest recording when Zoom, Teams or another meeting app starts using the microphone. It only checks which app uses the microphone, never what it hears, and never records without your click.",
                    ["Open System Audio Settings"]),
            ]),
        Step(
            title: "File Search",
            lead:
                "Lintel finds files and folders by name, using its own index that stays on this Mac. It never reads what is inside your files.",
            rows: [
                Row(
                    "With Full Disk Access, Lintel also searches Desktop, Documents, Downloads and iCloud Drive. Without it, those folders are skipped so macOS does not ask about each one. You can add them one at a time in Settings.",
                    ["Open Privacy Settings…", "Check Again"])
            ]),
    ]

    private static func polish() throws -> (String) -> String {
        var root = URL(filePath: #filePath)
        for _ in 0..<3 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        return { key in
            let localizations = (strings[key] as? [String: Any])?["localizations"] as? [String: Any]
            let unit = (localizations?["pl"] as? [String: Any])?["stringUnit"] as? [String: Any]
            // A key that is gone from the catalog shows as too wide a name, never as a short English one.
            return unit?["value"] as? String ?? String(repeating: "brak tłumaczenia ", count: 20)
        }
    }

    @Test func everyStepInPolishAtTheLargestTextFitsASmallScreen() throws {
        let polish = try Self.polish()
        // A 1280 x 800 display less the menu bar, the title bar and a Dock.
        let maxHeight: CGFloat = 700
        // What a card's row has for its controls.
        let row = WelcomeLayout.width - 2 * WelcomeLayout.contentInset - 2 * SettingsLayout.rowInset
        for step in Self.steps {
            let footer = FooterProbe()
            let page = WelcomeStepLayout(
                heading: polish(step.title), text: polish(step.lead), accessibilityLabel: step.title,
                maxHeight: maxHeight
            ) {
                WelcomeStepColumn {
                    ForEach(step.rows) { item in
                        WelcomeStepItem(Text(verbatim: polish(item.text))) {
                            ForEach(item.buttons, id: \.self) { title in
                                Button(action: {}, label: { Text(verbatim: polish(title)) })
                            }
                        }
                    }
                }
            } footer: {
                Probe(view: footer).frame(height: 40)
            }
            let host = NSHostingView(rootView: page.lintelTextSize(.extraLarge))
            let fitting = host.fittingSize
            #expect(fitting.width == WelcomeLayout.width, "\(step.title): \(fitting)")
            #expect(fitting.height <= maxHeight, "\(step.title): \(fitting)")
            host.frame = NSRect(origin: .zero, size: fitting)
            host.layoutSubtreeIfNeeded()
            #expect(host.bounds.contains(footer.convert(footer.bounds, to: host)), "\(step.title)")
            for title in step.rows.flatMap(\.buttons) {
                let button = size(
                    Button(action: {}, label: { Text(verbatim: polish(title)) })
                        .buttonStyle(LintelSecondaryButtonStyle())
                        .lintelTextSize(.extraLarge))
                #expect(button.width <= row, "\(title): \(button.width) of \(row)")
            }
        }
    }

    @Test func aDonePartRendersWithAndWithoutItsOwnText() {
        #expect(size(WelcomeStepDone()).width > 0)
        #expect(size(WelcomeStepDone(Text(verbatim: "Accessibility is allowed."))).width > 0)
    }
}
