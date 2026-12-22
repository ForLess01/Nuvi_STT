import AVFoundation
import XCTest
@testable import Nuvi

final class SpeechStreamSessionTests: XCTestCase {
    func testBlockedWhisperDecoderDoesNotBlockEightBufferIntake() async throws {
        let decoder = BlockingSpeechDecoder()
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream(bufferingPolicy: .bufferingOldest(8))
        let output = SpeechStreamSessions.whisper(audio: audio, minimumSamples: 1, cadence: 1,
                                                windowCapacity: 4, maximumSamples: 32) {
            try await decoder.decode($0)
        }
        let consumer = Task { () throws -> [String] in
            var events: [String] = []
            for try await event in output {
                if case .final(let text) = event { events.append(text) }
            }
            return events
        }
        input.yield(makeBuffer(0))
        await fulfillment(of: [decoder.entered], timeout: 3)
        var drops = 0
        for value in 1...20 {
            if case .dropped = input.yield(makeBuffer(Float(value))) { drops += 1 }
            // Model a live producer, not an instantaneous burst that itself
            // legitimately exceeds the upstream queue's capacity.
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        input.finish()
        await decoder.release()
        let finals = try await consumer.value
        let calls = await decoder.calls
        XCTAssertEqual(drops, 0)
        XCTAssertEqual(calls.last, (0...20).map(Float.init))
        XCTAssertTrue(calls.dropLast().allSatisfy { $0.count <= 4 })
        XCTAssertLessThanOrEqual(calls.count, 3, "Only one running and one coalesced partial")
        XCTAssertEqual(finals, ["decoded"])
    }

    func testParakeetCleanupRunsOnceForFinishFailureLimitCancellationAndSuccess() async {
        for failure: CleanupFailure? in [.finish, .limit, .cancelled, nil] {
            var cleanups = 0
            var consumerJoined = false
            let (updates, continuation) = AsyncStream<Int>.makeStream()
            let consumer = Task { for await _ in updates {} }
            do {
                let value = try await SpeechStreamSessions.withCleanup(operation: {
                    if let failure { throw failure }
                    return 7
                }, cleanup: {
                    cleanups += 1
                    continuation.finish()
                    consumer.cancel()
                    await consumer.value
                    consumerJoined = true
                })
                XCTAssertNil(failure)
                XCTAssertEqual(value, 7)
            } catch {
                XCTAssertEqual(error as? CleanupFailure, failure)
            }
            XCTAssertEqual(cleanups, 1, "cleanup must run for \(String(describing: failure))")
            XCTAssertTrue(consumerJoined)
            // Avoid leaving a task in the failing baseline fixture itself.
            continuation.finish()
            consumer.cancel()
            await consumer.value
        }
    }

    func testWhisperLimitRejectsOversizedSessionBeforeFinalDecode() async {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream(bufferingPolicy: .bufferingOldest(8))
        for value in 0...4 { input.yield(makeBuffer(Float(value))) }
        input.finish()
        let output = SpeechStreamSessions.whisper(audio: audio, minimumSamples: 10, cadence: 1,
                                                 windowCapacity: 2, maximumSamples: 4) { _ in
            XCTFail("An oversized session must not reach the final decoder")
            return "unexpected"
        }
        do {
            for try await _ in output { XCTFail("Unexpected transcript") }
            XCTFail("Expected input limit error")
        } catch {
            guard case .underlying(let message) = error as? TranscriptionError else {
                return XCTFail("Expected typed limit error, got \(error)")
            }
            XCTAssertEqual(message, "WhisperKit input exceeded 10 minute limit")
        }
    }

    func testWordsAreReportedWhileTheAudioIsStillArriving() async throws {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let output = SpeechStreamSessions.incremental(
            audio: audio, hypotheses: .latest, minimumSamples: 2, cadence: 1
        ) { "\($0.count) samples" }
        var events = output.makeAsyncIterator()
        input.yield(makeBuffer(1))
        input.yield(makeBuffer(1))
        guard case .partial(let early)? = try await events.next() else { return XCTFail("No early text") }
        XCTAssertEqual(early, "2 samples")
        input.yield(makeBuffer(1))
        input.finish()
        var final = ""
        while let event = try await events.next() { if case .final(let text) = event { final = text } }
        XCTAssertEqual(final, "3 samples", "The final text covers the whole recording")
    }

    func testLongDictationsKeepEachHypothesisShort() async throws {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let sizes = SampleCounts()
        let output = SpeechStreamSessions.incremental(
            audio: audio, hypotheses: .latest, minimumSamples: 2, cadence: 1, segmentSamples: 8
        ) { samples in await sizes.add(samples.count); return "x" }
        let consumer = Task { for try await _ in output {} }
        for _ in 0..<60 { input.yield(makeBuffer(1)); try await Task.sleep(for: .milliseconds(2)) }
        input.finish()
        try await consumer.value
        let counts = await sizes.values
        XCTAssertEqual(counts.last, 60)
        XCTAssertGreaterThan(counts.count, 10)
        XCTAssertLessThan(try XCTUnwrap(counts.dropLast().max()), 30)
    }

    func testARecordingThatReachesTheLimitIsDelivered() async throws {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        for _ in 0..<9 { input.yield(makeBuffer(1)) }
        // The input stays open, as a microphone would.
        var final = ""
        for try await event in SpeechStreamSessions.incremental(
            audio: audio, hypotheses: .none, maximumSamples: 5, decode: { "\($0.count) samples" }
        ) { if case .final(let text) = event { final = text } }
        XCTAssertEqual(final, "5 samples")
    }

    func testAFailedPreviewDoesNotCostTheDictation() async throws {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let output = SpeechStreamSessions.incremental(
            audio: audio, hypotheses: .latest, minimumSamples: 1, cadence: 1
        ) { if $0.count < 3 { throw CleanupFailure.finish }; return "all" }
        for _ in 0..<3 { input.yield(makeBuffer(1)) }
        input.finish()
        var final = ""
        for try await event in output { if case .final(let text) = event { final = text } }
        XCTAssertEqual(final, "all")
    }

    func testLiveOnlyGetsWordsThatNoLongerChange() {
        var settled = SettledWords()
        XCTAssertNil(settled.update(with: "Ola"))
        XCTAssertNil(settled.update(with: "Hola esta"))
        XCTAssertEqual(settled.update(with: "Hola, esta es"), "Hola, esta")
        XCTAssertNil(settled.update(with: "Cola, esta es"), "What was given is not taken back")
        XCTAssertEqual(settled.update(with: "Cola, esta es una"), "Hola, esta es")
    }

    func testSegmentsAreSplitAtAPause() {
        var samples = [Float](repeating: 0.5, count: 100)
        for index in 70..<80 { samples[index] = 0 }
        let end = SpeechStreamSessions.pause(in: samples, keeping: 10, window: 10)
        XCTAssertTrue((70...80).contains(end), "\(end)")
    }

    func testWhisperEmptySessionPreservesNoAudioError() async {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        input.finish()
        do {
            for try await _ in SpeechStreamSessions.whisper(audio: audio, cadence: 1, decode: { _ in
                XCTFail("Empty audio must not reach decoder")
                return ""
            }) {}
            XCTFail("Expected no audio error")
        } catch {
            XCTAssertEqual(error as? NuviError, .noAudioReceived)
        }
    }

    func testCancelledOperationStillJoinsCleanupExactlyOnce() async {
        let started = XCTestExpectation(description: "operation waiting")
        let probe = CleanupProbe()
        let (input, continuation) = AsyncStream<Int>.makeStream()
        let task = Task {
            try await SpeechStreamSessions.withCleanup(operation: {
                started.fulfill()
                for await _ in input {}
                try Task.checkCancellation()
            }, cleanup: {
                await probe.cleaned()
            })
        }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        let count = await probe.count
        XCTAssertEqual(count, 1)
        continuation.finish()
    }

    private func makeBuffer(_ value: Float) -> sending AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                  channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1)!
        buffer.frameLength = 1
        buffer.floatChannelData![0][0] = value
        return buffer
    }
}

private actor BlockingSpeechDecoder {
    nonisolated let entered = XCTestExpectation(description: "decoder started")
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var calls: [[Float]] = []
    func decode(_ samples: [Float]) async throws -> String {
        calls.append(samples)
        if calls.count == 1 {
            await withCheckedContinuation { continuation in
                waiter = continuation
                entered.fulfill()
            }
        }
        return "decoded"
    }
    func release() { waiter?.resume(); waiter = nil }
}

private enum CleanupFailure: Error { case finish, limit, cancelled }

private actor CleanupProbe {
    private(set) var count = 0
    func cleaned() { count += 1 }
}

private actor SampleCounts {
    private(set) var values: [Int] = []
    func add(_ count: Int) { values.append(count) }
}
