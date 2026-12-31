import AppKit
import LintelTestSupport
import Observation
import SwiftUI
import Testing

@testable import LintelUI

/// The spike of LIN-147 step 1a (spec `2026-12-23-settings-welcome`, "Spike first"), kept as tests: what
/// `ForEach(sections:)` sees of a pane's views, what a pane keeps when its sections change, and how a row says what it
/// is.
@MainActor @Suite("Settings form style")
struct LintelFormStyleTests {
    typealias Row = SettingsFormReport.Row
    typealias Section = SettingsFormReport.Section

    private static let row = Row(isNote: false, isToEdges: false)

    // MARK: A

    private struct ThreeRows: View {
        var body: some View {
            Text(verbatim: "one")
            Text(verbatim: "two")
            Text(verbatim: "three")
        }
    }

    private struct WholeSection: View {
        var body: some View {
            SwiftUI.Section {
                Text(verbatim: "whole one")
                Text(verbatim: "whole two")
            } header: {
                Text(verbatim: "Whole")
            }
        }
    }

    private struct EnabledProbe: View {
        let name: String
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Text(verbatim: name).probe(isEnabled ? "\(name) enabled" : "\(name) disabled")
        }
    }

    @Test func everySectionAndRowOfACustomViewIsSeen() {
        let flag = true
        let form = Form {
            SwiftUI.Section {
                ThreeRows()
                if flag { Text(verbatim: "if") }
                ForEach(0..<2, id: \.self) { Text(verbatim: "each \($0)") }
                Group {
                    Text(verbatim: "group one")
                    Text(verbatim: "group two")
                }
                AnyView(Text(verbatim: "any"))
                AnyView(ThreeRows())
            } header: {
                Text(verbatim: "Rows")
            } footer: {
                Text(verbatim: "Footer")
            }
            WholeSection()
            AnyView(WholeSection())
            // Rows outside any section make one of their own, like the loose rows of a pane.
            ThreeRows()
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 660, height: 1400, form)
        defer { host.close() }

        #expect(
            host.sections == [
                Section(headers: 1, footers: 1, rows: Array(repeating: Self.row, count: 12)),
                Section(headers: 1, footers: 0, rows: Array(repeating: Self.row, count: 2)),
                Section(headers: 1, footers: 0, rows: Array(repeating: Self.row, count: 2)),
                Section(headers: 0, footers: 0, rows: Array(repeating: Self.row, count: 3)),
            ])
        #expect(host.cards.count == 4)
        #expect(host.rows.count == 19)
    }

    /// Offered a height, with room to spare or too little, the form does not share it out: every row stays as tall as
    /// what it holds and the texts of two rows never lie on each other.
    @Test(arguments: [700, 500] as [CGFloat])
    func aHeightFromTheHostNeverSqueezesARow(height: CGFloat) {
        let form = Form {
            SwiftUI.Section {
                ForEach(0..<8, id: \.self) { _ in Color.clear.frame(height: 40) }
            }
            SwiftUI.Section { Color.clear.frame(height: 120) }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 660, height: height, offersItsHeight: true, form)
        defer { host.close() }

        // 676 points in all: the 700 are enough, but half of them is less than the first card needs.
        let padding = 2 * SettingsLayout.rowVerticalPadding
        #expect(host.rows.map(\.height) == Array(repeating: 40 + padding, count: 8) + [120 + padding])
        for (above, below) in zip(host.rows, host.rows.dropFirst()) {
            #expect(below.minY >= above.maxY)
        }
    }

    @Test func aDisabledSectionDisablesItsRows() {
        let form = Form {
            SwiftUI.Section {
                EnabledProbe(name: "off")
                AnyView(EnabledProbe(name: "off too"))
            }
            .disabled(true)
            SwiftUI.Section { EnabledProbe(name: "on") }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 660, form)
        defer { host.close() }

        #expect(Set(host.probes.keys) == ["off disabled", "off too disabled", "on enabled"])
    }

    /// `.opacity` on a `Section` reaches its rows: with none left, its card holds no ink.
    @Test func theOpacityOfASectionReachesItsRows() throws {
        func ink(_ opacity: Double) throws -> Int {
            let form = Form {
                SwiftUI.Section {
                    Text(verbatim: "MMMM MMMM MMMM")
                }
                .opacity(opacity)
            }
            .formStyle(LintelFormStyle())
            let host = SettingsFormHost(width: 400, height: 120, form)
            defer { host.close() }
            let row = try #require(host.rows.first)
            let bitmap = try host.bitmap()
            var dark = 0
            for x in Int(row.minX + 16)..<Int(row.minX + 200) {
                for y in Int(row.minY + 8)..<Int(row.maxY - 8) {
                    if let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5,
                        color.brightnessComponent < 0.6
                    {
                        dark += 1
                    }
                }
            }
            return dark
        }
        #expect(try ink(1) > 50)
        #expect(try ink(0) == 0)
    }

    // MARK: B

    @Observable final class Flags {
        var showsMiddle = true
        var expanded = false
    }

    private nonisolated final class Tokens: @unchecked Sendable {
        var values: [String: UUID] = [:]
    }

    private struct TokenKey: PreferenceKey {
        static var defaultValue: [String: UUID] { [:] }
        static func reduce(value: inout [String: UUID], nextValue: () -> [String: UUID]) {
            value.merge(nextValue()) { $1 }
        }
    }

    /// A row that keeps a state of its own, like the draft of a name field.
    private struct StatefulRow: View {
        let name: String
        @State private var token = UUID()

        var body: some View {
            Text(verbatim: name).preference(key: TokenKey.self, value: [name: token])
        }
    }

    /// A view that owns a state and gives a whole section, like `SpeakerNamesSection`.
    private struct StatefulSection: View {
        @State private var token = UUID()

        var body: some View {
            SwiftUI.Section {
                Text(verbatim: "owner").preference(key: TokenKey.self, value: ["owner": token])
                StatefulRow(name: "below")
            }
        }
    }

    private struct ComingAndGoing: View {
        @Bindable var flags: Flags

        var body: some View {
            Form {
                SwiftUI.Section { StatefulRow(name: "above") }
                if flags.showsMiddle {
                    SwiftUI.Section { Text(verbatim: "middle") }
                }
                SettingsDisclosureSection(isExpanded: $flags.expanded) {
                    Text(verbatim: "advanced")
                } label: {
                    Text(verbatim: "Advanced")
                }
                StatefulSection()
            }
            .formStyle(LintelFormStyle())
        }
    }

    @Test func aPaneKeepsItsStateWhenASectionComesAndGoes() async {
        let flags = Flags()
        let tokens = Tokens()
        let host = SettingsFormHost(
            width: 660, ComingAndGoing(flags: flags).onPreferenceChange(TokenKey.self) { tokens.values = $0 })
        defer { host.close() }
        let before = tokens.values
        #expect(Set(before.keys) == ["above", "owner", "below"])
        #expect(host.sections.map(\.rows.count) == [1, 1, 0, 2])

        for (middle, expanded, rows) in [
            (false, false, [1, 0, 2]), (false, true, [1, 1, 2]), (true, true, [1, 1, 1, 2]),
        ] {
            flags.showsMiddle = middle
            flags.expanded = expanded
            await pollUntil("the form to show \(rows)") {
                host.layout()
                return host.sections.map(\.rows.count) == rows
            }
            #expect(tokens.values == before, "middle \(middle), expanded \(expanded)")
        }
    }

    /// A row above that goes does not take the state of the rows under it, also the loose rows of a section.
    private struct ARowComingAndGoing: View {
        let flags: Flags

        var body: some View {
            Form {
                SwiftUI.Section {
                    if flags.showsMiddle { Text(verbatim: "above") }
                    StatefulRow(name: "second")
                    ForEach(["third"], id: \.self) { StatefulRow(name: $0) }
                }
            }
            .formStyle(LintelFormStyle())
        }
    }

    @Test func aRowKeepsItsStateWhenARowAboveItGoes() async {
        let flags = Flags()
        let tokens = Tokens()
        let host = SettingsFormHost(
            width: 660, ARowComingAndGoing(flags: flags).onPreferenceChange(TokenKey.self) { tokens.values = $0 })
        defer { host.close() }
        let before = tokens.values
        #expect(Set(before.keys) == ["second", "third"])

        for (middle, rows) in [(false, 2), (true, 3)] {
            flags.showsMiddle = middle
            await pollUntil("the form to show \(rows) rows") {
                host.layout()
                return host.rows.count == rows && host.sections.map(\.rows.count) == [rows]
            }
            #expect(tokens.values == before, "middle \(middle)")
        }
    }

    // MARK: D

    private struct MarkedRows: View {
        var body: some View {
            Text(verbatim: "row")
            Text(verbatim: "note").settingsNote()
            Text(verbatim: "edges").settingsRowToEdges()
        }
    }

    @Test func marksReachTheStyleFromAViewWithSeveralRows() {
        let marked = [Self.row, Row(isNote: true, isToEdges: false), Row(isNote: false, isToEdges: true)]
        let form = Form {
            SwiftUI.Section { MarkedRows() }
            SwiftUI.Section { AnyView(MarkedRows()) }
            MarkedRows()
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 660, form)
        defer { host.close() }

        #expect(host.sections.map(\.rows) == [marked, marked, marked])
    }

    // MARK: Cards and rows

    @Test func aSectionWithoutRowsDrawsNoCard() {
        let form = Form {
            SwiftUI.Section { Text(verbatim: "row") }
            SettingsDisclosureSection(isExpanded: .constant(false)) {
                Text(verbatim: "advanced")
            } label: {
                Text(verbatim: "Advanced")
            }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 660, form)
        defer { host.close() }

        #expect(host.sections.map(\.headers) == [0, 1])
        #expect(host.sections.map(\.rows.count) == [1, 0])
        #expect(host.cards.count == 1)
    }

    @Test func aRowIsAsHighAsTheTextSizeAsks() {
        for (size, least) in [(TextSize.medium, 52.0), (.extraLarge, 68.0)] {
            let form = Form { SwiftUI.Section { Text(verbatim: "row") } }.formStyle(LintelFormStyle())
            let host = SettingsFormHost(width: 660, textSize: size, form)
            defer { host.close() }
            #expect(host.rows.count == 1, "\(size)")
            #expect(abs((host.rows.first?.height ?? 0) - least) < 0.5, "\(size): \(host.rows)")
        }
    }

    @Test func aNoteHasNoHairlineAndNoMinimumHeight() throws {
        let form = Form {
            SwiftUI.Section {
                Text(verbatim: "first")
                Text(verbatim: "second")
                Text(verbatim: "note").settingsNote()
            }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 400, height: 260, form)
        defer { host.close() }
        let rows = host.rows
        try #require(rows.count == 3)
        #expect(rows[0].height == 52)
        #expect(rows[2].height < 40, "\(rows[2])")

        let bitmap = try host.bitmap()
        // The line at the top of a row, away from any text: darker than the card under it when there is a hairline.
        func line(above row: CGRect) throws -> Double {
            let x = Int(row.maxX - 40)
            let top = try #require(bitmap.colorAt(x: x, y: Int(row.minY)))
            let card = try #require(bitmap.colorAt(x: x, y: Int(row.minY) + 4))
            return Double(card.brightnessComponent - top.brightnessComponent)
        }
        #expect(try line(above: rows[1]) > 0.05)
        #expect(try line(above: rows[2]) < 0.01)
    }

    @Test func aRowToTheEdgesTouchesBothEdgesOfItsCard() throws {
        let form = Form {
            SwiftUI.Section {
                Color.clear.frame(maxWidth: .infinity).frame(height: 20).probe("inset")
                Color.clear.frame(maxWidth: .infinity).frame(height: 20).probe("edges").settingsRowToEdges()
            }
        }
        .formStyle(LintelFormStyle())
        let host = SettingsFormHost(width: 660, form)
        defer { host.close() }
        let card = try #require(host.cards.first)
        let inset = try #require(host.probes["inset"])
        let edges = try #require(host.probes["edges"])

        #expect(edges.minX == card.minX && edges.maxX == card.maxX, "\(edges) in \(card)")
        #expect(edges.height == 20, "no inset and no minimum height above or below")
        #expect(inset.minX == card.minX + 16 && inset.maxX == card.maxX - 16, "\(inset) in \(card)")
    }
}
