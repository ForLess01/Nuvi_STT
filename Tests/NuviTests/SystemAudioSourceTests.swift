import AVFoundation
import CoreAudio
import XCTest
@testable import Nuvi

final class SystemAudioSourceTests: XCTestCase {
    func testMacAudioReplacesTheMicrophoneWithoutTouchingThePlayback() async throws {
        let input = FakeSystemInput(), factory = RecordingFactory()
        let service = makeService(factory, input: input)

        let permitted = await service.requestPermission(for: .systemAudio)
        XCTAssertTrue(permitted, "The microphone permission is not needed")
        _ = try? service.start(configuration: system(ducking: true))

        XCTAssertEqual(factory.devices, [input.deviceID])
        XCTAssertEqual(factory.configurations, [system()])
    }

    func testTheTapIsClosedWhenTheCaptureFailsToStart() {
        let input = FakeSystemInput()
        let service = makeService(RecordingFactory(), input: input)
        XCTAssertThrowsError(try service.start(configuration: system()))
        XCTAssertEqual(input.closes, 1)
    }

    func testTheMicrophoneNeverOpensTheTap() {
        let input = FakeSystemInput(), factory = RecordingFactory()
        let service = makeService(factory, input: input)
        _ = try? service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))
        XCTAssertEqual(input.opens, 0)
        XCTAssertEqual(factory.devices, [77])
        XCTAssertEqual(factory.configurations, [AudioCaptureConfiguration(duckOtherAudio: true)])
    }

    func testAnUnavailableTapIsReportedAsSuch() {
        let service = AudioCaptureService(
            backendFactory: RecordingFactory(),
            openSystemAudio: { throw AudioCaptureError.microphoneUnavailable("no tap") }
        )
        XCTAssertThrowsError(try service.start(configuration: system())) {
            XCTAssertEqual($0 as? AudioCaptureError, .microphoneUnavailable("no tap"))
        }
    }

    /// Nothing about the system sound is a microphone held by another app.
    func testAnUnexpectedFailureDoesNotBlameTheMicrophone() {
        let factory = RecordingFactory()
        factory.error = NSError(domain: "test", code: 1)
        let service = makeService(factory, input: FakeSystemInput())
        XCTAssertThrowsError(try service.start(configuration: system())) {
            guard case AudioCaptureError.microphoneUnavailable = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try service.start(configuration: AudioCaptureConfiguration())) {
            XCTAssertEqual($0 as? AudioCaptureError, .microphoneInUse)
        }
    }

    func testEveryInputIsRememberedAndReadsWhat250Saved() throws {
        let suite = "SystemAudioSourceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.audioInput, .automatic)
        for input in [AudioInputSelection.device(uid: "usb-mic"), .systemAudio, .systemDefault, .automatic] {
            settings.audioInput = input
            XCTAssertEqual(SettingsStore(defaults: defaults).audioInput, input)
        }
        defaults.set("usb-mic", forKey: "nuvi.inputDeviceUID")
        XCTAssertEqual(settings.audioInput, .device(uid: "usb-mic"))
        defaults.set("systemAudio", forKey: "nuvi.audioSource")
        XCTAssertEqual(settings.audioInput, .systemAudio)
    }

    private func system(ducking: Bool = false) -> AudioCaptureConfiguration {
        AudioCaptureConfiguration(duckOtherAudio: ducking, input: .systemAudio)
    }

    private func makeService(
        _ factory: RecordingFactory, input: FakeSystemInput
    ) -> AudioCaptureService {
        AudioCaptureService(
            backendFactory: factory, inputDeviceOverride: 77,
            openSystemAudio: { input.opens += 1; return input }
        )
    }
}

private final class FakeSystemInput: SystemAudioInput {
    let deviceID: AudioDeviceID = 4242
    var opens = 0
    var closes = 0
    func close() { closes += 1 }
}

/// Records what was asked for and then fails, so no hardware is opened.
private final class RecordingFactory: AudioCaptureBackendFactory {
    var devices: [AudioDeviceID] = []
    var configurations: [AudioCaptureConfiguration] = []
    var error: Error = AudioCaptureError.microphoneUnavailable("fake")

    func makeBackend(
        configuration: AudioCaptureConfiguration, inputDevice: AudioDeviceID
    ) throws -> AudioCaptureBackend {
        devices.append(inputDevice)
        configurations.append(configuration)
        throw error
    }
}
