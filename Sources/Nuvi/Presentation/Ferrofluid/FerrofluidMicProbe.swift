import Foundation
import Combine

/// Drives the Appearance preview from the selected audio source so the user can
/// tune the ferrofluid against real sound. It owns a throwaway capture session
/// and only publishes the normalized level — the PCM stream is drained and
/// discarded (we don't transcribe here).
@MainActor
public final class FerrofluidMicProbe: ObservableObject {
    @Published public private(set) var level: Float = 0
    @Published public private(set) var spectrum: AudioSpectrum = .zero
    @Published public private(set) var active = false
    @Published public private(set) var denied = false
    /// Whether any sound has arrived since the test started.
    @Published public private(set) var heard = false

    /// What the running test listens to.
    private(set) var input = AudioInputSelection.automatic
    private let selectedInput: () -> AudioInputSelection
    private let capture: AudioCapturing
    private let control: SerialAudioCaptureControl
    private var sessionID: UUID?
    private var startupTask: Task<Void, Never>?
    private var drainTask: Task<Void, Never>?

    public convenience init() {
        self.init(capture: AudioCaptureService())
    }

    internal init(
        capture: AudioCapturing,
        input: @escaping () -> AudioInputSelection = { SettingsStore.shared.audioInput }
    ) {
        selectedInput = input
        self.capture = capture
        control = SerialAudioCaptureControl(capture: capture)
    }

    public func toggle() {
        sessionID != nil ? stop() : start()
    }

    public func start() {
        guard sessionID == nil else { return }
        let id = UUID()
        sessionID = id
        input = selectedInput()
        let input = input
        startupTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let permitted = await capture.requestPermission(for: input)
            guard sessionID == id, !Task.isCancelled else { return }
            guard permitted else {
                denied = true
                sessionID = nil
                return
            }
            denied = false
            heard = false
            do {
                let stream = try await control.start(
                    id: id,
                    configuration: AudioCaptureConfiguration(duckOtherAudio: false, input: input),
                    onLevel: { [weak self] level in
                        Task { @MainActor in
                            guard let self, self.sessionID == id else { return }
                            self.level = level
                        }
                    },
                    onSpectrum: { [weak self] spectrum in
                        Task { @MainActor in
                            guard let self, self.sessionID == id else { return }
                            self.spectrum = spectrum
                            self.level = spectrum.level
                            if spectrum.level > 0, !self.heard { self.heard = true }
                        }
                    }
                )
                guard sessionID == id, !Task.isCancelled else {
                    control.stop(id: id)
                    return
                }
                active = true
                // Drain and discard preview PCM; termination belongs to this ID.
                drainTask = Task { @MainActor [weak self] in
                    for await _ in stream {}
                    guard let self, self.sessionID == id else { return }
                    self.stop()
                }
            } catch {
                guard sessionID == id else { return }
                stop()
            }
        }
    }

    public func stop() {
        let id = sessionID
        sessionID = nil
        startupTask?.cancel()
        startupTask = nil
        if let id { control.stop(id: id) }
        drainTask?.cancel()
        drainTask = nil
        spectrum = .zero
        level = 0
        active = false
    }
}
