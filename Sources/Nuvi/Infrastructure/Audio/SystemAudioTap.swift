import CoreAudio
import Foundation

/// What dictation listens to.
public enum AudioInputSelection: Hashable, Sendable {
    /// The built-in microphone, so a Bluetooth headset keeps its playback quality.
    case automatic
    case systemDefault
    case device(uid: String)
    /// Everything this Mac is playing.
    case systemAudio
    /// What one app is playing: a call, a video, a voice note.
    case app(bundleID: String)

    /// Sound the Mac plays, as opposed to what a microphone picks up.
    var isPlayback: Bool {
        switch self {
        case .systemAudio, .app: return true
        case .automatic, .systemDefault, .device: return false
        }
    }

    var appID: String? {
        guard case let .app(bundleID) = self else { return nil }
        return bundleID
    }

    /// How a playing source is called while Nuvi listens to it.
    var playbackName: String? {
        switch self {
        case .systemAudio: return tr("system audio", "el audio del sistema")
        case let .app(bundleID): return AudioApp.name(of: bundleID)
        case .automatic, .systemDefault, .device: return nil
        }
    }
}

/// An input device that carries the Mac's own output.
internal protocol SystemAudioInput: AnyObject {
    var deviceID: AudioDeviceID { get }
    func close()
}

/// Taps the output of one app, or of every process except Nuvi, whose sound cues must
/// not reach the transcription, and wraps it in a private input device that a HAL unit
/// can open like a microphone. Playback goes on as usual.
///
/// macOS asks for permission the first time. If it is denied the tap still opens but
/// delivers silence; there is no public way to read that decision.
internal final class SystemAudioTap: SystemAudioInput, @unchecked Sendable {
    private(set) var deviceID = AudioDeviceID(kAudioObjectUnknown)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapped: Set<AudioObjectID> = []
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "nuvi.system-audio")
    private var processListener: AudioObjectPropertyListenerBlock?

    init(_ input: AudioInputSelection) throws {
        let description: CATapDescription
        if case let .app(bundleID) = input {
            // An app that has not played yet has no process to tap; `follow` adds it.
            tapped = AudioApp.processes(of: bundleID)
            description = CATapDescription(monoMixdownOfProcesses: Array(tapped))
        } else {
            description = CATapDescription(monoGlobalTapButExcludeProcesses: Self.ownProcess().map { [$0] } ?? [])
        }
        tapID = try Self.makeTap(description)

        let device: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Nuvi System Audio",
            kAudioAggregateDeviceUIDKey: "nuvi.system-audio.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            // Otherwise nothing arrives, not even silence, until some app plays a sound.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]
        let status = AudioHardwareCreateAggregateDevice(device as CFDictionary, &deviceID)
        guard status == noErr else {
            close()
            throw Self.unavailable(status)
        }
        if case let .app(bundleID) = input { follow(bundleID) }
    }

    deinit { close() }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        if let processListener {
            var address = Self.processList
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, queue, processListener
            )
        }
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        processListener = nil
        deviceID = AudioDeviceID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    /// Apps play from processes that come and go, such as a browser tab.
    private func follow(_ bundleID: String) {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.update(bundleID) }
        var address = Self.processList
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, queue, listener
        )
        guard status == noErr else {
            NuviLog.write("Nuvi/audio: new sounds of the app will not be noticed (status \(status))")
            return
        }
        lock.withLock { processListener = listener }
        // A process may have appeared before the listener did.
        queue.async { [weak self] in self?.update(bundleID) }
    }

    private func update(_ bundleID: String) {
        let processes = AudioApp.processes(of: bundleID)
        lock.lock()
        defer { lock.unlock() }
        guard deviceID != kAudioObjectUnknown, processes != tapped else { return }
        guard !processes.isEmpty else {
            // The app may come back with the same identifiers, which need a new tap.
            tapped = []
            return
        }
        // macOS refuses to change a tap, so a new one takes its place in the device.
        let description = CATapDescription(monoMixdownOfProcesses: Array(processes))
        guard let replacement = try? Self.makeTap(description) else { return }
        var address = Self.address(kAudioAggregateDevicePropertyTapList)
        var list = Unmanaged.passRetained([description.uuid.uuidString] as CFArray)
        defer { list.release() }
        let status = AudioObjectSetPropertyData(
            deviceID, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CFArray>>.size), &list
        )
        guard status == noErr else {
            NuviLog.write("Nuvi/audio: could not follow the app's new sound (status \(status))")
            AudioHardwareDestroyProcessTap(replacement)
            return
        }
        AudioHardwareDestroyProcessTap(tapID)
        tapID = replacement
        tapped = processes
    }

    private static func makeTap(_ description: CATapDescription) throws -> AudioObjectID {
        description.name = "Nuvi"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw unavailable(status) }
        return tap
    }

    private static let processList = address(kAudioHardwarePropertyProcessObjectList)

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func ownProcess() -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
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
        unavailable("status \(status)")
    }

    static func unavailable(_ reason: String) -> AudioCaptureError {
        .microphoneUnavailable(
            tr(
                "Nuvi could not listen to the system audio (\(reason))",
                "Nuvi no pudo escuchar el audio del sistema (\(reason))"
            ))
    }
}
