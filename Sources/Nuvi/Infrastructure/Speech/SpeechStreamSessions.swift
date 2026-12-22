import AVFoundation
import Foundation

/// Model-free ownership boundaries used by the concrete engine adapters.
enum SpeechStreamSessions {
    static func withCleanup<Value>(
        operation: () async throws -> Value,
        cleanup: () async -> Void
    ) async throws -> Value {
        let result: Result<Value, Error>
        do { result = .success(try await operation()) }
        catch { result = .failure(error) }
        // One exit path ensures cleanup is also joined on failure/cancellation.
        await cleanup()
        return try result.get()
    }

    static func whisper(
        audio: AsyncStream<AVAudioPCMBuffer>,
        minimumSamples: Int = 32_000,
        cadence: Int,
        windowCapacity: Int = WhisperKitEngine.liveWindowSamples,
        maximumSamples: Int = 16_000 * 10 * 60,
        decode: @escaping @Sendable ([Float]) async throws -> String
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let intake = WhisperIntake(windowCapacity: windowCapacity, maximumSamples: maximumSamples)
                // Notifications contain no audio. A busy decoder keeps only one
                // pending refresh, while intake continues draining the capture queue.
                let (refreshes, refresh) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let producer = Task {
                    defer { refresh.finish() }
                    var nextHypothesisAt = minimumSamples
                    for await buffer in audio {
                        try Task.checkCancellation()
                        let count = try await intake.append(buffer)
                        if count >= nextHypothesisAt {
                            refresh.yield(())
                            nextHypothesisAt = count + cadence
                        }
                    }
                    try Task.checkCancellation()
                }
                do {
                    try await withTaskCancellationHandler {
                        try await withCleanup(operation: {
                            var lastPartial = ""
                            for await _ in refreshes {
                                try Task.checkCancellation()
                                let text = try await decode(await intake.windowSnapshot())
                                if !text.isEmpty, text != lastPartial {
                                    continuation.yield(.partial(text))
                                    lastPartial = text
                                }
                            }
                            try await producer.value
                            try Task.checkCancellation()
                            let samples = await intake.finalSamples()
                            guard !samples.isEmpty else { throw NuviError.noAudioReceived }
                            let final = try await decode(samples)
                            try Task.checkCancellation()
                            continuation.yield(.final(final))
                        }, cleanup: {
                            producer.cancel()
                            _ = await producer.result
                        })
                    } onCancel: {
                        producer.cancel()
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: WhisperKitEngine.normalizedTranscriptionError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// What to report before the final result.
    enum Hypotheses: Sendable {
        case none
        /// Everything heard so far; the last words may still change.
        case latest
        /// Only words that will not change until the final result.
        case settledWords
    }

    /// For batch models fast enough to decode the last seconds again twice per second.
    /// The recording is split at pauses, so a hypothesis costs the same however long the
    /// dictation is. A recording that reaches the limit ends there and is delivered.
    static func incremental(
        audio: AsyncStream<AVAudioPCMBuffer>,
        hypotheses: Hypotheses,
        minimumSamples: Int = 16_000,
        cadence: Int = 8_000,
        segmentSamples: Int = 12 * 16_000,
        maximumSamples: Int = 16_000 * 10 * 60,
        decode: @escaping @Sendable ([Float]) async throws -> String
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let intake = SegmentedIntake(maximumSamples: maximumSamples)
                // A busy decoder keeps only one pending refresh.
                let (refreshes, refresh) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let producer = Task {
                    defer { refresh.finish() }
                    var next = minimumSamples
                    for await buffer in audio {
                        try Task.checkCancellation()
                        guard let count = await intake.append(buffer) else { return }
                        if hypotheses != .none, count >= next {
                            refresh.yield(())
                            next = count + cadence
                        }
                    }
                }
                do {
                    try await withTaskCancellationHandler {
                        try await withCleanup(operation: {
                            var past = ""
                            var settled = SettledWords()
                            for await _ in refreshes {
                                try Task.checkCancellation()
                                guard let segment = await intake.segmentWithNews(minimum: minimumSamples) else { continue }
                                // A failed preview must not cost the dictation.
                                guard let present = try? await decode(segment) else { continue }
                                let text = joined(past, present)
                                switch hypotheses {
                                case .none: break
                                case .latest: if !text.isEmpty { continuation.yield(.partial(text)) }
                                case .settledWords:
                                    if let text = settled.update(with: text) { continuation.yield(.partial(text)) }
                                }
                                guard segment.count >= segmentSamples else { continue }
                                let end = pause(in: segment, keeping: minimumSamples)
                                guard let head = try? await decode(Array(segment[..<end])) else { continue }
                                past = joined(past, head)
                                await intake.closeSegment(after: end)
                            }
                            try await producer.value
                            try Task.checkCancellation()
                            let samples = await intake.samples
                            guard !samples.isEmpty else { throw NuviError.noAudioReceived }
                            let final = try await decode(samples)
                            try Task.checkCancellation()
                            continuation.yield(.final(final))
                        }, cleanup: {
                            producer.cancel()
                            _ = await producer.result
                        })
                    } onCancel: {
                        producer.cancel()
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: ParakeetEngine.normalizedTranscriptionError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func joined(_ left: String, _ right: String) -> String {
        [left, right].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The quietest moment in the second half, so that no word is cut in two.
    static func pause(in samples: [Float], keeping tail: Int, window: Int = 1_600) -> Int {
        let last = samples.count - tail - window
        var best = (end: max(samples.count / 2, 1), energy: Float.infinity)
        for start in stride(from: samples.count / 2, through: last, by: max(1, window / 2)) {
            let energy = samples[start..<(start + window)].reduce(0) { $0 + $1 * $1 }
            if energy < best.energy { best = (start + window / 2, energy) }
        }
        return best.end
    }
}

/// Words two hypotheses in a row agree on. Once given they never change.
struct SettledWords {
    private var previous: [String] = []
    private var given: [String] = []

    mutating func update(with hypothesis: String) -> String? {
        let words = hypothesis.split(whereSeparator: \.isWhitespace).map(String.init)
        let agreed = zip(previous, words).prefix { Self.isSame($0, $1) }.count
        previous = words
        guard agreed > given.count else { return nil }
        given += words[given.count..<agreed]
        return given.joined(separator: " ")
    }

    private static func isSame(_ left: String, _ right: String) -> Bool {
        left.lowercased().trimmingCharacters(in: .punctuationCharacters)
            == right.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }
}

/// Keeps the whole recording and where the segment still being heard starts.
private actor SegmentedIntake {
    /// About -50 dBFS: below it there is nothing new to decode.
    private static let silence: Float = 0.003

    private(set) var samples: [Float] = []
    private var segmentStart = 0
    private var decoded = 0
    private var wasQuiet = false
    private let maximumSamples: Int
    private let converter = BufferConverter(targetFormat: AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!)

    init(maximumSamples: Int) { self.maximumSamples = maximumSamples }

    /// The samples kept so far, or nil once the recording is full.
    func append(_ buffer: AVAudioPCMBuffer) -> Int? {
        guard let converted = converter.convert(buffer),
              let channel = converted.floatChannelData else { return samples.count }
        let source = UnsafeBufferPointer(start: channel[0], count: Int(converted.frameLength))
        samples.append(contentsOf: source.prefix(maximumSamples - samples.count))
        return samples.count < maximumSamples ? samples.count : nil
    }

    /// The current segment, unless only silence arrived since the last two times.
    func segmentWithNews(minimum: Int) -> [Float]? {
        guard samples.count - segmentStart >= minimum else { return nil }
        let news = samples[decoded...]
        let level = (news.reduce(0) { $0 + $1 * $1 } / Float(max(1, news.count))).squareRoot()
        decoded = samples.count
        let isQuiet = level < Self.silence
        defer { wasQuiet = isQuiet }
        // The first quiet stretch still completes the last word.
        return isQuiet && wasQuiet ? nil : Array(samples[segmentStart...])
    }

    func closeSegment(after count: Int) { segmentStart += count }
}

/// Owns conversion and audio storage independently of inference. Only a rolling
/// snapshot is copied per partial; complete audio is handed off after intake ends.
private actor WhisperIntake {
    private let converter: BufferConverter
    private let maximumSamples: Int
    private var samples: [Float] = []
    private var window: RollingAudioWindow

    init(windowCapacity: Int, maximumSamples: Int) {
        self.maximumSamples = maximumSamples
        window = RollingAudioWindow(capacity: windowCapacity)
        converter = BufferConverter(targetFormat: AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!)
    }

    func append(_ buffer: AVAudioPCMBuffer) throws -> Int {
        guard let converted = converter.convert(buffer),
              let channel = converted.floatChannelData else { return samples.count }
        let source = UnsafeBufferPointer(start: channel[0], count: Int(converted.frameLength))
        guard samples.count + source.count <= maximumSamples else {
            throw TranscriptionError.underlying("WhisperKit input exceeded 10 minute limit")
        }
        samples.append(contentsOf: source)
        window.append(contentsOf: source)
        return samples.count
    }

    func windowSnapshot() -> [Float] { window.snapshot() }
    func finalSamples() -> [Float] { samples }
}
