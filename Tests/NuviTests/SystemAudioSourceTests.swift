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
        XCTAssertEqual(input.opened, [])
        XCTAssertEqual(factory.devices, [77])
        XCTAssertEqual(factory.configurations, [AudioCaptureConfiguration(duckOtherAudio: true)])
    }

    func testAnUnavailableTapIsReportedAsSuch() {
        let service = AudioCaptureService(
            backendFactory: RecordingFactory(),
            openSystemAudio: { _ in throw AudioCaptureError.microphoneUnavailable("no tap") }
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
        for input in [
            AudioInputSelection.device(uid: "usb-mic"), .app(bundleID: "com.spotify.client"), .systemAudio,
            .systemDefault, .automatic
        ] {
            settings.audioInput = input
            XCTAssertEqual(SettingsStore(defaults: defaults).audioInput, input)
        }
        defaults.set("usb-mic", forKey: "nuvi.inputDeviceUID")
        XCTAssertEqual(settings.audioInput, .device(uid: "usb-mic"))
        defaults.set("systemAudio", forKey: "nuvi.audioSource")
        XCTAssertEqual(settings.audioInput, .systemAudio)
    }

    func testOneAppIsTappedAloneWithoutTheMicrophonePermission() async {
        let input = FakeSystemInput(), factory = RecordingFactory()
        let service = makeService(factory, input: input)
        let app = AudioInputSelection.app(bundleID: "com.spotify.client")
        let permitted = await service.requestPermission(for: app)
        XCTAssertTrue(permitted)
        _ = try? service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true, input: app))
        XCTAssertEqual(input.opened, [app])
        XCTAssertEqual(factory.devices, [input.deviceID])
        XCTAssertEqual(factory.configurations, [AudioCaptureConfiguration(input: app)])
    }

    func testAnAppIsListedOnceByItsVisibleName() {
        let apps = AudioApp.listed([
            AudioApp(bundleID: "net.whatsapp.WhatsApp", name: "\u{200E}WhatsApp"),
            AudioApp(bundleID: "com.apple.Safari", name: "Safari"),
            AudioApp(bundleID: "com.apple.Safari", name: "Safari")
        ])
        XCTAssertEqual(apps.map(\.name), ["Safari", "WhatsApp"])
    }

    private func system(ducking: Bool = false) -> AudioCaptureConfiguration {
        AudioCaptureConfiguration(duckOtherAudio: ducking, input: .systemAudio)
    }

    private func makeService(
        _ factory: RecordingFactory, input: FakeSystemInput
    ) -> AudioCaptureService {
        AudioCaptureService(
            backendFactory: factory, inputDeviceOverride: 77,
            openSystemAudio: {
                input.opened.append($0); return input
            }
        )
    }
}

private final class FakeSystemInput: SystemAudioInput {
    let deviceID: AudioDeviceID = 4242
    var opened: [AudioInputSelection] = []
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
