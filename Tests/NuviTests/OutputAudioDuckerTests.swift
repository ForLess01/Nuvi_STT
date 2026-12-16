import AVFoundation
import CoreAudio
import XCTest
@testable import Nuvi

final class OutputAudioDuckerTests: XCTestCase {
    private final class FakeVolumeController: AudioOutputVolumeControlling, @unchecked Sendable {
        var defaultDevice: AudioDeviceID? = 86
        var uidByDevice: [AudioDeviceID: String] = [86: "BuiltInSpeakerDevice"]
        var mutedByDevice: [AudioDeviceID: Bool] = [86: false]
        var settableByDevice: [AudioDeviceID: Bool] = [86: true]
        var volumeByDevice: [AudioDeviceID: Float] = [86: 0.80]
        var appliedVolumes: [Float] = []

        func defaultOutputDeviceID() -> AudioDeviceID? { defaultDevice }
        func deviceUID(for device: AudioDeviceID) -> String? { uidByDevice[device] }
        func deviceID(forUID uid: String) -> AudioDeviceID? {
            uidByDevice.first(where: { $0.value == uid })?.key
        }
        func isMuted(device: AudioDeviceID) -> Bool? { mutedByDevice[device] }
        func isVolumeSettable(device: AudioDeviceID) -> Bool { settableByDevice[device] ?? false }
        func currentVolume(device: AudioDeviceID) -> Float? { volumeByDevice[device] }
        func setVolume(_ volume: Float, device: AudioDeviceID) -> Bool {
            guard isVolumeSettable(device: device) else { return false }
            volumeByDevice[device] = volume
            appliedVolumes.append(volume)
            return true
        }
    }

    private func waitUntil(_ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while !predicate() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    func testDuckAndRestoreAttenuateSmoothlyAndReturnToExactOriginalVolume() async {
        let fake = FakeVolumeController()
        let suite = "NuviTests.OutputDucker.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let ducker = OutputAudioDucker(
            controller: fake,
            defaults: defaults,
            attenuationFactor: 0.25,
            duckRampDurationNanos: 0,
            restoreRampDurationNanos: 0,
            rampSteps: 4,
            sleep: { _ in }
        )

        ducker.duck()
        await waitUntil { abs((fake.volumeByDevice[86] ?? 1) - 0.20) < 0.001 }
        XCTAssertEqual(fake.volumeByDevice[86] ?? -1, 0.20, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(fake.appliedVolumes.count, 4, "Ducking should ramp in steps")

        ducker.restore()
        await waitUntil { abs((fake.volumeByDevice[86] ?? 0) - 0.80) < 0.001 }
        XCTAssertEqual(fake.volumeByDevice[86] ?? -1, 0.80, accuracy: 0.001)
    }

    func testManualUserVolumeOverrideIsRespectedAndNeverOverwrittenOnRestore() async {
        let fake = FakeVolumeController()
        let ducker = OutputAudioDucker(
            controller: fake,
            defaults: nil,
            attenuationFactor: 0.25,
            duckRampDurationNanos: 0,
            restoreRampDurationNanos: 0,
            rampSteps: 2,
            sleep: { _ in }
        )

        ducker.duck()
        await waitUntil { abs((fake.volumeByDevice[86] ?? 1) - 0.20) < 0.001 }

        // User manually turns volume up to 0.65 while dictating.
        fake.volumeByDevice[86] = 0.65

        ducker.restore()
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(fake.volumeByDevice[86] ?? -1, 0.65, accuracy: 0.001,
                       "Manual user volume change during dictation must never be overwritten")
    }

    func testInterruptedRestorePreservesTrueOriginalVolumeAcrossRapidPTT() async {
        let fake = FakeVolumeController()
        let stepGate = DuckerGate()
        let releaseGate = DuckerGate()
        let ducker = OutputAudioDucker(
            controller: fake,
            defaults: nil,
            attenuationFactor: 0.25,
            duckRampDurationNanos: 0,
            restoreRampDurationNanos: 100_000_000,
            rampSteps: 4,
            sleep: { _ in
                await stepGate.signal()
                await releaseGate.wait()
            }
        )

        ducker.duck()
        await waitUntil { abs((fake.volumeByDevice[86] ?? 1) - 0.20) < 0.001 }

        // Start restoring (will pause mid-ramp around 0.35), then immediately duck again.
        ducker.restore()
        await stepGate.wait()
        let midVolume = fake.volumeByDevice[86] ?? 0
        XCTAssertGreaterThan(midVolume, 0.20)
        XCTAssertLessThan(midVolume, 0.80)

        ducker.duck()
        await releaseGate.signal()
        await waitUntil { abs((fake.volumeByDevice[86] ?? 1) - 0.20) < 0.001 }

        ducker.restoreImmediately()
        XCTAssertEqual(fake.volumeByDevice[86] ?? -1, 0.80, accuracy: 0.001,
                       "Rapid second PTT must preserve the true 0.80 original level without drift")
    }

    func testUnsettableMutedOrVeryLowVolumeOutputIsSafelyIgnored() async {
        let fake = FakeVolumeController()
        let ducker = OutputAudioDucker(
            controller: fake,
            defaults: nil,
            duckRampDurationNanos: 0,
            restoreRampDurationNanos: 0,
            rampSteps: 1,
            sleep: { _ in }
        )

        // HDMI monitor without settable volume
        fake.settableByDevice[86] = false
        ducker.duck()
        ducker.restoreImmediately()
        XCTAssertTrue(fake.appliedVolumes.isEmpty)

        // Muted output
        fake.settableByDevice[86] = true
        fake.mutedByDevice[86] = true
        ducker.duck()
        ducker.restoreImmediately()
        XCTAssertTrue(fake.appliedVolumes.isEmpty)

        // Already very quiet
        fake.mutedByDevice[86] = false
        fake.volumeByDevice[86] = 0.05
        ducker.duck()
        ducker.restoreImmediately()
        XCTAssertTrue(fake.appliedVolumes.isEmpty)
    }

    func testCrashRecoveryRestoresInterruptedDuckOnNextLaunch() async {
        let fake = FakeVolumeController()
        let suite = "NuviTests.OutputDuckerRecovery.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let firstLaunch = OutputAudioDucker(
            controller: fake,
            defaults: defaults,
            attenuationFactor: 0.25,
            duckRampDurationNanos: 0,
            restoreRampDurationNanos: 0,
            rampSteps: 1,
            sleep: { _ in }
        )
        firstLaunch.duck()
        await waitUntil { abs((fake.volumeByDevice[86] ?? 1) - 0.20) < 0.001 }

        // Simulate abrupt process termination (no restore called). Next launch recovers.
        let secondLaunch = OutputAudioDucker(controller: fake, defaults: defaults)
        secondLaunch.recoverInterruptedDuckIfNeeded()
        XCTAssertEqual(fake.volumeByDevice[86] ?? -1, 0.80, accuracy: 0.001)
    }

    func testSmoothVolumeDuckingStrategyUsesHALBackendInsteadOfVPIO() throws {
        let fakeVolume = FakeVolumeController()
        let ducker = OutputAudioDucker(
            controller: fakeVolume,
            defaults: nil,
            attenuationFactor: 0.25,
            duckRampDurationNanos: 0,
            restoreRampDurationNanos: 0,
            rampSteps: 1,
            sleep: { _ in }
        )
        let factory = RecordingStrategyBackendFactory()
        let service = AudioCaptureService(
            backendFactory: factory,
            inputDeviceOverride: 42,
            duckingStrategy: .smoothOutputVolume,
            outputDucker: ducker
        )

        _ = try service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))
        XCTAssertEqual(factory.requestedConfigurations, [AudioCaptureConfiguration(duckOtherAudio: false)],
                       "Smooth volume ducking must open fast HAL capture instead of slow VPIO")
        service.stop()
        ducker.restoreImmediately()
    }
}

private final class RecordingStrategyBackendFactory: AudioCaptureBackendFactory {
    var requestedConfigurations: [AudioCaptureConfiguration] = []

    func makeBackend(
        configuration: AudioCaptureConfiguration,
        inputDevice: AudioDeviceID
    ) throws -> AudioCaptureBackend {
        requestedConfigurations.append(configuration)
        return StubHALBackend(inputDevice: inputDevice)
    }
}

private final class StubHALBackend: AudioCaptureBackend {
    let kind: AudioCaptureBackendKind = .hal
    let lifecycle: AudioUnitLifecycle = StubHALUnitLifecycle()
    let captureFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let captureChannelCount = 1
    let maximumFramesPerSlice: UInt32 = 512
    let usesBluetoothInput = false
    let diagnostics: AudioCaptureDiagnostics

    init(inputDevice: AudioDeviceID) {
        diagnostics = AudioCaptureDiagnostics(
            requestedBackend: .hal,
            effectiveBackend: .hal,
            selectedInputUID: nil,
            selectedInputID: inputDevice,
            boundInputID: inputDevice,
            boundOutputID: nil,
            inputClientFormat: nil,
            outputClientFormat: nil,
            maximumFramesPerSlice: 512,
            cleanupComplete: false
        )
    }

    func installCallbacks(for session: AudioCaptureSession) throws {}
    func start() throws {}
    func cleanup() {}
}

private final class StubHALUnitLifecycle: AudioUnitLifecycle {
    var unit: AudioUnit? { nil }
    func stop() {}
    func uninitialize() {}
    func dispose() {}
}

private actor DuckerGate {
    private var signaled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        signaled = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    func wait() async {
        guard !signaled else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
