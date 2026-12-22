import AVFoundation
import CoreAudio
import XCTest
@testable import Nuvi

final class SystemAudioSourceTests: XCTestCase {
    func testMacAudioReplacesTheMicrophoneWithoutTouchingThePlayback() async throws {
        let input = FakeSystemInput(), factory = RecordingFactory()
        let service = makeService(factory, input: input, source: .systemAudio)

        let permitted = await service.requestPermission()
        XCTAssertTrue(permitted, "The microphone permission is not needed")
        _ = try? service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))

        XCTAssertEqual(factory.devices, [input.deviceID])
        XCTAssertEqual(factory.configurations, [AudioCaptureConfiguration(duckOtherAudio: false)])
    }

    func testTheTapIsClosedWhenTheCaptureFailsToStart() {
        let input = FakeSystemInput()
        let service = makeService(RecordingFactory(), input: input, source: .systemAudio)
        XCTAssertThrowsError(try service.start(configuration: AudioCaptureConfiguration()))
        XCTAssertEqual(input.closes, 1)
    }

    func testTheMicrophoneNeverOpensTheTap() {
        let input = FakeSystemInput(), factory = RecordingFactory()
        let service = makeService(factory, input: input, source: .microphone)
        _ = try? service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))
        XCTAssertEqual(input.opens, 0)
        XCTAssertEqual(factory.devices, [77])
        XCTAssertEqual(factory.configurations, [AudioCaptureConfiguration(duckOtherAudio: true)])
    }

    func testAnUnavailableTapIsReportedAsSuch() {
        let service = AudioCaptureService(
            backendFactory: RecordingFactory(), audioSource: { .systemAudio },
            openSystemAudio: { throw AudioCaptureError.microphoneUnavailable("no tap") }
        )
        XCTAssertThrowsError(try service.start(configuration: AudioCaptureConfiguration())) {
            XCTAssertEqual($0 as? AudioCaptureError, .microphoneUnavailable("no tap"))
        }
    }

    func testSwitchingSourcesKeepsTheChosenMicrophone() throws {
        let suite = "SystemAudioSourceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.audioSource, .microphone)
        settings.inputDeviceUID = "usb-mic"
        settings.audioSource = .systemAudio
        settings.audioSource = .microphone
        XCTAssertEqual(settings.inputDeviceUID, "usb-mic")
    }

    private func makeService(
        _ factory: RecordingFactory, input: FakeSystemInput, source: AudioSource
    ) -> AudioCaptureService {
        AudioCaptureService(
            backendFactory: factory, inputDeviceOverride: 77, audioSource: { source },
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

    func makeBackend(
        configuration: AudioCaptureConfiguration, inputDevice: AudioDeviceID
    ) throws -> AudioCaptureBackend {
        devices.append(inputDevice)
        configurations.append(configuration)
        throw AudioCaptureError.microphoneUnavailable("fake")
    }
}
