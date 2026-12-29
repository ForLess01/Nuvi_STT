import AudioToolbox
import CoreAudio
import Foundation
import os

/// Strategy used when `AudioCaptureConfiguration.duckOtherAudio` is enabled.
///
/// Production uses `.smoothOutputVolume` (fast HAL capture + guarded CoreAudio
/// `VirtualMainVolume` attenuation, ~80-100 ms PTT latency). `.voiceProcessingIO`
/// retains the full-duplex VPIO path for direct backend/lifecycle regression tests.
public enum AudioDuckingStrategy: Equatable, Sendable {
    case smoothOutputVolume
    case voiceProcessingIO
}

/// Hardware seam for reading and setting the output device's virtual main volume.
/// Injected in tests so unit tests never touch the developer's Mac volume.
internal protocol AudioOutputVolumeControlling: AnyObject, Sendable {
    func defaultOutputDeviceID() -> AudioDeviceID?
    func deviceUID(for device: AudioDeviceID) -> String?
    func deviceID(forUID uid: String) -> AudioDeviceID?
    func isMuted(device: AudioDeviceID) -> Bool?
    func isVolumeSettable(device: AudioDeviceID) -> Bool
    func currentVolume(device: AudioDeviceID) -> Float?
    @discardableResult
    func setVolume(_ volume: Float, device: AudioDeviceID) -> Bool
}

internal final class SystemAudioOutputVolumeController: AudioOutputVolumeControlling, @unchecked Sendable {
    static let shared = SystemAudioOutputVolumeController()

    func defaultOutputDeviceID() -> AudioDeviceID? {
        AudioInputDevice.defaultOutputDeviceID()
    }

    func deviceUID(for device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    func deviceID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
            size > 0
        else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr
        else { return nil }
        return devices.first { deviceUID(for: $0) == uid }
    }

    func isMuted(device: AudioDeviceID) -> Bool? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr else { return nil }
        return muted != 0
    }

    func isVolumeSettable(device: AudioDeviceID) -> Bool {
        var address = virtualMainVolumeAddress()
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(device, &address, &settable)
        return status == noErr && settable.boolValue
    }

    func currentVolume(device: AudioDeviceID) -> Float? {
        var address = virtualMainVolumeAddress()
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume)
        guard status == noErr, volume.isFinite else { return nil }
        return min(1, max(0, volume))
    }

    @discardableResult
    func setVolume(_ volume: Float, device: AudioDeviceID) -> Bool {
        var address = virtualMainVolumeAddress()
        var clamped: Float32 = min(1, max(0, volume))
        let status = AudioObjectSetPropertyData(
            device,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &clamped
        )
        return status == noErr
    }

    private func virtualMainVolumeAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

/// Smoothly attenuates the current output device's virtual main volume while
/// dictation is active and restores the exact prior volume on stop/cancel.
///
/// Safety guarantees:
/// - Skips muted outputs, very low volumes (<= 0.08), and devices whose volume
///   cannot be set (e.g. HDMI/DisplayPort without hardware volume control).
/// - Tracks the exact `lastAppliedVolume`; if the user manually changes volume
///   during dictation, Nuvi aborts duck/restore rather than fighting the user.
/// - Preserves `originalVolume` across rapid back-to-back PTT presses so an
///   interrupted restore ramp never causes cumulative volume drift.
/// - Persists a recovery checkpoint in `UserDefaults` so even an unexpected
///   crash restores volume on next launch if the device is still at the ducked level.
internal final class OutputAudioDucker: @unchecked Sendable {
    static let shared = OutputAudioDucker()

    /// The volume slider of a Mac is logarithmic: 80 % to 20 % is 38 dB on its speakers.
    /// Equal steps start and end with a jump, so each fade has its own shape.
    private enum Fade {
        /// Slow at both ends: nobody should notice when the sound starts to go down.
        case lowering
        /// Quick at first, because what is nearly silent does not startle and the
        /// confirmation sounds play then. It settles slowly.
        case restoring

        func progress(_ time: Float) -> Float {
            switch self {
            case .lowering: return time * time * (3 - 2 * time)
            case .restoring: return time * (2 - time)
            }
        }
    }

    private struct RecoveryCheckpoint: Codable {
        let deviceUID: String
        let originalVolume: Float
        let duckedVolume: Float
    }

    private struct State {
        var deviceID: AudioDeviceID?
        var deviceUID: String?
        var originalVolume: Float?
        var targetDuckedVolume: Float?
        var lastAppliedVolume: Float?
        var generation: UInt64 = 0
        var isDucking = false
        var rampTask: Task<Void, Never>?
    }

    private static let recoveryDefaultsKey = "nuvi.audioDuckRecovery"
    private static let manualOverrideTolerance: Float = 0.03
    private static let minimumDuckableVolume: Float = 0.08

    private let controller: AudioOutputVolumeControlling
    private let defaults: UserDefaults?
    private let attenuationFactor: Float
    private let duckRampDurationNanos: UInt64
    private let restoreRampDurationNanos: UInt64
    private let rampSteps: Int
    private let sleep: @Sendable (UInt64) async -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        controller: AudioOutputVolumeControlling = SystemAudioOutputVolumeController.shared,
        defaults: UserDefaults? = .standard,
        attenuationFactor: Float = 0.25,
        duckRampDurationNanos: UInt64 = 500_000_000,
        restoreRampDurationNanos: UInt64 = 300_000_000,
        rampSteps: Int = 50,
        sleep: @escaping @Sendable (UInt64) async -> Void = { delay in
            try? await Task.sleep(nanoseconds: delay)
        }
    ) {
        self.controller = controller
        self.defaults = defaults
        self.attenuationFactor = min(0.95, max(0.05, attenuationFactor))
        self.duckRampDurationNanos = duckRampDurationNanos
        self.restoreRampDurationNanos = restoreRampDurationNanos
        self.rampSteps = max(1, rampSteps)
        self.sleep = sleep
    }

    /// Smoothly ducks the current default output device. Safe to call repeatedly
    /// (including while an earlier restore ramp is still finishing).
    func duck() {
        let plan: (device: AudioDeviceID, start: Float, target: Float, generation: UInt64)? = state.withLock { s in
            if s.isDucking { return nil }
            s.rampTask?.cancel()
            s.rampTask = nil

            guard let device = controller.defaultOutputDeviceID(),
                controller.isVolumeSettable(device: device),
                controller.isMuted(device: device) != true,
                let current = controller.currentVolume(device: device)
            else {
                clearLocked(&s)
                return nil
            }

            // If we interrupted an in-flight restore on the same device and the
            // user did not override volume manually, keep the true original level
            // so rapid back-to-back PTT sessions never drift downward.
            let original: Float
            if s.deviceID == device,
                let savedOriginal = s.originalVolume,
                let lastApplied = s.lastAppliedVolume,
                abs(current - lastApplied) <= Self.manualOverrideTolerance
            {
                original = savedOriginal
            } else {
                guard current > Self.minimumDuckableVolume else {
                    clearLocked(&s)
                    return nil
                }
                original = current
            }

            let target = max(0.04, min(original, original * attenuationFactor))
            guard target < current - 0.005 else {
                clearLocked(&s)
                return nil
            }

            s.generation &+= 1
            s.deviceID = device
            s.deviceUID = controller.deviceUID(for: device)
            s.originalVolume = original
            s.targetDuckedVolume = target
            s.lastAppliedVolume = current
            s.isDucking = true
            persistCheckpoint(deviceUID: s.deviceUID, original: original, ducked: target)
            return (device, current, target, s.generation)
        }

        guard let plan else { return }
        startRamp(
            device: plan.device,
            from: plan.start,
            to: plan.target,
            durationNanos: duckRampDurationNanos,
            fade: .lowering,
            generation: plan.generation,
            clearOnCompletion: false
        )
    }

    /// Smoothly restores the output volume when dictation ends, unless the user
    /// manually changed the volume while dictating.
    func restore() {
        let plan: (device: AudioDeviceID, start: Float, target: Float, generation: UInt64)? = state.withLock { s in
            guard s.isDucking,
                let device = s.deviceID,
                let original = s.originalVolume,
                let lastApplied = s.lastAppliedVolume
            else {
                return nil
            }
            s.rampTask?.cancel()
            s.rampTask = nil
            s.isDucking = false

            guard controller.isVolumeSettable(device: device),
                let current = controller.currentVolume(device: device),
                abs(current - lastApplied) <= Self.manualOverrideTolerance
            else {
                // User changed the volume manually or device is gone: respect it.
                clearLocked(&s)
                return nil
            }

            s.generation &+= 1
            s.lastAppliedVolume = current
            return (device, current, original, s.generation)
        }

        guard let plan else { return }
        startRamp(
            device: plan.device,
            from: plan.start,
            to: plan.target,
            durationNanos: restoreRampDurationNanos,
            fade: .restoring,
            generation: plan.generation,
            clearOnCompletion: true
        )
    }

    /// Synchronous immediate restore for `applicationWillTerminate` / `deinit`.
    func restoreImmediately() {
        let snapshot: (device: AudioDeviceID, original: Float, lastApplied: Float)? = state.withLock { s in
            s.rampTask?.cancel()
            s.rampTask = nil
            guard let device = s.deviceID,
                let original = s.originalVolume,
                let lastApplied = s.lastAppliedVolume
            else {
                clearLocked(&s)
                return nil
            }
            clearLocked(&s)
            return (device, original, lastApplied)
        }
        guard let snapshot else { return }
        guard controller.isVolumeSettable(device: snapshot.device),
            let current = controller.currentVolume(device: snapshot.device),
            abs(current - snapshot.lastApplied) <= Self.manualOverrideTolerance
        else {
            return
        }
        _ = controller.setVolume(snapshot.original, device: snapshot.device)
    }

    /// Recovers output volume on launch if a previous Nuvi process crashed while
    /// actively ducking and the device is still sitting at the ducked level.
    func recoverInterruptedDuckIfNeeded() {
        guard let defaults,
            let data = defaults.data(forKey: Self.recoveryDefaultsKey)
        else { return }
        defaults.removeObject(forKey: Self.recoveryDefaultsKey)
        guard let checkpoint = try? JSONDecoder().decode(RecoveryCheckpoint.self, from: data),
            let device = controller.deviceID(forUID: checkpoint.deviceUID),
            controller.isVolumeSettable(device: device),
            let current = controller.currentVolume(device: device),
            abs(current - checkpoint.duckedVolume) <= Self.manualOverrideTolerance
        else {
            return
        }
        _ = controller.setVolume(checkpoint.originalVolume, device: device)
    }

    // MARK: - Ramp execution

    private func startRamp(
        device: AudioDeviceID,
        from startVolume: Float,
        to targetVolume: Float,
        durationNanos: UInt64,
        fade: Fade,
        generation: UInt64,
        clearOnCompletion: Bool
    ) {
        let steps = rampSteps
        let stepDelay = steps > 1 ? durationNanos / UInt64(steps) : 0
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            for step in 1...steps {
                guard !Task.isCancelled else { return }
                let progress = fade.progress(Float(step) / Float(steps))
                let nextVolume = startVolume + (targetVolume - startVolume) * progress
                let shouldContinue = self.applyRampStep(
                    device: device,
                    nextVolume: nextVolume,
                    generation: generation
                )
                guard shouldContinue else { return }
                if step < steps, stepDelay > 0 {
                    await self.sleep(stepDelay)
                }
            }
            if clearOnCompletion {
                self.state.withLock { s in
                    guard s.generation == generation else { return }
                    self.clearLocked(&s)
                }
            }
        }
        state.withLock { s in
            guard s.generation == generation else {
                task.cancel()
                return
            }
            s.rampTask = task
        }
    }

    private func applyRampStep(
        device: AudioDeviceID,
        nextVolume: Float,
        generation: UInt64
    ) -> Bool {
        state.withLock { s in
            guard s.generation == generation else { return false }
            guard let expected = s.lastAppliedVolume,
                let current = controller.currentVolume(device: device)
            else {
                clearLocked(&s)
                return false
            }
            if abs(current - expected) > Self.manualOverrideTolerance {
                // User manually adjusted volume — yield immediately.
                clearLocked(&s)
                return false
            }
            guard controller.setVolume(nextVolume, device: device) else {
                clearLocked(&s)
                return false
            }
            s.lastAppliedVolume = nextVolume
            return true
        }
    }

    private func clearLocked(_ s: inout State) {
        s.deviceID = nil
        s.deviceUID = nil
        s.originalVolume = nil
        s.targetDuckedVolume = nil
        s.lastAppliedVolume = nil
        s.isDucking = false
        s.rampTask = nil
        clearCheckpoint()
    }

    private func persistCheckpoint(deviceUID: String?, original: Float, ducked: Float) {
        guard let defaults, let deviceUID, !deviceUID.isEmpty else { return }
        let checkpoint = RecoveryCheckpoint(
            deviceUID: deviceUID,
            originalVolume: original,
            duckedVolume: ducked
        )
        if let encoded = try? JSONEncoder().encode(checkpoint) {
            defaults.set(encoded, forKey: Self.recoveryDefaultsKey)
        }
    }

    private func clearCheckpoint() {
        defaults?.removeObject(forKey: Self.recoveryDefaultsKey)
    }
}
