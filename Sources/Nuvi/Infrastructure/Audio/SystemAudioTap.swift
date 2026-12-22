import CoreAudio
import Foundation

/// Where dictation listens.
public enum AudioSource: String, CaseIterable, Sendable {
    case microphone
    /// Whatever the Mac is playing: a call, a video, a voice note.
    case systemAudio
}

/// An input device that carries the Mac's own output.
internal protocol SystemAudioInput: AnyObject {
    var deviceID: AudioDeviceID { get }
    func close()
}

/// Taps the output of every process except Nuvi, whose sound cues must not reach the
/// transcription, and wraps it in a private input device that a HAL unit can open like
/// a microphone. Playback goes on as usual.
///
/// macOS asks for permission the first time. If it is denied the tap still opens but
/// delivers silence; there is no public way to read that decision.
internal final class SystemAudioTap: SystemAudioInput {
    private(set) var deviceID = AudioDeviceID(kAudioObjectUnknown)
    private var tapID = AudioObjectID(kAudioObjectUnknown)

    init() throws {
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: Self.ownProcess().map { [$0] } ?? [])
        description.name = "Nuvi"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw Self.unavailable(status) }

        let device: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Nuvi System Audio",
            kAudioAggregateDeviceUIDKey: "nuvi.system-audio.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            // Otherwise nothing arrives, not even silence, until some app plays a sound.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        status = AudioHardwareCreateAggregateDevice(device as CFDictionary, &deviceID)
        guard status == noErr else {
            close()
            throw Self.unavailable(status)
        }
    }

    deinit { close() }

    func close() {
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        deviceID = AudioDeviceID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private static func ownProcess() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = getpid()
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process
        )
        return status == noErr && process != kAudioObjectUnknown ? process : nil
    }

    private static func unavailable(_ status: OSStatus) -> AudioCaptureError {
        .microphoneUnavailable(tr(
            "Nuvi could not listen to the Mac's audio (status \(status))",
            "Nuvi no pudo escuchar el audio de la Mac (estado \(status))"
        ))
    }
}
