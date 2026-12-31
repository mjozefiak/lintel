import SwiftUI
import Testing

@testable import LintelUI

@MainActor @Suite("Settings row layout")
struct SettingsRowLayoutTests {
    /// The room of a row's content: a card of 546 pt (the smallest window at XL) and of 660 pt, less the insets.
    private static let smallest: CGFloat = 514
    private static let widest: CGFloat = 628

    private struct Laid {
        var label: CGRect
        var control: CGRect
        var height: CGFloat
    }

    private func lay(width: CGFloat, control: CGFloat, _ textSize: TextSize) throws -> Laid {
        let row = SettingsRowLayout(textSize: textSize) {
            Text(verbatim: "Label").probe("label").settingsRowLabel()
            Color.clear.frame(width: control, height: 30).probe("control")
        }
        .probe("row")
        let host = SettingsFormHost(width: width, height: 200, textSize: textSize, row)
        defer { host.close() }
        return Laid(
            label: try #require(host.probes["label"]), control: try #require(host.probes["control"]),
            height: try #require(host.probes["row"]).height)
    }

    /// Beside while the label keeps 200 pt times the text scale, under it from one point more.
    @Test func aControlThatDoesNotFitStandsUnderItsLabel() throws {
        for (textSize, labelMinimum) in [(TextSize.medium, 200.0), (.extraLarge, 260.0)] {
            for width in [Self.smallest, Self.widest] {
                let widestBeside = width - SettingsLayout.rowLabelGap - labelMinimum
                let beside = try lay(width: width, control: widestBeside, textSize)
                #expect(beside.control.maxX == width, "\(width) \(textSize): on the trailing edge")
                #expect(abs(beside.control.midY - beside.label.midY) <= 1, "\(width) \(textSize)")
                #expect(beside.height == 30, "\(width) \(textSize)")

                let under = try lay(width: width, control: widestBeside + 1, textSize)
                #expect(under.control.minX == 0, "\(width) \(textSize): on the leading edge")
                #expect(under.control.minY >= under.label.maxY, "\(width) \(textSize)")
            }
        }
    }

    @Test func theArrangementFollowsTheOneLineWidthOfTheControls() {
        func arrangement(_ width: CGFloat, _ controls: [CGFloat], hasLabel: Bool = true)
            -> SettingsRowLayout.Arrangement
        {
            SettingsRowLayout.arrangement(width: width, controlWidths: controls, hasLabel: hasLabel, labelMinimum: 200)
        }
        #expect(arrangement(514, []) == .beside)
        #expect(arrangement(514, [144, 146]) == .beside)
        #expect(arrangement(514, [150, 146]) == .under)
        #expect(arrangement(300, [150, 146]) == .wrapped)
        // Buttons without a label fill the row from its leading edge.
        #expect(arrangement(304, [150, 146], hasLabel: false) == .beside)
        #expect(arrangement(303, [150, 146], hasLabel: false) == .wrapped)
    }

    /// The three buttons of a permission, in Polish at XL, in the narrowest card: none of them may break its text.
    /// `swift test` sees only English, so the Polish texts are written here.
    @Test func noButtonBreaksItsText() throws {
        let titles = ["Zezwól na mikrofon", "Otwórz Ustawienia systemu", "Przetestuj dźwięk systemu"]
        let textSize = TextSize.extraLarge
        func button(_ title: String) -> some View {
            Button {
            } label: {
                Text(verbatim: title).font(textSize.font(.callout))
            }
            .buttonStyle(LintelSecondaryButtonStyle())
        }
        // One line: the button with all the room it wants.
        let line = try #require(oneLineHeight(of: button(titles[0]), textSize))

        for width in [Self.smallest, Self.widest, 300] {
            let row = SettingsRowLayout(textSize: textSize) {
                VStack(alignment: .leading) {
                    Text(verbatim: "Nagrywanie dźwięku systemu")
                    Text(verbatim: "Potrzebne dla: Spotkania").settingsExplanation()
                }
                .probe("label")
                .settingsRowLabel()
                ForEach(titles, id: \.self) { title in button(title).probe(title) }
            }
            let host = SettingsFormHost(width: width, height: 400, textSize: textSize, row)
            defer { host.close() }
            let label = try #require(host.probes["label"])
            let frames = try titles.map { try #require(host.probes[$0]) }
            for (title, frame) in zip(titles, frames) {
                #expect(frame.height == line, "\(title) at \(width): \(frame)")
                #expect(frame.minX >= 0 && frame.maxX <= width, "\(title) at \(width): \(frame)")
            }
            // Under the label and from its leading edge, one under another where a line is too narrow.
            #expect(frames[0].minX == 0 && frames[0].minY >= label.maxY, "\(width)")
            if width == 300 {
                #expect(frames.allSatisfy { $0.minX == 0 }, "\(frames)")
                #expect(frames[1].minY >= frames[0].maxY && frames[2].minY >= frames[1].maxY, "\(frames)")
            }
        }
    }

    /// A row built by hand, as a pane builds it: its label and the titles of its buttons, in Polish.
    struct HandMadeRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let label: [String]
        let buttons: [String]
    }

    private nonisolated static let handMade = [
        HandMadeRow(
            testDescription: "permission", label: ["Nagrywanie dźwięku systemu", "Potrzebne do: Spotkania"],
            buttons: ["Test dźwięku systemowego", "Otwórz Ustawienia systemu"]),
        HandMadeRow(testDescription: "sign in", label: ["claude auth login"], buttons: ["Kopiuj polecenie"]),
        HandMadeRow(
            testDescription: "Use Local",
            label: ["Zadanie trwa. To, co już wysłano, zostaje u dostawcy."], buttons: ["Anuluj", "Użyj Lokalnie"]),
        HandMadeRow(
            testDescription: "paused", label: ["Parakeet Ultra", "Wstrzymane: 1,2 GB z 2,4 GB"],
            buttons: ["Wskaż folder…", "Wznów pobieranie"]),
        HandMadeRow(
            testDescription: "downloading", label: ["Parakeet Ultra", "Pobieranie: 1,2 GB z 2,4 GB"],
            buttons: ["Wskaż folder…", "Anuluj"]),
    ]

    /// In the narrowest card (546 pt) at XL, no button of these rows breaks its text or leaves the card.
    @Test(arguments: handMade) func noButtonTextBreaksInAnyHandMadeRow(shape: HandMadeRow) throws {
        let textSize = TextSize.extraLarge
        func button(_ title: String) -> some View {
            Button {
            } label: {
                Text(verbatim: title).font(textSize.font(.body))
            }
            .buttonStyle(LintelSecondaryButtonStyle())
        }
        let row = SettingsRowLayout(textSize: textSize) {
            VStack(alignment: .leading) {
                ForEach(shape.label, id: \.self) { Text(verbatim: $0).fixedSize(horizontal: false, vertical: true) }
            }
            .settingsRowLabel()
            ForEach(shape.buttons, id: \.self) { title in button(title).probe(title) }
        }
        let host = SettingsFormHost(width: Self.smallest, height: 400, textSize: textSize, row)
        defer { host.close() }
        for title in shape.buttons {
            let line = try #require(oneLineHeight(of: button(title), textSize))
            let frame = try #require(host.probes[title])
            #expect(frame.height == line, "\(title): \(frame)")
            #expect(frame.minX >= 0 && frame.maxX <= Self.smallest, "\(title): \(frame)")
        }
    }

    private func oneLineHeight(of view: some View, _ textSize: TextSize) -> CGFloat? {
        let host = SettingsFormHost(width: 2000, height: 200, textSize: textSize, view.fixedSize().probe("one"))
        defer { host.close() }
        return host.probes["one"]?.height
    }

    @Test func aLabelledRowAndAToggleUseTheLayout() throws {
        let form = Form {
            SwiftUI.Section {
                LabeledContent {
                    Color.clear.frame(width: 300, height: 20).probe("content")
                } label: {
                    Text(verbatim: "Title").probe("title")
                    Text(verbatim: "Explanation").probe("explanation")
                }
                Toggle(isOn: .constant(true)) { Text(verbatim: "Switch").probe("switch label") }
            }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 400, height: 300, form)
        defer { host.close() }
        let title = try #require(host.probes["title"])
        let explanation = try #require(host.probes["explanation"])
        let content = try #require(host.probes["content"])
        let toggleLabel = try #require(host.probes["switch label"])

        #expect(explanation.minY >= title.maxY && explanation.minX == title.minX, "\(title) \(explanation)")
        // 368 pt of room: 300 pt of content leaves the label less than 200 pt, so it goes under.
        #expect(content.minY >= explanation.maxY && content.minX == title.minX, "\(content)")
        #expect(toggleLabel.minX == title.minX, "\(toggleLabel)")
    }
}
