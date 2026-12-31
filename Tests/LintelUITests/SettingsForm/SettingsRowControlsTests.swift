import AppKit
import SwiftUI
import Testing

@testable import LintelUI

/// What the controls of a settings row get from the container: their width, their colour and their place.
@MainActor @Suite("Settings row controls")
struct SettingsRowControlsTests {
    private static let texts = ["", "Ada", String(repeating: "a very long name ", count: 12)]

    // MARK: Widths

    /// A field's frame for each of three texts: empty, short and much longer than the field.
    private func fields(card: CGFloat, _ textSize: TextSize) throws -> [(row: CGRect, field: CGRect)] {
        let form = Form {
            SwiftUI.Section {
                ForEach(Array(Self.texts.enumerated()), id: \.offset) { index, text in
                    LabeledContent {
                        TextField(text: .constant(text)) { Text(verbatim: "Name") }
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .settingsField()
                            .probe("field \(index)")
                    } label: {
                        Text(verbatim: "Name")
                    }
                }
            }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: card, textSize: textSize, form)
        defer { host.close() }
        try #require(host.rows.count == 3)
        return try Self.texts.indices.map { index in
            (host.rows[index], try #require(host.probes["field \(index)"]))
        }
    }

    /// 320 pt times the text scale where there is room, narrower down to 180 pt before it goes under its label. The
    /// typed text changes neither its width nor its place.
    @Test(arguments: [
        (660.0, TextSize.medium, 320.0, true), (546.0, TextSize.medium, 298.0, true),
        (660.0, TextSize.extraLarge, 352.0, true), (546.0, TextSize.extraLarge, 238.0, true),
        (460.0, TextSize.extraLarge, 416.0, false),
    ])
    func aFieldIsAsWideWhateverItHolds(card: Double, textSize: TextSize, width: Double, beside: Bool) throws {
        let all = try fields(card: card, textSize)
        let inRow = all.map { $0.field.offsetBy(dx: -$0.row.minX, dy: -$0.row.minY) }
        #expect(Set(inRow.map { "\($0)" }).count == 1, "\(inRow)")
        for (row, field) in all {
            #expect(abs(field.width - width) < 0.5, "\(field) in \(row)")
            if beside {
                #expect(field.maxX == row.maxX - SettingsLayout.rowInset, "\(field) in \(row)")
            } else {
                #expect(field.minX == row.minX + SettingsLayout.rowInset, "\(field) in \(row)")
            }
        }
    }

    @Test func aProgressBarAndASliderDoNotCollapse() throws {
        let form = Form {
            SwiftUI.Section {
                LabeledContent {
                    ProgressView(value: 0.4).probe("bar")
                } label: {
                    Text(verbatim: "Download")
                }
                LabeledContent {
                    Slider(value: .constant(0.5)) { Text(verbatim: "Level") }
                        .labelsHidden()
                        .probe("slider")
                } label: {
                    Text(verbatim: "Level")
                }
            }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 660, form)
        defer { host.close() }
        for name in ["bar", "slider"] {
            let frame = try #require(host.probes[name])
            #expect(frame.width >= 120, "\(name): \(frame)")
        }
    }

    // MARK: Colour

    /// The brightness of the darkest pixel inside `rect`: the colour of the text there.
    private func darkest(_ rect: CGRect, in bitmap: NSBitmapImageRep) -> Double {
        var darkest = 1.0
        for x in Int(rect.minX)..<Int(rect.maxX) {
            for y in Int(rect.minY)..<Int(rect.maxY) {
                if let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5 {
                    darkest = min(darkest, Double(color.brightnessComponent))
                }
            }
        }
        return darkest
    }

    /// Only a value the pane marks is in the secondary colour. A button, a menu, a field and a stepper keep the ink,
    /// or they would look switched off.
    @Test func theStyleDoesNotColourItsControls() throws {
        func row(_ name: String, @ViewBuilder content: () -> some View) -> some View {
            LabeledContent {
                content().fixedSize().probe(name)
            } label: {
                Text(verbatim: "Label")
            }
        }
        let form = Form {
            SwiftUI.Section {
                row("button") { Button("MMMM MMMM") {} }
                row("menu") {
                    Menu {
                        Button("a") {}
                    } label: {
                        Text(verbatim: "MMMM MMMM")
                    }
                }
                row("stepper") {
                    Stepper(value: .constant(1), in: 0...3) { Text(verbatim: "MMMM MMMM") }
                }
                LabeledContent {
                    TextField(text: .constant("MMMM MMMM")) { Text(verbatim: "Field") }
                        .labelsHidden()
                        .settingsField()
                        .probe("field")
                } label: {
                    Text(verbatim: "Label")
                }
                row("value") { Text(verbatim: "MMMM MMMM").settingsValue() }
                // What the two colours look like in this picture.
                row("ink") { Text(verbatim: "MMMM MMMM").foregroundStyle(LintelBrand.ink) }
                row("secondary") { Text(verbatim: "MMMM MMMM").foregroundStyle(LintelBrand.secondaryText) }
            }
        }
        .formStyle(LintelFormStyle())
        .lintelFormSurfaces()
        let host = SettingsFormHost(width: 660, form)
        defer { host.close() }
        let bitmap = try host.bitmap()
        func colour(_ name: String) throws -> Double {
            darkest(try #require(host.probes[name]), in: bitmap)
        }
        let ink = try colour("ink")
        let secondary = try colour("secondary")
        try #require(secondary - ink > 0.15, "the picture cannot tell the two apart: \(ink) \(secondary)")
        for name in ["button", "menu", "stepper", "field"] {
            let found = try colour(name)
            #expect(found < (ink + secondary) / 2, "\(name): \(found), ink \(ink), secondary \(secondary)")
        }
        let value = try colour("value")
        #expect(abs(value - secondary) < 0.03, "value: \(value), secondary \(secondary)")
    }

    // MARK: Nested rows

    /// A switch inside another row is as high as one line: its short label does not ask for 200 pt.
    @Test func aShortLabelOfANestedSwitchStaysOnOneLine() throws {
        let toggle = Toggle(isOn: .constant(true)) { Text(verbatim: "On") }
        let form = Form {
            SwiftUI.Section {
                LabeledContent {
                    toggle.probe("in content")
                } label: {
                    Text(verbatim: "Title")
                }
                LabeledContent {
                    HStack {
                        Text(verbatim: "Also")
                        toggle.fixedSize().probe("in a stack")
                    }
                } label: {
                    Text(verbatim: "Title")
                }
                HStack {
                    toggle.fixedSize().probe("in a plain row")
                    Spacer()
                }
                LabeledContent {
                    // The switch gets the width of the longer line under it.
                    VStack(alignment: .leading) {
                        toggle.probe("over a longer line")
                        Text(verbatim: "A longer line of text under it")
                    }
                } label: {
                    Text(verbatim: "Title")
                }
            }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 660, form)
        defer { host.close() }
        for name in ["in content", "in a stack", "in a plain row", "over a longer line"] {
            let frame = try #require(host.probes[name])
            #expect(frame.height < 32, "\(name): \(frame)")
        }
    }

    // MARK: Buttons that do not fit one line

    @Test func buttonsThatFitTwoToALineStandInARow() throws {
        let titles = ["Zezwól na mikrofon", "Otwórz Ustawienia systemu", "Przetestuj dźwięk systemu"]
        let textSize = TextSize.extraLarge
        for hasLabel in [true, false] {
            let row = SettingsRowLayout(textSize: textSize) {
                if hasLabel { Text(verbatim: "Nagrywanie").probe("label").settingsRowLabel() }
                ForEach(titles, id: \.self) { title in
                    Button {
                    } label: {
                        Text(verbatim: title).font(textSize.font(.callout))
                    }
                    .buttonStyle(LintelSecondaryButtonStyle())
                    .probe(title)
                }
            }
            .probe("row")
            let host = SettingsFormHost(width: 514, height: 400, textSize: textSize, row)
            defer { host.close() }
            let frames = try titles.map { try #require(host.probes[$0]) }
            let top = hasLabel ? try #require(host.probes["label"]).maxY : 0
            #expect(frames[0].minX == 0 && frames[0].minY >= top, "\(frames)")
            #expect(frames[1].minY == frames[0].minY && frames[1].minX > frames[0].maxX, "two to a line: \(frames)")
            #expect(frames[2].minX == 0 && frames[2].minY >= frames[0].maxY, "the third below: \(frames)")
            #expect(try #require(host.probes["row"]).height == frames[2].maxY, "\(frames)")
        }
    }

    // MARK: Sections

    /// The line of a collapsible section stands nearer to the card above it than one card to the next (prototype
    /// "Więcej"), open or closed.
    @Test(arguments: [false, true])
    func aCollapsibleSectionStandsNearerToTheCardAbove(expanded: Bool) throws {
        let form = Form {
            SwiftUI.Section { Text(verbatim: "first") }
            SwiftUI.Section {
                Text(verbatim: "second")
            } header: {
                Text(verbatim: "Title").probe("title")
            }
            SettingsDisclosureSection(isExpanded: .constant(expanded)) {
                Text(verbatim: "inside")
            } label: {
                Text(verbatim: "Advanced").probe("advanced")
            }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 660, form)
        defer { host.close() }
        try #require(host.cards.count == (expanded ? 3 : 2))
        let title = try #require(host.probes["title"])
        let advanced = try #require(host.probes["advanced"])

        #expect(abs(title.minY - host.cards[0].maxY - 24) <= 1, "\(title) \(host.cards)")
        #expect(abs(advanced.minY - host.cards[1].maxY - 12) <= 1.5, "\(advanced) \(host.cards)")
    }

    // MARK: Release

    /// The frames and the sections the form reports are for its tests: a release draws no `GeometryReader` per row.
    @Test func theTestMeasurementsAreOnlyInDebug() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/LintelUI/SettingsForm", directoryHint: .isDirectory)
        var found = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".swift") {
            let source = try String(contentsOf: folder.appending(path: name), encoding: .utf8)
            var conditions: [Bool] = []
            for (number, line) in source.components(separatedBy: "\n").enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("#if") {
                    conditions.append(code == "#if DEBUG")
                } else if code.hasPrefix("#else") {
                    conditions[conditions.count - 1] = false
                } else if code.hasPrefix("#endif") {
                    conditions.removeLast()
                } else if ["GeometryReader", ".preference(", "PreferenceKey"].contains(where: code.contains) {
                    found += 1
                    #expect(conditions.contains(true), "\(name):\(number + 1)")
                }
            }
        }
        #expect(found > 0, "the scan found nothing to check")
    }
}
