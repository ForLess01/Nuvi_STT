import AVFoundation
import CoreAudio
import os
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

    /// The defaults are what people hear. The volume slider of a Mac is logarithmic, so
    /// 80 % to 20 % is 38 dB: in 60 ms and six equal steps it sounded like a cut.
    func testDefaultDuckFadesOutGentlyInsteadOfCuttingTheSound() async {
        let fake = FakeVolumeController()
        let elapsed = OSAllocatedUnfairLock(initialState: UInt64(0))
        let ducker = OutputAudioDucker(
            controller: fake,
            defaults: nil,
            sleep: { delay in elapsed.withLock { $0 += delay } }
        )

        ducker.duck()
        await waitUntil { abs((fake.volumeByDevice[86] ?? 1) - 0.20) < 0.001 }

        let volumes = [0.80] + fake.appliedVolumes
        let steps = zip(volumes, volumes.dropFirst()).map { $0 - $1 }
        let largest = steps.max() ?? 1
        XCTAssertGreaterThanOrEqual(elapsed.withLock { $0 }, 400_000_000)
        XCTAssertLessThan(largest, 0.03, "No single step may be heard, or taken for the user")
        XCTAssertLessThan(steps.first ?? 1, largest / 4, "It must start slowly")
        XCTAssertLessThan(steps.last ?? 1, largest / 4, "It must settle slowly")
        XCTAssertTrue(steps.allSatisfy { $0 >= 0 }, "The volume must never go back up")
        ducker.restoreImmediately()
    }

    /// The sound that confirms the end plays during the restore: it cannot wait for a slow start.
    func testDefaultRestoreComesBackSoonAndSettlesGently() async {
        let fake = FakeVolumeController()
        let elapsed = OSAllocatedUnfairLock(initialState: UInt64(0))
        let ducker = OutputAudioDucker(
            controller: fake,
            defaults: nil,
            sleep: { delay in elapsed.withLock { $0 += delay } }
        )
        ducker.duck()
        await waitUntil { abs((fake.volumeByDevice[86] ?? 1) - 0.20) < 0.001 }
        fake.appliedVolumes = []
        elapsed.withLock { $0 = 0 }

        ducker.restore()
        await waitUntil { abs((fake.volumeByDevice[86] ?? 0) - 0.80) < 0.0001 }

        let volumes = fake.appliedVolumes
        let duration = elapsed.withLock { $0 }
        XCTAssertGreaterThanOrEqual(duration, 200_000_000)
        XCTAssertLessThanOrEqual(duration, 350_000_000)
        XCTAssertGreaterThan(volumes[volumes.count / 2], 0.60, "Most of the volume is back at half time")
        XCTAssertLessThan(volumes[volumes.count - 1] - volumes[volumes.count - 2], 0.005)
    }

    func testReleasingDuringTheFadeReturnsToTheOriginalVolume() async {
        let fake = FakeVolumeController()
        let stepGate = DuckerGate()
        let releaseGate = DuckerGate()
        let ducker = OutputAudioDucker(
            controller: fake,
            defaults: nil,
            sleep: { _ in
                await stepGate.signal()
                await releaseGate.wait()
            }
        )

        ducker.duck()
        await stepGate.wait()
        XCTAssertGreaterThan(fake.volumeByDevice[86] ?? 0, 0.20, "The fade is still going")
        ducker.restore()
        await releaseGate.signal()

        await waitUntil { abs((fake.volumeByDevice[86] ?? 0) - 0.80) < 0.0001 }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(fake.volumeByDevice[86] ?? -1, 0.80, accuracy: 0.0001)
        XCTAssertGreaterThan(fake.appliedVolumes.min() ?? 0, 0.70, "The cancelled fade must not go on")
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
        XCTAssertEqual(
            fake.volumeByDevice[86] ?? -1, 0.65, accuracy: 0.001,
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
        XCTAssertEqual(
            fake.volumeByDevice[86] ?? -1, 0.80, accuracy: 0.001,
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
        XCTAssertEqual(
            factory.requestedConfigurations, [AudioCaptureConfiguration(duckOtherAudio: false)],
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
