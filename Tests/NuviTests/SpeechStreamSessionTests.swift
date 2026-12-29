import AVFoundation
import XCTest
@testable import Nuvi

final class SpeechStreamSessionTests: XCTestCase {
    func testBlockedWhisperDecoderDoesNotBlockEightBufferIntake() async throws {
        let decoder = BlockingSpeechDecoder()
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream(bufferingPolicy: .bufferingOldest(8))
        let output = SpeechStreamSessions.whisper(
            audio: audio, minimumSamples: 1, cadence: 1,
            windowCapacity: 4, maximumSamples: 32
        ) {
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
                let value = try await SpeechStreamSessions.withCleanup(
                    operation: {
                        if let failure { throw failure }
                        return 7
                    },
                    cleanup: {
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

    /// A dictation that is too long is worth more than an error.
    func testWhisperKeepsWhatWasHeardWhenItReachesTheLimit() async throws {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream(bufferingPolicy: .bufferingOldest(8))
        for value in 0...4 { input.yield(makeBuffer(Float(value))) }
        input.finish()
        let output = SpeechStreamSessions.whisper(
            audio: audio, minimumSamples: 10, cadence: 1,
            windowCapacity: 2, maximumSamples: 4
        ) { samples in
            samples.map { "\(Int($0))" }.joined(separator: " ")
        }
        let final = try await finalText(output)
        XCTAssertEqual(final, "0 1 2 3")
    }

    /// A model that hears one word per sample, named after its value.
    private static let wordPerSample: @Sendable ([Float]) async throws -> [HeardWord] = { samples in
        samples.enumerated().map { HeardWord(text: "w\(Int($1))", start: $0, end: $0) }
    }

    private func finalText(_ output: AsyncThrowingStream<TranscriptionEvent, Error>) async throws -> String {
        var final = ""
        for try await event in output { if case .final(let text) = event { final = text } }
        return final
    }

    func testLiveGetsWordsWhileTheAudioIsStillArriving() async throws {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let output = SpeechStreamSessions.incremental(
            audio: audio, reportingPartials: true, minimumSamples: 2, cadence: 1, decode: Self.wordPerSample
        )
        let feeder = Task {
            for value in 1...6 { input.yield(makeBuffer(Float(value))); try await Task.sleep(for: .milliseconds(20)) }
        }
        var events = output.makeAsyncIterator()
        guard case .partial(let early)? = try await events.next() else { return XCTFail("No early text") }
        XCTAssertTrue(early.hasPrefix("w1 w2"), early)
        try await feeder.value
        input.finish()
        var final = ""
        while let event = try await events.next() { if case .final(let text) = event { final = text } }
        XCTAssertEqual(final, "w1 w2 w3 w4 w5 w6")
    }

    func testLongRecordingsKeepEveryWordAndOnlyDecodeShortSegments() async throws {
        for pace in [0, 1] {
            let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
            let sizes = SampleCounts()
            let output = SpeechStreamSessions.incremental(
                audio: audio, reportingPartials: false, minimumSamples: 2, cadence: 1, segmentSamples: 12
            ) { samples in
                await sizes.add(samples.count)
                return try await Self.wordPerSample(samples)
            }
            let feeder = Task { [pace] in
                for value in 1...200 {
                    input.yield(makeBuffer(Float(value)))
                    if pace > 0 { try await Task.sleep(for: .milliseconds(pace)) }
                }
                input.finish()
            }
            let final = try await finalText(output)
            try await feeder.value
            let heard = final.split(separator: " ").compactMap { Int($0.dropFirst()) }
            XCTAssertEqual(Set(heard), Set(1...200), "Nothing is lost")
            let longest = await sizes.values.max()
            XCTAssertLessThanOrEqual(try XCTUnwrap(longest), 12)
        }
    }

    func testAFailedSegmentIsTriedAgain() async throws {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let attempts = SampleCounts()
        let output = SpeechStreamSessions.incremental(audio: audio, reportingPartials: false, minimumSamples: 1) {
            await attempts.add($0.count)
            if await attempts.values.count == 1 { throw CleanupFailure.finish }
            return try await Self.wordPerSample($0)
        }
        for value in 1...3 { input.yield(makeBuffer(Float(value))) }
        input.finish()
        let final = try await finalText(output)
        XCTAssertEqual(final, "w1 w2 w3")
    }

    func testARecordingThatCannotBeTranscribedReportsTheError() async {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        input.yield(makeBuffer(1))
        input.finish()
        let output = SpeechStreamSessions.incremental(audio: audio, reportingPartials: false) { _ in
            throw CleanupFailure.finish
        }
        do {
            _ = try await finalText(output)
            XCTFail("Expected an error")
        } catch {}
    }

    func testASegmentEndsWithASentence() {
        let words = [
            HeardWord(text: "Uno,", start: 10, end: 12), HeardWord(text: "dos.", start: 40, end: 42),
            HeardWord(text: "Tres,", start: 60, end: 62), HeardWord(text: "cuatro", start: 75, end: 76)
        ]
        var transcript = SegmentedTranscript()
        let end = transcript.close(words, in: [Float](repeating: 0, count: 100), keeping: 10)
        XCTAssertTrue((42...60).contains(end), "\(end)")
        XCTAssertEqual(transcript.text(with: []), "Uno, dos.")
        XCTAssertEqual(transcript.text(with: [HeardWord(text: "Tres", start: 1, end: 2)]), "Uno, dos. Tres")
    }

    func testASentenceLongerThanASegmentIsJoinedWithoutACapitalLetter() {
        let words = [
            HeardWord(text: "Uno", start: 10, end: 12), HeardWord(text: "dos,", start: 40, end: 42),
            HeardWord(text: "tres", start: 60, end: 62), HeardWord(text: "cua", start: 95, end: 96)
        ]
        var transcript = SegmentedTranscript()
        _ = transcript.close(words, in: [Float](repeating: 0, count: 100), keeping: 10)
        XCTAssertEqual(
            transcript.text(with: [HeardWord(text: "Tres", start: 1, end: 2), HeardWord(text: "cuatro.", start: 9, end: 10)]),
            "Uno dos, tres cuatro."
        )
    }

    func testSilenceIsLeftBehind() {
        var transcript = SegmentedTranscript()
        XCTAssertEqual(transcript.close([], in: [Float](repeating: 0, count: 100), keeping: 10), 90)
        XCTAssertEqual(transcript.text(with: []), "")
    }

    func testLiveOnlyGetsWordsThatNoLongerChange() {
        var settled = SettledWords()
        XCTAssertNil(settled.update(with: "Ola"))
        XCTAssertNil(settled.update(with: "Hola esta"))
        XCTAssertEqual(settled.update(with: "Hola, esta es"), "Hola, esta")
        XCTAssertNil(settled.update(with: "Cola, esta es"), "What was given is not taken back")
        XCTAssertEqual(settled.update(with: "Cola, esta es una"), "Hola, esta es")
    }

    func testSettledWordsKeepsAlignmentWhenEarlierWordsMergeOrSplit() {
        var merged = SettledWords()
        XCTAssertNil(merged.update(with: "hola a ver que"))
        XCTAssertEqual(merged.update(with: "hola a ver que pasa"), "hola a ver que")
        XCTAssertNil(merged.update(with: "hola haber que pasa hoy"))
        XCTAssertEqual(
            merged.update(with: "hola haber que pasa hoy bien"),
            "hola a ver que pasa hoy"
        )

        var split = SettledWords()
        XCTAssertNil(split.update(with: "hola haber que"))
        XCTAssertEqual(split.update(with: "hola haber que pasa"), "hola haber que")
        XCTAssertNil(split.update(with: "hola a ver que pasa hoy"))
        XCTAssertEqual(
            split.update(with: "hola a ver que pasa hoy bien"),
            "hola haber que pasa hoy"
        )
    }

    func testSettledWordsDefersTrailingEdgePeriodUntilNextWordConfirmsIt() {
        var settled = SettledWords()
        XCTAssertNil(settled.update(with: "Vamos a ver."))
        // Trailing period on the very last word is deferred while still at the live edge.
        XCTAssertEqual(settled.update(with: "Vamos a ver."), "Vamos a ver")
        // Continuing the same sentence appends smoothly with no spurious period.
        XCTAssertNil(settled.update(with: "Vamos a ver qué tal"))
        XCTAssertEqual(settled.update(with: "Vamos a ver qué tal anda"), "Vamos a ver qué tal")

        // When a following word already follows the period, the period is preserved.
        var confirmed = SettledWords()
        XCTAssertNil(confirmed.update(with: "Hola. Bueno"))
        XCTAssertEqual(confirmed.update(with: "Hola. Bueno gracias"), "Hola. Bueno")
    }

    func testLongLiveSessionKeepsEmittingPartialsAcrossManyClosedSegments() async throws {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        let output = SpeechStreamSessions.incremental(
            audio: audio, reportingPartials: true,
            minimumSamples: 2, cadence: 1, segmentSamples: 10
        ) { samples, _ in
            samples.enumerated().map { HeardWord(text: "w\(Int($1))", start: $0, end: $0) }
        }
        let feeder = Task {
            for value in 1...120 {
                input.yield(makeBuffer(Float(value)))
                try await Task.sleep(for: .milliseconds(2))
            }
            input.finish()
        }
        var partials: [String] = []
        var final = ""
        for try await event in output {
            switch event {
            case .partial(let text): partials.append(text)
            case .final(let text): final = text
            }
        }
        try await feeder.value
        XCTAssertTrue(
            partials.contains { $0.contains("w100") },
            "Live must continue emitting partials well past many closed segments; last partial: \(partials.last ?? "")"
        )
        let heard = final.split(separator: " ").compactMap { Int($0.dropFirst()) }
        XCTAssertEqual(Set(heard), Set(1...120))
    }

    func testSegmentsAreSplitAtAPause() {
        var samples = [Float](repeating: 0.5, count: 100)
        for index in 70..<80 { samples[index] = 0 }
        let end = SpeechStreamSessions.pause(in: samples, from: 50, to: 90, window: 10)
        XCTAssertTrue((70...80).contains(end), "\(end)")
    }

    func testWhisperEmptySessionPreservesNoAudioError() async {
        let (audio, input) = AsyncStream<AVAudioPCMBuffer>.makeStream()
        input.finish()
        do {
            for try await _ in SpeechStreamSessions.whisper(
                audio: audio, cadence: 1,
                decode: { _ in
                    XCTFail("Empty audio must not reach decoder")
                    return ""
                })
            {}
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
            try await SpeechStreamSessions.withCleanup(
                operation: {
                    started.fulfill()
                    for await _ in input {}
                    try Task.checkCancellation()
                },
                cleanup: {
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

private func makeBuffer(_ value: Float) -> sending AVAudioPCMBuffer {
    let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
        channels: 1, interleaved: false)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1)!
    buffer.frameLength = 1
    buffer.floatChannelData![0][0] = value
    return buffer
}
