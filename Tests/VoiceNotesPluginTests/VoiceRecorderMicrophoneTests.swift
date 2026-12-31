import AVFoundation
import Foundation
import LintelAudio
import LintelPersistence
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelSpeech
@testable import VoiceNotesPlugin

/// An engine the test feeds and whose configuration it changes. Nothing real is opened.
private final class FedEngine: CaptureEngine, @unchecked Sendable {
    let source = NSObject()
    private let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let state = Mutex(State())
    private struct State {
        var tap: (@Sendable (AVAudioPCMBuffer) -> Void)?
        var selected: String?
        var started = false
    }

    var notificationSource: AnyObject { source }
    var inputFormat: AVAudioFormat { format }
    var selected: String? { state.withLock { $0.selected } }
    var started: Bool { state.withLock { $0.started } }

    func select(deviceUID: String) throws { state.withLock { $0.selected = deviceUID } }
    func installTap(format: AVAudioFormat, _ block: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        state.withLock { $0.tap = block }
    }
    func removeTap() { state.withLock { $0.tap = nil } }
    func start() throws { state.withLock { $0.started = true } }
    func stop() {}

    /// One second of a constant 0.1.
    func deliver() {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000),
            let tap = state.withLock({ $0.tap })
        else { return }
        buffer.frameLength = 16_000
        for index in 0..<16_000 { buffer.floatChannelData![0][index] = 0.1 }
        tap(buffer)
    }
}

/// The engines in the order they were made, and what the capture was asked for.
private final class Fed: Sendable {
    private let state = Mutex<(engines: [FedEngine], devices: [String?])>(([], []))
    let center = NotificationCenter()

    var engines: [FedEngine] { state.withLock { $0.engines } }
    var devices: [String?] { state.withLock { $0.devices } }

    func capture(deviceUID: String?, deviceName: String?) -> MicrophoneCapture {
        state.withLock { $0.devices.append(deviceUID) }
        return MicrophoneCapture(
            deviceUID: deviceUID, deviceName: deviceName,
            devices: { [MicrophoneCapture.InputDevice(uid: "builtin", name: "MacBook Pro Microphone")] },
            defaultInputName: { "MacBook Pro Microphone" },
            makeEngine: { [self] in
                let engine = FedEngine()
                state.withLock { $0.engines.append(engine) }
                return engine
            },
            notifications: center, restartDelays: [.milliseconds(1)],
            // A restart that takes a while, so there is a gap to fill.
            sleep: { _ in try? await Task.sleep(for: .milliseconds(200)) })
    }
}

/// Which microphone a voice note records from (`plugins.voicenotes.inputDevice`), with the real capture over fed
/// engines.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceRecorderMicrophoneTests {
    private func arrived(_ rig: VoiceRig, atLeast samples: Int) async {
        #expect(await pollUntil("the audio to arrive") { await rig.recorder.capturedSamples >= samples })
    }

    @Test func aChosenMicrophoneThatIsGoneRecordsFromTheDefaultAndSaysSo() async throws {
        let fed = Fed()
        let rig = try VoiceRig(
            settings: ["inputDevice": "usb-1", "inputDeviceName": "USB MICROPHONE"],
            makeInput: { fed.capture(deviceUID: $0, deviceName: $1) })
        let notice = InputFallback(requestedName: "USB MICROPHONE", usingName: "MacBook Pro Microphone")
        let uuid = try await rig.record()
        #expect(fed.devices == ["usb-1"])
        #expect(await rig.status().inputFallback == notice)
        #expect(fed.engines[0].selected == nil)

        fed.engines[0].deliver()
        await arrived(rig, atLeast: 16_000)
        #expect(await rig.status().inputFallback == notice)
        await rig.recorder.stop()

        #expect(await rig.ended() == .saved(.stopped))
        #expect(await rig.status().inputFallback == notice)
        #expect(try await rig.note(uuid)?.durationMs == 1_000)
    }

    /// An empty setting is the system's default, and stays with it when it changes: the gap is silence.
    @Test func theDefaultMicrophoneIsFollowedDuringTheRecording() async throws {
        let fed = Fed()
        let rig = try VoiceRig(
            settings: ["inputDevice": ""], makeInput: { fed.capture(deviceUID: $0, deviceName: $1) })
        let uuid = try await rig.record()
        #expect(fed.devices == [nil])
        fed.engines[0].deliver()
        await arrived(rig, atLeast: 16_000)

        fed.center.post(name: .AVAudioEngineConfigurationChange, object: fed.engines[0].source)
        #expect(await pollUntil("the new engine") { fed.engines.count == 2 && fed.engines[1].started })
        fed.engines[1].deliver()
        await arrived(rig, atLeast: 32_000)
        #expect(await rig.status().phase == .recording)
        #expect(await rig.status().inputFallback == nil)
        await rig.recorder.stop()
        #expect(await rig.ended() == .saved(.stopped))

        let opened = try #require(try await rig.plugin.library.existing())
        let reader = try SpoolReader(
            file: rig.h.spool.file(for: uuid, track: .mic), meeting: uuid, track: .mic, keys: opened.keys)
        var samples: [Int16] = []
        while let frame = try reader.nextSamples() { samples += frame }
        // Sound, at least the 200 ms of the restart as silence, then sound again.
        let silence = samples.filter { $0 == 0 }.count
        #expect(silence >= 3_200)
        #expect(samples.count - silence == 32_000)
        #expect(samples.first != 0 && samples.last != 0)
    }
}
