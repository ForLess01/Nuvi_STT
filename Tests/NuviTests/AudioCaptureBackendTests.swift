import XCTest
import AVFoundation
import AudioToolbox
import CoreAudio
import os
@testable import Nuvi

final class AudioCaptureBackendTests: XCTestCase {
    func testEachPTTReleaseDisposesVPIOAndFinishesItsOwnStream() async throws {
        let operations = RecordingNativeOperations()
        let service = AudioCaptureService(
            backendFactory: NativeAudioCaptureBackendFactory(
                operations: operations, devices: TestAudioDeviceProvider(outputDevice: 202)
            ),
            inputDeviceOverride: 101
        )

        for cycle in 1...2 {
            let stream = try service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))
            let callback = try XCTUnwrap(operations.captureCallback)
            let context = try XCTUnwrap(callback.inputProcRefCon)
            var flags = AudioUnitRenderActionFlags(rawValue: 0)
            var timestamp = AudioTimeStamp()
            XCTAssertEqual(callback.inputProc?(context, &flags, &timestamp, 1, 64, nil), noErr)
            service.stop()

            // Stop alone is insufficient: initialized VPIO still owns the
            // system's voice-processing/output resources between presses.
            XCTAssertEqual(operations.uninitializeCount, cycle)
            XCTAssertEqual(operations.disposeCount, cycle)
            XCTAssertEqual(service.lastDiagnostics?.cleanupComplete, true)
            XCTAssertEqual(service.lastDiagnostics?.loss, AudioCaptureLoss())
            XCTAssertEqual(operations.addedListeners.count, operations.removedListeners.count)
            XCTAssertEqual(
                operations.events.filter { ["initialize", "start", "stop", "uninitialize", "dispose"].contains($0) },
                Array(repeating: ["initialize", "start", "stop", "uninitialize", "dispose"], count: cycle).flatMap { $0 }
            )
            var iterator = stream.makeAsyncIterator()
            let buffer = await iterator.next()
            XCTAssertEqual(buffer?.frameLength, 64)
            XCTAssertEqual(buffer?.floatChannelData?[0][0], 0.25)
            let end = await iterator.next()
            XCTAssertNil(end, "Each press must finish its own PCM stream")
            service.stop()
            XCTAssertEqual(operations.disposeCount, cycle, "Repeated stop must be idempotent")
        }
        XCTAssertEqual(operations.createdSubtypes, Array(repeating: UInt32(kAudioUnitSubType_VoiceProcessingIO), count: 2))
        XCTAssertEqual(operations.events.filter { $0 == "initialize" }.count, 2)
        XCTAssertEqual(operations.events.filter { $0 == "start" }.count, 2)
        XCTAssertEqual(operations.stopCount, 2)
        XCTAssertEqual(operations.renderCount, 2)
    }

    func testLossDiagnosticsSurviveMetadataUpdates() throws {
        let operations = RecordingNativeOperations()
        let service = AudioCaptureService(
            backendFactory: NativeAudioCaptureBackendFactory(
                operations: operations, devices: TestAudioDeviceProvider(outputDevice: 202)
            ), inputDeviceOverride: 101
        )
        _ = try service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))
        service.stop()
        let diagnostics = try XCTUnwrap(service.lastDiagnostics)
        let loss = AudioCaptureLoss(ringDrops: 1, oversizedSlices: 2, streamDrops: 3, allocationFailures: 4)
        let updated = diagnostics.with(loss: loss).with(cleanupComplete: false)
        XCTAssertEqual(updated.loss, loss)
        XCTAssertEqual(
            updated.withEffectiveFormats(
                inputClientFormat: try XCTUnwrap(diagnostics.inputClientFormat),
                outputClientFormat: diagnostics.outputClientFormat,
                maximumFramesPerSlice: 256
            ).loss, loss)
    }

    func testNextPTTSessionUsesChangedDefaultOutput() throws {
        let operations = RecordingNativeOperations()
        let devices = TestAudioDeviceProvider(outputDevice: 202)
        let service = AudioCaptureService(
            backendFactory: NativeAudioCaptureBackendFactory(operations: operations, devices: devices),
            inputDeviceOverride: 101
        )

        _ = try service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))
        service.stop()
        devices.outputDevice = 303
        _ = try service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))
        service.stop()

        XCTAssertEqual(
            operations.createdSubtypes,
            [UInt32(kAudioUnitSubType_VoiceProcessingIO), UInt32(kAudioUnitSubType_VoiceProcessingIO)]
        )
        XCTAssertEqual(operations.events.filter { $0 == "initialize" }.count, 2)
        XCTAssertEqual(operations.events.filter { $0 == "start" }.count, 2)
    }

    func testRouteCleanupReleasesLifecycleControlLockBeforeDuplicateCleanupWaits() throws {
        let operations = RecordingNativeOperations()
        let nativeLifecycle = NativeAudioUnitLifecycle(handle: operations.handle, operations: operations)
        let blockingLifecycle = BlockingStopLifecycle()
        let (_, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let session = AudioCaptureSession(
            lifecycle: blockingLifecycle,
            format: nil,
            continuation: continuation,
            levelHandler: nil,
            usesBluetoothInput: false
        )
        XCTAssertEqual(nativeLifecycle.installCaptureCallback(for: session), noErr)

        let firstCleanupFinished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            session.cleanup()
            firstCleanupFinished.signal()
        }
        XCTAssertEqual(blockingLifecycle.stopEntered.wait(timeout: .now() + 2), .success)

        let duplicateStarted = DispatchSemaphore(value: 0)
        let duplicateFinished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            duplicateStarted.signal()
            nativeLifecycle.requestCurrentCaptureCleanup()
            duplicateFinished.signal()
        }
        XCTAssertEqual(duplicateStarted.wait(timeout: .now() + 2), .success)

        let controlProbe = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            _ = nativeLifecycle.withControlLock { controlProbe.signal() }
        }
        let controlResult = controlProbe.wait(timeout: .now() + 1)
        XCTAssertEqual(
            controlResult,
            .success,
            "Route cleanup must release lifecycle control before waiting for an existing session cleanup"
        )

        blockingLifecycle.allowStop.signal()
        XCTAssertEqual(firstCleanupFinished.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(duplicateFinished.wait(timeout: .now() + 2), .success)
    }

    func testStopReadbackFailureRequiresTerminalCleanupInsteadOfReuse() {
        let operations = RecordingNativeOperations()
        let lifecycle = NativeAudioUnitLifecycle(handle: operations.handle, operations: operations)

        XCTAssertEqual(lifecycle.initializeUnit(), noErr)
        XCTAssertEqual(lifecycle.startIO(), noErr)
        operations.isRunningReadStatus = -10879
        lifecycle.cleanup()

        XCTAssertEqual(lifecycle.cleanupStatus.stop, -10879)
        XCTAssertEqual(operations.uninitializeCount, 1)
        XCTAssertEqual(operations.disposeCount, 1)
    }

    func testStoppedInitializedLifecycleRestartsWithoutReinitializing() {
        let operations = RecordingNativeOperations()
        let lifecycle = NativeAudioUnitLifecycle(handle: operations.handle, operations: operations)

        XCTAssertEqual(lifecycle.initializeUnit(), noErr)
        XCTAssertEqual(lifecycle.startIO(), noErr)
        lifecycle.stop()
        XCTAssertEqual(lifecycle.startIO(), noErr)

        XCTAssertEqual(operations.events, ["initialize", "start", "stop", "start"])
        XCTAssertEqual(operations.uninitializeCount, 0)
        XCTAssertEqual(operations.disposeCount, 0)
    }
    func testServiceAllocatesNegotiatedCapacityBeforeBindingAndRendering() async throws {
        let operations = RecordingNativeOperations()
        operations.onInitialize = { [weak operations] in
            operations?.maximumFramesPerSlice = 1200
            XCTAssertNil(operations?.captureCallback, "Initialization must not see an unbound capture session")
        }
        let service = AudioCaptureService(
            backendFactory: NativeAudioCaptureBackendFactory(
                operations: operations, devices: TestAudioDeviceProvider(outputDevice: 202)
            ),
            inputDeviceOverride: 101
        )
        defer { service.stop() }
        let stream = try service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))
        XCTAssertEqual(service.lastDiagnostics?.maximumFramesPerSlice, 1200)
        XCTAssertEqual(operations.events.filter { $0 == "initialize" }.count, 1)
        let callback = try XCTUnwrap(operations.captureCallback)
        let context = try XCTUnwrap(callback.inputProcRefCon)
        var flags = AudioUnitRenderActionFlags(rawValue: 0)
        var timestamp = AudioTimeStamp()
        XCTAssertEqual(
            callback.inputProc?(
                context, &flags, &timestamp, 1, 1200, nil
            ), noErr)
        service.stop()
        var iterator = stream.makeAsyncIterator()
        let buffer = await iterator.next()
        XCTAssertEqual(buffer?.frameLength, 1200)
        XCTAssertEqual(operations.renderCount, 1)
        XCTAssertEqual(service.lastDiagnostics?.cleanupComplete, true)
    }

    func testPreparationFailureCleansUnboundUnitWithoutStartingOrFallback() {
        for failure in ["zero", "read", "initialize"] {
            let operations = RecordingNativeOperations()
            operations.onInitialize = { [weak operations] in
                switch failure {
                case "zero": operations?.maximumFramesPerSlice = 0
                case "read": operations?.getStatus = -10879
                default: operations?.initializeStatus = -10879
                }
            }
            let service = AudioCaptureService(
                backendFactory: NativeAudioCaptureBackendFactory(
                    operations: operations, devices: TestAudioDeviceProvider(outputDevice: 202)
                ), inputDeviceOverride: 101
            )
            XCTAssertThrowsError(try service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true)))
            XCTAssertNil(operations.captureCallback, failure)
            XCTAssertFalse(operations.events.contains("start"), failure)
            XCTAssertEqual(operations.disposeCount, 1, failure)
            XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_VoiceProcessingIO)], failure)
            service.stop()
            XCTAssertEqual(operations.disposeCount, 1, failure)
        }
    }

    func testNegotiatedCapacityGrowthAtStartStillCleansSafely() {
        let operations = RecordingNativeOperations()
        operations.onInitialize = { [weak operations] in operations?.maximumFramesPerSlice = 1200 }
        operations.onStart = { [weak operations] in operations?.maximumFramesPerSlice = 2400 }
        let service = AudioCaptureService(
            backendFactory: NativeAudioCaptureBackendFactory(
                operations: operations, devices: TestAudioDeviceProvider(outputDevice: 202)
            ), inputDeviceOverride: 101
        )
        XCTAssertThrowsError(try service.start(configuration: AudioCaptureConfiguration(duckOtherAudio: true))) { error in
            XCTAssertTrue(String(describing: error).contains("effective 2400, allocated 1200"))
        }
        XCTAssertEqual(operations.disposeCount, 1)
        XCTAssertEqual(operations.stopCount, 1)
        XCTAssertEqual(operations.renderCount, 0)
    }

    func testDisabledConfigurationSelectsHALWithoutVoiceProcessingSetup() throws {
        let operations = RecordingNativeOperations()
        let devices = TestAudioDeviceProvider(outputDevice: 202)
        let factory = NativeAudioCaptureBackendFactory(operations: operations, devices: devices)

        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: false),
            inputDevice: 101
        )

        XCTAssertEqual(backend.kind, .hal)
        XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_HALOutput)])
        XCTAssertFalse(operations.setCalls.contains { $0.property == kAUVoiceIOProperty_OtherAudioDuckingConfiguration })
        XCTAssertFalse(operations.setCalls.contains { $0.property == kAUVoiceIOProperty_VoiceProcessingEnableAGC })
        XCTAssertFalse(operations.setCalls.contains { $0.property == kAudioUnitProperty_SetRenderCallback })
        XCTAssertTrue(operations.addedListeners.isEmpty)

        backend.cleanup()
        XCTAssertEqual(operations.stopCount, 1)
        XCTAssertEqual(operations.uninitializeCount, 1)
        XCTAssertEqual(operations.disposeCount, 1)
    }

    /// The stream ends, so the engine still delivers what was said before the change.
    func testMicrophoneCaptureEndsWhenItsDeviceDisappearsOrChangesRate() async throws {
        for unplugged in [true, false] {
            let operations = RecordingNativeOperations()
            let devices = TestAudioDeviceProvider(outputDevice: 202)
            let service = AudioCaptureService(
                backendFactory: NativeAudioCaptureBackendFactory(operations: operations, devices: devices),
                inputDeviceOverride: 101
            )
            let stream = try service.start(configuration: AudioCaptureConfiguration())
            XCTAssertEqual(Set(operations.addedListeners.map(\.objectID)), [101])

            func notify() throws {
                let call = try XCTUnwrap(operations.addedListeners.first)
                var address = call.address
                call.queue.sync { call.listener(1, &address) }
            }
            try notify()
            XCTAssertEqual(operations.stopCount, 0, "A harmless notification must not end the dictation")

            if unplugged {
                devices.aliveOverrides[101] = false
            } else {
                operations.inputHardware.mSampleRate = 16_000
            }
            try notify()
            for await _ in stream {}
            XCTAssertEqual(operations.stopCount, 1)
            service.stop()
            XCTAssertEqual(operations.addedListeners.count, operations.removedListeners.count)
        }
    }

    func testMicrophoneCaptureStartsEvenIfItsDeviceCannotBeWatched() throws {
        let operations = RecordingNativeOperations()
        operations.addListenerStatus = -10879
        let service = AudioCaptureService(
            backendFactory: NativeAudioCaptureBackendFactory(
                operations: operations, devices: TestAudioDeviceProvider(outputDevice: 202)
            ),
            inputDeviceOverride: 101
        )
        XCTAssertNoThrow(try service.start(configuration: AudioCaptureConfiguration()))
        service.stop()
    }

    func testHALStartRejectsInputRouteReadbackMismatchWithoutSubstitution() throws {
        let operations = RecordingNativeOperations()
        operations.readbackOverrides[0] = 999
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: false),
            inputDevice: 101
        )

        XCTAssertThrowsError(try backend.start()) { error in
            guard case let AudioCaptureError.microphoneUnavailable(reason) = error else {
                return XCTFail("Expected microphone failure, got \(error)")
            }
            XCTAssertTrue(reason.contains("microphone route"))
        }
        backend.cleanup()

        XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_HALOutput)])
        XCTAssertEqual(operations.stopCount, 1)
        XCTAssertEqual(operations.uninitializeCount, 1)
        XCTAssertEqual(operations.disposeCount, 1)
    }

    func testEnabledConfigurationBuildsFullDuplexVPIOWithFixedDuckingAndSeparateFormats() throws {
        let operations = RecordingNativeOperations(
            inputHardware: makeFormat(sampleRate: 48_000, channels: 2),
            outputHardware: makeFormat(sampleRate: 44_100, channels: 2)
        )
        let devices = TestAudioDeviceProvider(outputDevice: 202)
        let factory = NativeAudioCaptureBackendFactory(operations: operations, devices: devices)

        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )

        XCTAssertEqual(backend.kind, .voiceProcessingIO)
        XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_VoiceProcessingIO)])
        XCTAssertEqual(operations.currentDeviceWrites[1], 101)
        XCTAssertEqual(operations.currentDeviceWrites[0], 202)
        XCTAssertEqual(devices.defaultOutputReadCount, 1)
        XCTAssertEqual(devices.defaultWriteCount, 0)

        let ducking = try XCTUnwrap(
            operations.setCalls.first { $0.property == kAUVoiceIOProperty_OtherAudioDuckingConfiguration }
        )
        XCTAssertEqual(ducking.scope, kAudioUnitScope_Global)
        XCTAssertEqual(ducking.element, 0)
        XCTAssertEqual(ducking.size, UInt32(MemoryLayout<AUVoiceIOOtherAudioDuckingConfiguration>.size))
        let configuration = ducking.bytes.withUnsafeBytes {
            $0.load(as: AUVoiceIOOtherAudioDuckingConfiguration.self)
        }
        XCTAssertEqual(withUnsafeBytes(of: configuration) { $0[0] }, 0)
        XCTAssertEqual(configuration.mDuckingLevel, .mid)

        let agc = try XCTUnwrap(
            operations.setCalls.first { $0.property == kAUVoiceIOProperty_VoiceProcessingEnableAGC }
        )
        XCTAssertEqual(agc.bytes.withUnsafeBytes { $0.load(as: UInt32.self) }, 0)

        let inputClient = try XCTUnwrap(
            operations.formatWrites.first {
                $0.scope == kAudioUnitScope_Output && $0.element == 1
            }
        )
        XCTAssertEqual(inputClient.format.mSampleRate, 48_000)
        XCTAssertEqual(inputClient.format.mChannelsPerFrame, 1)
        XCTAssertTrue(inputClient.format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0)
        XCTAssertTrue(inputClient.format.mFormatFlags & kAudioFormatFlagIsFloat != 0)

        let outputClient = try XCTUnwrap(
            operations.formatWrites.first {
                $0.scope == kAudioUnitScope_Input && $0.element == 0
            }
        )
        XCTAssertEqual(outputClient.format.mSampleRate, 44_100)
        XCTAssertEqual(outputClient.format.mChannelsPerFrame, 2)
        XCTAssertTrue(
            operations.setCalls.contains {
                $0.property == kAudioUnitProperty_SetRenderCallback
                    && $0.scope == kAudioUnitScope_Input
                    && $0.element == 0
            }
        )
        let bypass = try XCTUnwrap(
            operations.setCalls.first { $0.property == kAUVoiceIOProperty_BypassVoiceProcessing }
        )
        XCTAssertEqual(bypass.bytes.withUnsafeBytes { $0.load(as: UInt32.self) }, 0)
        XCTAssertFalse(operations.setCalls.contains { $0.property == kAUVoiceIOProperty_MuteOutput })

        try backend.start()
        XCTAssertEqual(backend.diagnostics.effectiveBackend, .voiceProcessingIO)
        XCTAssertEqual(backend.diagnostics.inputClientFormat?.channelsPerFrame, 1)
        XCTAssertEqual(backend.diagnostics.outputClientFormat?.sampleRate, 44_100)
        XCTAssertEqual(backend.diagnostics.maximumFramesPerSlice, 512)

        backend.cleanup()
    }

    func testVPIORouteReadbackMismatchFailsWithoutHALFallbackAndCleansUpOnce() {
        let operations = RecordingNativeOperations()
        operations.readbackOverrides[1] = 999
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )

        XCTAssertThrowsError(
            try factory.makeBackend(
                configuration: AudioCaptureConfiguration(duckOtherAudio: true),
                inputDevice: 101
            )
        ) { error in
            guard case let AudioCaptureError.nativeDuckingUnavailable(reason) = error else {
                return XCTFail("Expected native ducking failure, got \(error)")
            }
            XCTAssertTrue(reason.contains("mismatched"))
        }

        XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_VoiceProcessingIO)])
        XCTAssertEqual(operations.stopCount, 1)
        XCTAssertEqual(operations.uninitializeCount, 1)
        XCTAssertEqual(operations.disposeCount, 1)
    }

    func testVPIODeviceBindingFailureIsExplicitAndDoesNotFallBackToHAL() {
        let operations = RecordingNativeOperations()
        operations.setStatus = -10879
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )

        XCTAssertThrowsError(
            try factory.makeBackend(
                configuration: AudioCaptureConfiguration(duckOtherAudio: true),
                inputDevice: 101
            )
        ) { error in
            guard case AudioCaptureError.nativeDuckingUnavailable = error else {
                return XCTFail("Expected native ducking failure, got \(error)")
            }
        }

        XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_VoiceProcessingIO)])
        XCTAssertEqual(operations.stopCount, 1)
        XCTAssertEqual(operations.uninitializeCount, 1)
        XCTAssertEqual(operations.disposeCount, 1)
    }

    func testVPIOUnknownInputIDFailsWithoutSubstitution() {
        let operations = RecordingNativeOperations()
        let devices = TestAudioDeviceProvider(outputDevice: 202)
        let factory = NativeAudioCaptureBackendFactory(operations: operations, devices: devices)

        XCTAssertThrowsError(
            try factory.makeBackend(
                configuration: AudioCaptureConfiguration(duckOtherAudio: true),
                inputDevice: AudioDeviceID(kAudioObjectUnknown)
            )
        ) { error in
            guard case let AudioCaptureError.nativeDuckingUnavailable(reason) = error else {
                return XCTFail("Expected native ducking failure, got \(error)")
            }
            XCTAssertTrue(reason.contains("input device"))
        }

        XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_VoiceProcessingIO)])
        XCTAssertTrue(operations.currentDeviceWrites.isEmpty)
        XCTAssertEqual(devices.defaultOutputReadCount, 0)
    }

    func testRouteListenerAddFailureUnwindsAlreadyRegisteredBlocksBeforeDispose() throws {
        let operations = RecordingNativeOperations()
        operations.failRouteListenerAddAfter = 2
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )
        let (_, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let session = AudioCaptureSession(
            lifecycle: backend.lifecycle,
            format: backend.captureFormat,
            continuation: continuation,
            levelHandler: nil,
            usesBluetoothInput: backend.usesBluetoothInput,
            ring: AudioChunkRing(
                maxFrames: Int(backend.maximumFramesPerSlice),
                channelCount: backend.captureChannelCount
            )
        )

        XCTAssertThrowsError(try backend.installCallbacks(for: session))
        backend.cleanup()

        XCTAssertEqual(operations.addedListeners.count, 2)
        XCTAssertEqual(operations.removedListeners.count, 2)
        let firstDispose = try XCTUnwrap(operations.events.firstIndex(of: "dispose"))
        let lastRemoval = try XCTUnwrap(operations.events.lastIndex(of: "removeListener"))
        XCTAssertLessThan(lastRemoval, firstDispose)
        XCTAssertEqual(backend.lifecycle.cleanupStatus, .successful)
    }

    func testVPIOInitializationFailureUsesSessionCleanupExactlyOnceAndRemovesListenersBeforeDispose() throws {
        let operations = RecordingNativeOperations()
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )
        operations.initializeStatus = -10879

        let (_, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let session = AudioCaptureSession(
            lifecycle: backend.lifecycle,
            format: backend.captureFormat,
            continuation: continuation,
            levelHandler: nil,
            usesBluetoothInput: backend.usesBluetoothInput,
            ring: AudioChunkRing(
                maxFrames: Int(backend.maximumFramesPerSlice),
                channelCount: backend.captureChannelCount
            )
        )
        try backend.installCallbacks(for: session)

        XCTAssertThrowsError(try backend.start())
        session.cleanup()
        session.cleanup()

        XCTAssertEqual(operations.stopCount, 1)
        XCTAssertEqual(operations.uninitializeCount, 1)
        XCTAssertEqual(operations.disposeCount, 1)
        XCTAssertEqual(operations.addedListeners.count, operations.removedListeners.count)
        let firstDispose = try XCTUnwrap(operations.events.firstIndex(of: "dispose"))
        let lastRemoval = try XCTUnwrap(operations.events.lastIndex(of: "removeListener"))
        XCTAssertLessThan(lastRemoval, firstDispose)
    }

    func testVPIOStartFailureUsesSessionCleanupExactlyOnce() throws {
        let operations = RecordingNativeOperations()
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )
        operations.startStatus = -10879

        let (_, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let session = AudioCaptureSession(
            lifecycle: backend.lifecycle,
            format: backend.captureFormat,
            continuation: continuation,
            levelHandler: nil,
            usesBluetoothInput: backend.usesBluetoothInput,
            ring: AudioChunkRing(
                maxFrames: Int(backend.maximumFramesPerSlice),
                channelCount: backend.captureChannelCount
            )
        )
        try backend.installCallbacks(for: session)

        XCTAssertThrowsError(try backend.start())
        session.cleanup()

        XCTAssertEqual(operations.stopCount, 1)
        XCTAssertEqual(operations.uninitializeCount, 1)
        XCTAssertEqual(operations.disposeCount, 1)
    }

    func testVPIORejectsBypassReadbackWithoutFallingBackToHAL() {
        let operations = RecordingNativeOperations()
        operations.bypassReadbackOverride = 1
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )

        XCTAssertThrowsError(
            try factory.makeBackend(
                configuration: AudioCaptureConfiguration(duckOtherAudio: true),
                inputDevice: 101
            )
        ) { error in
            guard case let AudioCaptureError.nativeDuckingUnavailable(reason) = error else {
                return XCTFail("Expected native ducking failure, got \(error)")
            }
            XCTAssertTrue(reason.contains("bypass"))
        }
        XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_VoiceProcessingIO)])
    }

    func testVPIORejectsEffectiveClientFormatCoercion() throws {
        let operations = RecordingNativeOperations()
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )
        operations.coerceClientFormatsOnReadback = true

        XCTAssertThrowsError(try backend.start()) { error in
            guard case let AudioCaptureError.nativeDuckingUnavailable(reason) = error else {
                return XCTFail("Expected native ducking failure, got \(error)")
            }
            XCTAssertTrue(reason.contains("coerced"))
        }
        backend.cleanup()
        XCTAssertEqual(backend.lifecycle.cleanupStatus, .successful)
    }

    func testVPIORejectsEffectiveMaximumFrameCapacityGrowth() throws {
        let operations = RecordingNativeOperations()
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )
        operations.maximumFramesPerSlice = 1024

        XCTAssertThrowsError(try backend.start()) { error in
            guard case let AudioCaptureError.nativeDuckingUnavailable(reason) = error else {
                return XCTFail("Expected native ducking failure, got \(error)")
            }
            XCTAssertTrue(reason.contains("maximum frame capacity"))
        }
        backend.cleanup()
        XCTAssertEqual(backend.lifecycle.cleanupStatus, .successful)
    }

    func testVPIOStartOutputReadbackMismatchCleansUpWithoutHALFallback() throws {
        let operations = RecordingNativeOperations()
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )
        operations.readbackOverrides[0] = 999

        XCTAssertThrowsError(try backend.start()) { error in
            guard case let AudioCaptureError.nativeDuckingUnavailable(reason) = error else {
                return XCTFail("Expected native ducking failure, got \(error)")
            }
            XCTAssertTrue(reason.contains("output route"))
        }
        backend.cleanup()

        XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_VoiceProcessingIO)])
        XCTAssertEqual(operations.stopCount, 1)
        XCTAssertEqual(operations.uninitializeCount, 1)
        XCTAssertEqual(operations.disposeCount, 1)
    }

    func testFailedRouteListenerRemovalRetainsStableBlocksForBoundedRetry() throws {
        let operations = RecordingNativeOperations()
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )
        let (_, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let session = AudioCaptureSession(
            lifecycle: backend.lifecycle,
            format: backend.captureFormat,
            continuation: continuation,
            levelHandler: nil,
            usesBluetoothInput: backend.usesBluetoothInput,
            ring: AudioChunkRing(
                maxFrames: Int(backend.maximumFramesPerSlice),
                channelCount: backend.captureChannelCount
            )
        )
        try backend.installCallbacks(for: session)
        let added = operations.addedListeners
        XCTAssertFalse(added.isEmpty)

        operations.removeListenerStatus = -10879
        backend.cleanup()
        XCTAssertEqual(backend.lifecycle.cleanupStatus.failedListenerRemovals, added.count)
        XCTAssertFalse(backend.lifecycle.cleanupStatus.isComplete)

        operations.removeListenerStatus = noErr
        NativeAudioUnitFailureQuarantine.retryAllForTesting()

        XCTAssertEqual(backend.lifecycle.cleanupStatus, .successful)
        let retried = Array(operations.removedListeners.dropFirst(added.count))
        XCTAssertEqual(retried.map(\.listenerIdentity), added.map(\.listenerIdentity))
        XCTAssertTrue(retried.allSatisfy { $0.queue === added[0].queue })
    }

    func testFailedDisposeStatusIsObservableAndRetriedFromQuarantine() throws {
        let operations = RecordingNativeOperations()
        operations.disposeStatus = -10879
        let backend = try NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        ).makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: false),
            inputDevice: 101
        )

        backend.cleanup()
        XCTAssertEqual(backend.lifecycle.cleanupStatus.dispose, -10879)
        XCTAssertFalse(backend.lifecycle.cleanupStatus.isComplete)
        XCTAssertEqual(operations.disposeCount, 1)

        operations.disposeStatus = noErr
        NativeAudioUnitFailureQuarantine.retryAllForTesting()

        XCTAssertEqual(backend.lifecycle.cleanupStatus, .successful)
        XCTAssertEqual(operations.disposeCount, 2)
    }

    func testRepeatedCaptureWaitsForNativeTeardownAndRetriesStop() throws {
        let operations = RecordingNativeOperations()
        operations.stopStatus = -10879
        operations.uninitializeStatus = -10879
        operations.disposeStatus = -10879
        let backend = try NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        ).makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )

        backend.cleanup()
        XCTAssertEqual(backend.lifecycle.cleanupStatus.stop, -10879)
        XCTAssertEqual(backend.lifecycle.cleanupStatus.uninitialize, -10879)
        XCTAssertEqual(backend.lifecycle.cleanupStatus.dispose, -10879)

        let nextOperations = RecordingNativeOperations()
        let nextFactory = NativeAudioCaptureBackendFactory(
            operations: nextOperations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        do {
            let overlappingBackend = try nextFactory.makeBackend(
                configuration: AudioCaptureConfiguration(duckOtherAudio: true),
                inputDevice: 101
            )
            overlappingBackend.cleanup()
            XCTFail("A new VPIO capture must wait for the previous unit's teardown")
        } catch let error as AudioCaptureError {
            guard case let .nativeDuckingUnavailable(reason) = error else {
                return XCTFail("Expected native teardown to block ducking capture, got \(error)")
            }
            XCTAssertTrue(reason.contains("cleanup"))
        }
        XCTAssertTrue(nextOperations.createdSubtypes.isEmpty)
        XCTAssertEqual(operations.stopCount, 2, "Quarantine retry should retry the failed stop before uninitializing")

        operations.stopStatus = noErr
        NativeAudioUnitFailureQuarantine.retryAllForTesting()
        XCTAssertEqual(operations.stopCount, 3, "A later cleanup retry should stop the unit before retrying uninitialize")

        operations.uninitializeStatus = noErr
        operations.disposeStatus = noErr
        NativeAudioUnitFailureQuarantine.retryAllForTesting()
        XCTAssertEqual(backend.lifecycle.cleanupStatus, .successful)

        let recoveredBackend = try nextFactory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )
        XCTAssertEqual(nextOperations.createdSubtypes, [UInt32(kAudioUnitSubType_VoiceProcessingIO)])
        recoveredBackend.cleanup()
    }

    func testLaterAdmissionRecoversAfterMoreThanThreeTransientTeardownFailures() throws {
        let operations = RecordingNativeOperations()
        operations.stopStatus = -10879
        operations.uninitializeStatus = -10879
        operations.disposeStatus = -10879
        let backend = try NativeAudioCaptureBackendFactory(
            operations: operations, devices: TestAudioDeviceProvider(outputDevice: 202)
        ).makeBackend(configuration: AudioCaptureConfiguration(duckOtherAudio: true), inputDevice: 101)
        defer {
            // Direct cleanup remains available even on the old exhausted-budget
            // implementation, keeping the failing regression isolated.
            operations.stopStatus = noErr
            operations.uninitializeStatus = noErr
            operations.disposeStatus = noErr
            backend.cleanup()
            NativeAudioUnitFailureQuarantine.retryAllForTesting()
        }
        backend.cleanup()
        let nextOperations = RecordingNativeOperations()
        let nextFactory = NativeAudioCaptureBackendFactory(
            operations: nextOperations, devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        for _ in 0..<5 {
            let before = operations.disposeCount
            XCTAssertThrowsError(
                try nextFactory.makeBackend(
                    configuration: AudioCaptureConfiguration(duckOtherAudio: true), inputDevice: 101
                ))
            XCTAssertLessThanOrEqual(operations.disposeCount - before, 1, "One admission has bounded retry work")
            XCTAssertTrue(nextOperations.createdSubtypes.isEmpty, "No new unit before teardown succeeds")
        }
        operations.stopStatus = noErr
        operations.uninitializeStatus = noErr
        operations.disposeStatus = noErr
        do {
            let recovered = try nextFactory.makeBackend(
                configuration: AudioCaptureConfiguration(duckOtherAudio: true), inputDevice: 101
            )
            recovered.cleanup()
            XCTAssertEqual(backend.lifecycle.cleanupStatus, .successful)
        } catch {
            XCTFail("A later admission must recover after temporary failures stop: \(error)")
        }
    }

    func testQuarantinePruningAllowsConcurrentRetentionWhileLifecycleInspectionWaits() {
        let quarantine = NativeAudioUnitFailureQuarantine()
        let operations = RecordingNativeOperations()
        let lifecycle = NativeAudioUnitLifecycle(handle: operations.handle, operations: operations)
        quarantine.retain(lifecycle)
        let lifecycleHeld = DispatchSemaphore(value: 0)
        let releaseLifecycle = DispatchSemaphore(value: 0)
        let holderFinished = DispatchSemaphore(value: 0)
        let inspecting = DispatchSemaphore(value: 0)
        let pruneFinished = DispatchSemaphore(value: 0)
        let retained = DispatchSemaphore(value: 0)
        defer { releaseLifecycle.signal() }
        DispatchQueue.global().async {
            lifecycle.withControlLock {
                lifecycleHeld.signal()
                _ = releaseLifecycle.wait(timeout: .now() + 5)
            }
            holderFinished.signal()
        }
        XCTAssertEqual(lifecycleHeld.wait(timeout: .now() + 2), .success)
        DispatchQueue.global().async {
            quarantine.pruneReleasedEntries { inspecting.signal() }
            pruneFinished.signal()
        }
        XCTAssertEqual(inspecting.wait(timeout: .now() + 2), .success)

        let newOperations = RecordingNativeOperations()
        newOperations.disposeStatus = -10879
        let newLifecycle = NativeAudioUnitLifecycle(handle: newOperations.handle, operations: newOperations)
        DispatchQueue.global().async {
            quarantine.retain(newLifecycle)
            retained.signal()
        }
        // Baseline can fail this bounded assertion, then release the lifecycle
        // and drain every worker rather than leaving a deadlocked test process.
        let retentionResult = retained.wait(timeout: .now() + 1)
        XCTAssertEqual(
            retentionResult, .success,
            "Quarantine must not hold its lock while waiting on a lifecycle")
        releaseLifecycle.signal()
        XCTAssertEqual(pruneFinished.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(holderFinished.wait(timeout: .now() + 2), .success)
        if retentionResult == .timedOut {
            XCTAssertEqual(retained.wait(timeout: .now() + 2), .success)
        }
        lifecycle.cleanup()
        XCTAssertFalse(quarantine.acquireCaptureSlot(), "New unresolved ownership must not be lost while pruning")
        newOperations.disposeStatus = noErr
        newLifecycle.cleanup()
        quarantine.retryAll()
        NativeAudioUnitFailureQuarantine.retryAllForTesting()
        XCTAssertTrue(quarantine.acquireCaptureSlot())
        quarantine.releaseCaptureSlot()
    }

    func testConcurrentCaptureReservationsStayCapacityBoundedAndReleaseExactlyOnce() {
        let quarantine = NativeAudioUnitFailureQuarantine()
        let results = ReservationResults()
        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            if quarantine.acquireCaptureSlot() { results.record() }
        }
        XCTAssertEqual(results.count, 16, "Concurrent admission must not overbook capacity")
        for _ in 0..<results.count { quarantine.releaseCaptureSlot() }
        XCTAssertTrue(quarantine.acquireCaptureSlot(), "All reservations must be available after release")
        quarantine.releaseCaptureSlot()
    }

    func testDisposedUnitWithFailedListenerRemovalDoesNotBlockNextCapture() throws {
        let operations = RecordingNativeOperations()
        let factory = NativeAudioCaptureBackendFactory(
            operations: operations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        let backend = try factory.makeBackend(
            configuration: AudioCaptureConfiguration(duckOtherAudio: true),
            inputDevice: 101
        )
        let (_, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let session = AudioCaptureSession(
            lifecycle: backend.lifecycle,
            format: backend.captureFormat,
            continuation: continuation,
            levelHandler: nil,
            usesBluetoothInput: backend.usesBluetoothInput,
            ring: AudioChunkRing(
                maxFrames: Int(backend.maximumFramesPerSlice),
                channelCount: backend.captureChannelCount
            )
        )
        try backend.installCallbacks(for: session)
        XCTAssertFalse(operations.addedListeners.isEmpty)

        operations.removeListenerStatus = -10879
        backend.cleanup()
        XCTAssertEqual(backend.lifecycle.cleanupStatus.dispose, noErr)
        XCTAssertGreaterThan(backend.lifecycle.cleanupStatus.failedListenerRemovals, 0)

        defer {
            operations.removeListenerStatus = noErr
            NativeAudioUnitFailureQuarantine.retryAllForTesting()
        }

        let nextOperations = RecordingNativeOperations()
        let nextFactory = NativeAudioCaptureBackendFactory(
            operations: nextOperations,
            devices: TestAudioDeviceProvider(outputDevice: 202)
        )
        do {
            let nextBackend = try nextFactory.makeBackend(
                configuration: AudioCaptureConfiguration(duckOtherAudio: false),
                inputDevice: 101
            )
            XCTAssertEqual(nextBackend.kind, .hal)
            XCTAssertEqual(nextOperations.createdSubtypes, [UInt32(kAudioUnitSubType_HALOutput)])
            nextBackend.cleanup()
        } catch {
            XCTFail("A disposed unit with only a listener-removal failure must not block HAL capture: \(error)")
        }
    }

    private func routeFixture(
        operations: RecordingNativeOperations,
        devices: TestAudioDeviceProvider = TestAudioDeviceProvider(outputDevice: 202)
    ) throws -> (
        backend: AudioCaptureBackend,
        session: AudioCaptureSession,
        stream: AsyncStream<AVAudioPCMBuffer>
    ) {
        let backend = try NativeAudioCaptureBackendFactory(operations: operations, devices: devices)
            .makeBackend(configuration: AudioCaptureConfiguration(duckOtherAudio: true), inputDevice: 101)
        let (stream, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let session = AudioCaptureSession(
            lifecycle: backend.lifecycle,
            format: backend.captureFormat,
            continuation: continuation,
            levelHandler: nil,
            usesBluetoothInput: backend.usesBluetoothInput,
            ring: AudioChunkRing(
                maxFrames: Int(backend.maximumFramesPerSlice),
                channelCount: backend.captureChannelCount
            )
        )
        try backend.installCallbacks(for: session)
        return (backend, session, stream)
    }

    func testRedundantRouteEventBeforeStartPreservesSession() throws {
        let operations = RecordingNativeOperations()
        let fixture = try routeFixture(operations: operations)
        defer { fixture.session.cleanup() }
        operations.fireFirstPropertyListener()
        operations.drainRouteQueue()

        XCTAssertFalse(fixture.session.cleanupRequested)
        XCTAssertEqual(operations.disposeCount, 0)
        XCTAssertNoThrow(try fixture.backend.start())
    }

    func testRedundantEventsDuringInitializeAndStartPreserveCapture() throws {
        let operations = RecordingNativeOperations()
        let fixture = try routeFixture(operations: operations)
        defer { fixture.session.cleanup() }
        operations.onInitialize = { [weak operations] in operations?.fireFirstPropertyListener() }
        operations.onStart = { [weak operations] in operations?.fireFirstPropertyListener() }
        try fixture.backend.start()
        operations.drainRouteQueue()

        XCTAssertFalse(fixture.session.cleanupRequested)
        XCTAssertEqual(operations.disposeCount, 0)
        XCTAssertEqual(fixture.backend.diagnostics.effectiveBackend, .voiceProcessingIO)
    }

    func testRepeatedCompatibleEventsKeepPublishingFrames() async throws {
        let operations = RecordingNativeOperations()
        let devices = TestAudioDeviceProvider(outputDevice: 202)
        let fixture = try routeFixture(operations: operations, devices: devices)
        defer { fixture.session.cleanup() }
        try fixture.backend.start()
        // A different system default alone is compatible if VPIO remains bound
        // to its accepted devices; a smaller slice fits existing ring storage.
        devices.outputDevice = 303
        operations.maximumFramesPerSlice = 256
        operations.firePropertyListenersConcurrently()
        operations.drainRouteQueue()
        XCTAssertFalse(fixture.session.cleanupRequested)
        XCTAssertEqual(operations.disposeCount, 0)
        guard !fixture.session.cleanupRequested else { return }

        var flags = AudioUnitRenderActionFlags(rawValue: 0)
        var timestamp = AudioTimeStamp()
        XCTAssertTrue(fixture.session.enterCallback())
        XCTAssertEqual(
            fixture.session.render(
                actionFlags: &flags, timeStamp: &timestamp, busNumber: 1, frames: 16
            ), noErr)
        fixture.session.leaveCallback()
        fixture.session.publishAvailableChunksForTesting()
        var iterator = fixture.stream.makeAsyncIterator()
        let buffer = await iterator.next()
        XCTAssertEqual(buffer?.frameLength, 16)
        XCTAssertEqual(operations.renderCount, 1)
    }

    func testIncompatibleRouteEventsCleanOnceAndLateCallbacksDoNotReadDisposedUnit() throws {
        let changes = [
            "input", "output", "inputFormat", "outputFormat", "capacity", "zeroCapacity",
            "deadInput", "deadOutput", "readFailure", "aliveReadFailure"
        ]
        for change in changes {
            let operations = RecordingNativeOperations()
            let devices = TestAudioDeviceProvider(outputDevice: 202)
            let fixture = try routeFixture(operations: operations, devices: devices)
            defer { fixture.session.cleanup() }
            try fixture.backend.start()
            switch change {
            case "input": operations.readbackOverrides[1] = 303
            case "output": operations.readbackOverrides[0] = 303
            case "inputFormat": operations.coercedClientElement = 1
            case "outputFormat": operations.coercedClientElement = 0
            case "capacity": operations.maximumFramesPerSlice = 1024
            case "zeroCapacity": operations.maximumFramesPerSlice = 0
            case "deadInput": devices.aliveOverrides[101] = false
            case "deadOutput": devices.aliveOverrides[202] = false
            case "readFailure": operations.getStatus = -10879
            default: devices.aliveReadFailure = true
            }
            operations.firePropertyListenersConcurrently()
            operations.drainRouteQueue()
            XCTAssertTrue(fixture.session.cleanupRequested, change)
            XCTAssertEqual(operations.stopCount, 1, change)
            XCTAssertEqual(operations.uninitializeCount, 1, change)
            XCTAssertEqual(operations.disposeCount, 1, change)
            XCTAssertEqual(operations.addedListeners.count, operations.removedListeners.count, change)
            let reads = operations.getCount
            operations.firePropertyListenersConcurrently()
            operations.drainRouteQueue()
            XCTAssertEqual(operations.getCount, reads, change)
            XCTAssertEqual(operations.disposeCount, 1, change)
            XCTAssertEqual(operations.createdSubtypes, [UInt32(kAudioUnitSubType_VoiceProcessingIO)], change)
        }
    }

    func testChangedRouteBeforeStartIsStillRejectedByStartupReadback() throws {
        let operations = RecordingNativeOperations()
        let fixture = try routeFixture(operations: operations)
        defer { fixture.session.cleanup() }
        operations.readbackOverrides[1] = 303
        operations.fireFirstPropertyListener()
        operations.drainRouteQueue()
        XCTAssertThrowsError(try fixture.backend.start())
    }

    func testIncompatibleEventDuringStartDoesNotBypassFinalReadback() throws {
        let operations = RecordingNativeOperations()
        let fixture = try routeFixture(operations: operations)
        defer { fixture.session.cleanup() }
        operations.onStart = { [weak operations] in
            operations?.readbackOverrides[0] = 303
            operations?.fireFirstPropertyListener()
        }
        XCTAssertThrowsError(try fixture.backend.start()) { error in
            guard case AudioCaptureError.nativeDuckingUnavailable = error else {
                return XCTFail("Expected explicit native ducking unavailability, got \(error)")
            }
        }
        operations.drainRouteQueue()
        XCTAssertTrue(fixture.session.cleanupRequested)
        XCTAssertEqual(operations.disposeCount, 1)
    }

    func testRouteValidationOutlivesFactoryBackendLocalVariable() throws {
        let operations = RecordingNativeOperations()
        var backend: AudioCaptureBackend? = try NativeAudioCaptureBackendFactory(
            operations: operations, devices: TestAudioDeviceProvider(outputDevice: 202)
        ).makeBackend(configuration: AudioCaptureConfiguration(duckOtherAudio: true), inputDevice: 101)
        let (_, continuation) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let interruptions = OSAllocatedUnfairLock(initialState: 0)
        let session = AudioCaptureSession(
            lifecycle: backend!.lifecycle,
            format: backend!.captureFormat,
            continuation: continuation,
            levelHandler: nil,
            interruptionHandler: { interruptions.withLock { $0 += 1 } },
            usesBluetoothInput: false
        )
        defer { session.cleanup() }
        try backend!.installCallbacks(for: session)
        try backend!.start()
        backend = nil
        operations.fireFirstPropertyListener()
        operations.drainRouteQueue()
        XCTAssertFalse(session.cleanupRequested)
        operations.readbackOverrides[0] = 303
        operations.fireFirstPropertyListener()
        operations.drainRouteQueue()
        XCTAssertTrue(session.cleanupRequested)
        XCTAssertEqual(interruptions.withLock { $0 }, 1, "Losing the device is not a normal stop")

        let quick = BlockingStopLifecycle()
        quick.allowStop.signal()
        let stopped = AudioCaptureSession(
            lifecycle: quick, format: nil, continuation: continuation,
            levelHandler: nil, interruptionHandler: { interruptions.withLock { $0 += 1 } }, usesBluetoothInput: false
        )
        stopped.cleanup()
        stopped.interrupt()
        XCTAssertEqual(interruptions.withLock { $0 }, 1, "The user stopped first")
    }

    func testSilenceRenderCallbackClearsEveryProvidedBufferAndSetsSilenceFlag() throws {
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        let first = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: MemoryLayout<Float>.alignment)
        let second = UnsafeMutableRawPointer.allocate(byteCount: 24, alignment: MemoryLayout<Float>.alignment)
        defer {
            first.deallocate()
            second.deallocate()
            list.unsafeMutablePointer.deallocate()
        }
        first.initializeMemory(as: UInt8.self, repeating: 0xA5, count: 16)
        second.initializeMemory(as: UInt8.self, repeating: 0xA5, count: 24)
        list.count = 2
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 16, mData: first)
        list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 24, mData: second)

        var flags = AudioUnitRenderActionFlags(rawValue: 0)
        var timestamp = AudioTimeStamp()
        let status = silenceRenderCallback(
            refCon: UnsafeMutableRawPointer(bitPattern: 1)!,
            actionFlags: &flags,
            timeStamp: &timestamp,
            busNumber: 0,
            frames: 6,
            data: list.unsafeMutablePointer
        )

        XCTAssertEqual(status, noErr)
        XCTAssertEqual(flags.rawValue & (1 << 4), 1 << 4)
        XCTAssertTrue(
            UnsafeBufferPointer(
                start: first.assumingMemoryBound(to: UInt8.self),
                count: 16
            ).allSatisfy { $0 == 0 })
        XCTAssertTrue(
            UnsafeBufferPointer(
                start: second.assumingMemoryBound(to: UInt8.self),
                count: 24
            ).allSatisfy { $0 == 0 })
    }
}

private func makeFormat(sampleRate: Float64, channels: UInt32) -> AudioStreamBasicDescription {
    AudioStreamBasicDescription(
        mSampleRate: sampleRate,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: channels * UInt32(MemoryLayout<Float32>.size),
        mFramesPerPacket: 1,
        mBytesPerFrame: channels * UInt32(MemoryLayout<Float32>.size),
        mChannelsPerFrame: channels,
        mBitsPerChannel: UInt32(MemoryLayout<Float32>.size * 8),
        mReserved: 0
    )
}

private final class TestAudioDeviceProvider: AudioDeviceProvider, @unchecked Sendable {
    var outputDevice: AudioDeviceID
    var aliveOverrides: [AudioDeviceID: Bool] = [:]
    var aliveReadFailure = false
    private(set) var defaultOutputReadCount = 0
    private(set) var defaultWriteCount = 0

    init(outputDevice: AudioDeviceID) {
        self.outputDevice = outputDevice
    }

    func defaultOutputDeviceID() -> AudioDeviceID? {
        defaultOutputReadCount += 1
        return outputDevice
    }

    func isBluetoothInputDevice(_ device: AudioDeviceID) -> Bool {
        false
    }

    func isDeviceAlive(_ device: AudioDeviceID) -> Bool? {
        aliveReadFailure ? nil : (aliveOverrides[device] ?? true)
    }
}

private final class BlockingStopLifecycle: AudioUnitLifecycle, @unchecked Sendable {
    let unit: AudioUnit? = nil
    let stopEntered = DispatchSemaphore(value: 0)
    let allowStop = DispatchSemaphore(value: 0)

    func stop() {
        stopEntered.signal()
        _ = allowStop.wait(timeout: .now() + 5)
    }

    func uninitialize() {}
    func dispose() {}
}

private final class RecordingNativeOperations: AudioUnitNativeOperations, @unchecked Sendable {
    struct PropertyCall {
        let property: AudioUnitPropertyID
        let scope: AudioUnitScope
        let element: AudioUnitElement
        let size: UInt32
        let bytes: [UInt8]
    }

    struct FormatWrite {
        let scope: AudioUnitScope
        let element: AudioUnitElement
        let format: AudioStreamBasicDescription
    }

    struct ListenerCall: @unchecked Sendable {
        let objectID: AudioObjectID
        let address: AudioObjectPropertyAddress
        let queue: DispatchQueue
        let listener: AudioObjectPropertyListenerBlock

        var listenerIdentity: ObjectIdentifier {
            ObjectIdentifier(listener as AnyObject)
        }
    }

    let handle = NativeAudioUnitHandle(raw: nil)
    var inputHardware: AudioStreamBasicDescription
    let outputHardware: AudioStreamBasicDescription
    private(set) var createdSubtypes: [UInt32] = []
    private(set) var setCalls: [PropertyCall] = []
    private(set) var formatWrites: [FormatWrite] = []
    private(set) var currentDeviceWrites: [AudioUnitElement: AudioDeviceID] = [:]
    var readbackOverrides: [AudioUnitElement: AudioDeviceID] = [:]
    var initializeStatus: OSStatus = noErr
    var startStatus: OSStatus = noErr
    var stopStatus: OSStatus = noErr
    var uninitializeStatus: OSStatus = noErr
    var setStatus: OSStatus = noErr
    var getStatus: OSStatus = noErr
    var isRunningReadStatus: OSStatus = noErr
    var addListenerStatus: OSStatus = noErr
    var failRouteListenerAddAfter: Int?
    private var addListenerCount = 0
    var removeListenerStatus: OSStatus = noErr
    var disposeStatus: OSStatus = noErr
    var maximumFramesPerSlice: UInt32 = 512
    var bypassReadbackOverride: UInt32?
    var coerceClientFormatsOnReadback = false
    var coercedClientElement: AudioUnitElement?
    var onInitialize: (() -> Void)?
    var onStart: (() -> Void)?
    private(set) var captureCallback: AURenderCallbackStruct?
    private(set) var getCount = 0
    private(set) var renderCount = 0
    private(set) var stopCount = 0
    private(set) var uninitializeCount = 0
    private(set) var disposeCount = 0
    private(set) var events: [String] = []
    private(set) var addedListeners: [ListenerCall] = []
    private(set) var removedListeners: [ListenerCall] = []
    private var agcValue: UInt32 = 0
    private var bypassValue: UInt32 = 0
    private var isRunning: UInt32 = 0
    private var formatValues: [FormatKey: AudioStreamBasicDescription] = [:]

    private struct FormatKey: Hashable {
        let scope: AudioUnitScope
        let element: AudioUnitElement
    }

    init(
        inputHardware: AudioStreamBasicDescription = makeFormat(sampleRate: 48_000, channels: 2),
        outputHardware: AudioStreamBasicDescription = makeFormat(sampleRate: 48_000, channels: 2)
    ) {
        self.inputHardware = inputHardware
        self.outputHardware = outputHardware
    }

    func makeUnit(componentSubType: UInt32) throws -> NativeAudioUnitHandle {
        createdSubtypes.append(componentSubType)
        return handle
    }

    func setProperty(
        _ unit: NativeAudioUnitHandle,
        property: AudioUnitPropertyID,
        scope: AudioUnitScope,
        element: AudioUnitElement,
        data: UnsafeMutableRawPointer,
        size: UInt32
    ) -> OSStatus {
        let bytes = Array(
            UnsafeBufferPointer(
                start: data.assumingMemoryBound(to: UInt8.self),
                count: Int(size)
            ))
        setCalls.append(PropertyCall(property: property, scope: scope, element: element, size: size, bytes: bytes))
        if property == kAudioOutputUnitProperty_SetInputCallback {
            captureCallback = data.load(as: AURenderCallbackStruct.self)
        }
        if property == kAudioOutputUnitProperty_CurrentDevice {
            currentDeviceWrites[element] = data.load(as: AudioDeviceID.self)
        }
        if property == kAUVoiceIOProperty_VoiceProcessingEnableAGC {
            agcValue = data.load(as: UInt32.self)
        }
        if property == kAUVoiceIOProperty_BypassVoiceProcessing {
            bypassValue = data.load(as: UInt32.self)
        }
        if property == kAudioUnitProperty_StreamFormat {
            let format = data.load(as: AudioStreamBasicDescription.self)
            formatValues[FormatKey(scope: scope, element: element)] = format
            formatWrites.append(
                FormatWrite(
                    scope: scope,
                    element: element,
                    format: format
                ))
        }
        return setStatus
    }

    func getProperty(
        _ unit: NativeAudioUnitHandle,
        property: AudioUnitPropertyID,
        scope: AudioUnitScope,
        element: AudioUnitElement,
        data: UnsafeMutableRawPointer,
        size: inout UInt32
    ) -> OSStatus {
        getCount += 1
        guard getStatus == noErr else { return getStatus }
        switch property {
        case kAudioOutputUnitProperty_IsRunning:
            guard isRunningReadStatus == noErr else { return isRunningReadStatus }
            data.storeBytes(of: isRunning, as: UInt32.self)
            size = UInt32(MemoryLayout<UInt32>.size)
        case kAudioOutputUnitProperty_CurrentDevice:
            data.storeBytes(
                of: readbackOverrides[element] ?? currentDeviceWrites[element] ?? AudioDeviceID(kAudioObjectUnknown),
                as: AudioDeviceID.self
            )
            size = UInt32(MemoryLayout<AudioDeviceID>.size)
        case kAudioUnitProperty_StreamFormat:
            var format =
                formatValues[FormatKey(scope: scope, element: element)]
                ?? (scope == kAudioUnitScope_Input && element == 1 ? inputHardware : outputHardware)
            if coerceClientFormatsOnReadback || coercedClientElement == element,
                formatValues[FormatKey(scope: scope, element: element)] != nil
            {
                format.mChannelsPerFrame += 1
            }
            data.storeBytes(of: format, as: AudioStreamBasicDescription.self)
            size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        case kAudioUnitProperty_MaximumFramesPerSlice:
            data.storeBytes(of: maximumFramesPerSlice, as: UInt32.self)
            size = UInt32(MemoryLayout<UInt32>.size)
        case kAUVoiceIOProperty_VoiceProcessingEnableAGC:
            data.storeBytes(of: agcValue, as: UInt32.self)
            size = UInt32(MemoryLayout<UInt32>.size)
        case kAUVoiceIOProperty_BypassVoiceProcessing:
            data.storeBytes(of: bypassReadbackOverride ?? bypassValue, as: UInt32.self)
            size = UInt32(MemoryLayout<UInt32>.size)
        default:
            break
        }
        return noErr
    }

    func initialize(_ unit: NativeAudioUnitHandle) -> OSStatus {
        events.append("initialize")
        onInitialize?()
        return initializeStatus
    }

    func start(_ unit: NativeAudioUnitHandle) -> OSStatus {
        events.append("start")
        onStart?()
        if startStatus == noErr { isRunning = 1 }
        return startStatus
    }

    func stop(_ unit: NativeAudioUnitHandle) -> OSStatus {
        stopCount += 1
        events.append("stop")
        if stopStatus == noErr { isRunning = 0 }
        return stopStatus
    }

    func uninitialize(_ unit: NativeAudioUnitHandle) -> OSStatus {
        uninitializeCount += 1
        events.append("uninitialize")
        return uninitializeStatus
    }

    func dispose(_ unit: NativeAudioUnitHandle) -> OSStatus {
        disposeCount += 1
        events.append("dispose")
        return disposeStatus
    }

    func render(
        _ unit: NativeAudioUnitHandle,
        actionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        timeStamp: UnsafePointer<AudioTimeStamp>,
        busNumber: UInt32,
        frames: UInt32,
        data: UnsafeMutablePointer<AudioBufferList>
    ) -> OSStatus {
        renderCount += 1
        let buffers = UnsafeMutableAudioBufferListPointer(data)
        for buffer in buffers {
            guard let samples = buffer.mData else { continue }
            XCTAssertGreaterThanOrEqual(buffer.mDataByteSize, frames * UInt32(MemoryLayout<Float>.stride))
            samples.assumingMemoryBound(to: Float.self).initialize(repeating: 0.25, count: Int(frames))
        }
        return noErr
    }

    func addPropertyListenerBlock(
        objectID: AudioObjectID,
        address: UnsafeMutablePointer<AudioObjectPropertyAddress>,
        queue: DispatchQueue,
        listener: @escaping AudioObjectPropertyListenerBlock
    ) -> OSStatus {
        if let failRouteListenerAddAfter, addListenerCount >= failRouteListenerAddAfter {
            addListenerCount += 1
            return -10879
        }
        addListenerCount += 1
        guard addListenerStatus == noErr else { return addListenerStatus }
        addedListeners.append(
            ListenerCall(
                objectID: objectID,
                address: address.pointee,
                queue: queue,
                listener: listener
            ))
        return noErr
    }

    func removePropertyListenerBlock(
        objectID: AudioObjectID,
        address: UnsafeMutablePointer<AudioObjectPropertyAddress>,
        queue: DispatchQueue,
        listener: @escaping AudioObjectPropertyListenerBlock
    ) -> OSStatus {
        events.append("removeListener")
        removedListeners.append(
            ListenerCall(
                objectID: objectID,
                address: address.pointee,
                queue: queue,
                listener: listener
            ))
        return removeListenerStatus
    }

    // Listener invocation has returned before this barrier, so all work it
    // enqueued on the real route-control queue must finish before assertions.
    func drainRouteQueue() {
        addedListeners.first?.queue.sync {}
    }

    func fireFirstPropertyListener() {
        guard let call = addedListeners.first else { return }
        var address = call.address
        withUnsafePointer(to: &address) { pointer in
            call.listener(1, pointer)
        }
    }

    func firePropertyListenersConcurrently() {
        let calls = addedListeners
        guard !calls.isEmpty else { return }
        DispatchQueue.concurrentPerform(iterations: 32) { index in
            let call = calls[index % calls.count]
            var address = call.address
            withUnsafePointer(to: &address) { pointer in
                call.listener(1, pointer)
            }
        }
    }
}

private final class ReservationResults: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func record() {
        lock.lock()
        value += 1
        lock.unlock()
    }
}
