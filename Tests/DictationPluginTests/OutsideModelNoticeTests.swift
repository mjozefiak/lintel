import AppKit
import Foundation
import LintelSpeech
import LintelTestSupport
import SwiftUI
import Synchronization
import Testing

@testable import DictationPlugin
@testable import LintelUI

/// The line in the pill for a dictation whose text went to a model outside this Mac: once per launch, only when the
/// text was sent and the server's list says so, never ahead of the paste and never over a more important pill.
@MainActor
@Suite struct OutsideModelNoticeTests {
    private nonisolated static let target = LocalLLMFormatter.Target(
        baseURL: URL(string: "http://127.0.0.1:11434")!, model: "x:cloud")

    /// Counts the look-ups and answers them; `gate` holds an answer back.
    private final class List: Sendable {
        let asked = Mutex(0)
        let answer: Mutex<ModelLocality?>
        let gate: Latch?

        /// `nil` is a server that was not reached.
        init(_ answer: ModelLocality?, gate: Latch? = nil) {
            self.answer = Mutex(answer)
            self.gate = gate
        }

        func locality() async -> ModelLocality? {
            asked.withLock { $0 += 1 }
            if let gate { await gate.wait() }
            return answer.withLock { $0 }
        }
    }

    @MainActor private struct Run {
        let rig: DictationControllerTests.Rig
        let notice: OutsideModelNotice
        let transport: ScriptedTransport
        let controller: DictationController

        /// One whole dictation; returns what the pill showed for it.
        func dictate() async throws -> [String] {
            let before = rig.hud.states.count
            controller.keyEvent(.down)
            rig.now += .milliseconds(100)
            controller.keyEvent(.up)
            try await waitUntil { rig.hud.states.dropFirst(before).contains { $0.offersCancel } }
            controller.keyEvent(.down)
            controller.keyEvent(.up)
            try await waitUntil {
                rig.hud.states.count > before && rig.hud.last?.hidesAfter != nil && !controller.isBusy
            }
            let after = FakeHUD()
            for state in rig.hud.states.dropFirst(before) { after.show(state) }
            return after.milestones
        }

        private func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0..<2000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
            try #require(condition())
        }
    }

    private func run(_ list: List, answer: ScriptedTransport.Answer = .content("segment 1")) throws -> Run {
        let rig = try DictationControllerTests.Rig()
        let notice = OutsideModelNotice { _ in await list.locality() }
        let transport = ScriptedTransport(answer)
        rig.makeFormatter = {
            LocalLLMFormatter(
                transport: transport, target: { Self.target }, sent: notice.dictationBegins(server: Self.target))
        }
        rig.takeOutsideNotice = { notice.take() }
        return Run(rig: rig, notice: notice, transport: transport, controller: rig.controller())
    }

    // MARK: Only when the text went and the list says outside

    @Test func textThatWentOutsideIsSaidOnce() async throws {
        let list = List(.elsewhere)
        let run = try run(list)
        defer { run.rig.tearDown() }
        #expect(try await run.dictate() == ["recording", "finishing", "sentOutside"])
        #expect(try await run.dictate() == ["recording", "finishing", "pasted"])
        #expect(list.asked.withLock { $0 } == 1, "the list is read once")
    }

    @Test(arguments: [ScriptedTransport.Answer.raw("{}", status: 500), .failure(.timedOut)])
    func anAnswerThatFailedAfterTheTextWentIsStillSaid(answer: ScriptedTransport.Answer) async throws {
        let run = try run(List(.elsewhere), answer: answer)
        defer { run.rig.tearDown() }
        #expect(try await run.dictate().last == "sentOutside")
    }

    /// A server may pass on another server's "no such model" after the text has left it.
    @Test func aModelTheServerSaysItDoesNotHaveIsStillSaid() async throws {
        let run = try run(List(.elsewhere), answer: .raw("{}", status: 404))
        defer { run.rig.tearDown() }
        #expect(try await run.dictate().last == "sentOutside")
    }

    /// A server that answered, also with "I cannot say", is not asked again; one that was not reached is.
    @Test func aServerThatCouldNotSayIsNotAskedAgain() async throws {
        for (status, askedTwice) in [(404, false), (200, false), (nil, true)] as [(Int?, Bool)] {
            let transport = ListTransport(status: status)
            let probe = EndpointProbe(transport: transport)
            let notice = OutsideModelNotice { await probe.locality(of: $0.model, at: $0.baseURL) }
            let server = LocalLLMFormatter.Target(baseURL: Self.target.baseURL, model: "local")
            for _ in 0..<2 {
                _ = notice.dictationBegins(server: server)
                await notice.checking?.value
            }
            #expect(transport.asked.withLock { $0 } == (askedTwice ? 2 : 1), "status \(String(describing: status))")
        }
    }

    /// `/api/tags`: an empty list with `status`, or no connection at all.
    private final class ListTransport: HTTPTransport, Sendable {
        let asked = Mutex(0)
        let status: Int?

        init(status: Int?) { self.status = status }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            asked.withLock { $0 += 1 }
            guard let status, let url = request.url,
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            else { throw URLError(.cannotConnectToHost) }
            return (Data(#"{"models":[]}"#.utf8), response)
        }
    }

    @Test func aServerThatWasNotReachedGotNothing() async throws {
        let run = try run(List(.elsewhere), answer: .failure(.cannotConnectToHost))
        defer { run.rig.tearDown() }
        #expect(try await run.dictate().last == "pastedUnformatted:true")
        #expect(!run.transport.requests.isEmpty)
    }

    @Test(arguments: [ModelLocality.onThisMac, .unknown])
    func aModelNotKnownToBeOutsideGetsNoLine(locality: ModelLocality) async throws {
        let run = try run(List(locality))
        defer { run.rig.tearDown() }
        #expect(try await run.dictate().last == "pasted")
        #expect(!run.notice.isOutside(Self.target))
    }

    @Test func nothingSentMeansNoLineThoughTheModelIsOutside() async throws {
        let notice = OutsideModelNotice { _ in .elsewhere }
        _ = notice.dictationBegins(server: Self.target)
        await notice.checking?.value
        #expect(notice.isOutside(Self.target))
        #expect(!notice.take())
    }

    // MARK: Never ahead of the paste

    @Test func aListThatIsLateDoesNotHoldThePasteAndTheNextDictationSaysIt() async throws {
        let gate = Latch()
        let list = List(.elsewhere, gate: gate)
        let run = try run(list)
        defer { run.rig.tearDown() }
        #expect(try await run.dictate().last == "pasted", "pasted while the list is still being read")
        gate.open()
        await run.notice.checking?.value
        #expect(try await run.dictate().last == "sentOutside")
        #expect(try await run.dictate().last == "pasted")
    }

    @Test func aServerThatWasNotReachedIsAskedAgain() async throws {
        let list = List(nil)
        let run = try run(list)
        defer { run.rig.tearDown() }
        _ = try await run.dictate()
        list.answer.withLock { $0 = .elsewhere }
        _ = try await run.dictate()
        await run.notice.checking?.value
        #expect(list.asked.withLock { $0 } == 2)
    }

    // MARK: Never over a more important pill

    @Test func aCopyKeepsItsPillAndTheLineWaits() async throws {
        let run = try run(List(.elsewhere))
        defer { run.rig.tearDown() }
        run.rig.paste.permissions.states[.accessibility] = .denied
        #expect(try await run.dictate().last == "copied")
        run.rig.paste.permissions.states[.accessibility] = .granted
        #expect(try await run.dictate().last == "sentOutside")
    }

    @Test func theProvidersOwnLineComesFirst() async throws {
        let rig = try DictationControllerTests.Rig()
        defer { rig.tearDown() }
        let taken = Mutex(0)
        rig.formatter = FallingFormatter()
        rig.takeOutsideNotice = {
            taken.withLock { $0 += 1 }
            return true
        }
        let controller = rig.controller()
        controller.keyEvent(.down)
        controller.keyEvent(.up)
        for _ in 0..<2000 where !rig.hud.milestones.contains("recording") {
            try await Task.sleep(for: .milliseconds(5))
        }
        controller.keyEvent(.down)
        controller.keyEvent(.up)
        for _ in 0..<2000 where rig.hud.last?.hidesAfter == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(rig.hud.milestones.last == "pastedAsSpoken:network")
        #expect(taken.withLock { $0 } == 0, "not used up behind another line")
    }

    private struct FallingFormatter: TextFormatter {
        func format(chunk: String, previousContext: String?, mayStart: @escaping @Sendable () -> Bool) async throws
            -> FormatResult
        {
            FormatResult(text: chunk, outcome: .fellBack(.provider(.network)))
        }
    }

    // MARK: The line

    private func polish(_ key: String) throws -> String {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let entry = try #require(strings[key] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])
        let unit = try #require((localizations["pl"] as? [String: Any])?["stringUnit"] as? [String: Any])
        return try #require(unit["value"] as? String)
    }

    @Test func theLineSaysWhatHappenedAndVoiceOverHearsIt() throws {
        let line = "Text went to a model outside this Mac"
        let content = try #require(HUDState.sentOutside.pill())
        #expect(content.glyph == .attention)
        #expect(content.text == line)
        #expect(content.accessibilityLabel == line)
        #expect(HUDState.sentOutside.announcement == line)
        #expect(HUDState.sentOutside.hidesAfter == .seconds(3))
        #expect(try polish(line) == "Tekst trafił do modelu poza tym Makiem")
    }

    @Test func theLineFitsThePillInBothLanguagesAtTheLargestText() throws {
        let line = "Text went to a model outside this Mac"
        let size = TextSize.extraLarge
        var content = try #require(HUDState.sentOutside.pill())
        for text in [line, try polish(line)] {
            content.text = text
            // The real pill at its ideal width: without the limit, which would cut the line to make it fit.
            var pill = LintelPill(content)
            pill.limitsWidth = false
            let width = NSHostingView(
                rootView: pill.lintelTextSize(size).environment(\.lintelRingMotion, .frozen)
            ).fittingSize.width
            #expect(width <= PillMetrics.maxWidth(size, expanded: false), "\(text): \(width)")
        }
    }
}
