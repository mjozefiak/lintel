import LintelTestSupport
import Observation
import SwiftUI
import Testing

@testable import LintelUI

/// Spike E of LIN-147 step 1a: the Models pane keeps its `ScrollViewReader` around the form, and the host owns the
/// `ScrollView`. The form does not scroll, so the reader has to move the host's scroll view, also on a page that is
/// already open.
@Suite("Settings form scrolling")
@MainActor struct SettingsScrollTests {
    @Observable final class Model {
        var target: Int?
    }

    private struct Page: View {
        let model: Model

        var body: some View {
            ScrollView {
                ScrollViewReader { proxy in
                    Form {
                        Section {
                            ForEach(0..<20, id: \.self) { index in
                                LabeledContent {
                                    Text(verbatim: "Value")
                                } label: {
                                    Text(verbatim: "Row \(index)")
                                }
                                .probe("row \(index)")
                                .id(index)
                            }
                        }
                    }
                    .formStyle(LintelFormStyle())
                    .onChange(of: model.target) { _, target in
                        guard let target else { return }
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
            }
        }
    }

    @Test func aReaderAroundTheFormScrollsTheHostOfAnOpenPage() async throws {
        let model = Model()
        let host = SettingsFormHost(width: 514, height: 300, Page(model: model).frame(height: 300))
        defer { host.close() }
        let before = try #require(host.probes["row 12"])
        try #require(before.minY > 300, "the row starts below the visible part")

        model.target = 12

        let scrolled = await pollUntil("row 12 is at the top of the host's scroll view") {
            host.layout()
            return (host.probes["row 12"]?.minY).map { $0 >= 0 && $0 < 100 } ?? false
        }
        #expect(scrolled)
    }
}
