import AVFoundation
import Foundation

/// Model-free ownership boundaries used by the concrete engine adapters.
enum SpeechStreamSessions {
    static func withCleanup<Value>(
        operation: () async throws -> Value,
        cleanup: () async -> Void
    ) async throws -> Value {
        let result: Result<Value, Error>
        do { result = .success(try await operation()) } catch { result = .failure(error) }
        // One exit path ensures cleanup is also joined on failure/cancellation.
        await cleanup()
        return try result.get()
    }

    static func whisper(
        audio: AsyncStream<AVAudioPCMBuffer>,
        minimumSamples: Int = 32_000,
        cadence: Int,
        windowCapacity: Int = WhisperKitEngine.liveWindowSamples,
        maximumSamples: Int = WhisperKitEngine.maximumSamples,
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
                        let count = await intake.append(buffer)
                        if count >= nextHypothesisAt {
                            refresh.yield(())
                            nextHypothesisAt = count + cadence
                        }
                        if count >= maximumSamples {
                            NuviLog.write("Nuvi/whisperkit: audio limit reached, transcribing what was heard")
                            break
                        }
                    }
                    try Task.checkCancellation()
                }
                do {
                    try await withTaskCancellationHandler {
                        try await withCleanup(
                            operation: {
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
                            },
                            cleanup: {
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

    /// For batch models with a short window that decode it much faster than it lasts.
    ///
    /// The recording is transcribed while it arrives, one segment at a time, and only the
    /// segment being heard is kept. So it may last for hours, and the end is ready as soon
    /// as the last seconds are. Each segment ends where a sentence does, and what follows
    /// is decoded again with the next one: joining overlapping windows loses sentences.
    static func incremental(
        audio: AsyncStream<AVAudioPCMBuffer>,
        reportingPartials: Bool,
        minimumSamples: Int = 16_000,
        cadence: Int? = nil,
        segmentSamples: Int? = nil,
        decode: @escaping @Sendable ([Float]) async throws -> [HeardWord]
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        incremental(
            audio: audio,
            reportingPartials: reportingPartials,
            minimumSamples: minimumSamples,
            cadence: cadence,
            segmentSamples: segmentSamples,
            decode: { samples, _ in try await decode(samples) }
        )
    }

    static func incremental(
        audio: AsyncStream<AVAudioPCMBuffer>,
        reportingPartials: Bool,
        minimumSamples: Int = 16_000,
        cadence: Int? = nil,
        segmentSamples: Int? = nil,
        decode: @escaping @Sendable ([Float], Bool) async throws -> [HeardWord]
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        let resolvedCadence = cadence ?? (reportingPartials ? 6_400 : 4_800)
        let resolvedSegmentSamples = segmentSamples ?? (reportingPartials ? 10 * 16_000 : 14 * 16_000)
        return AsyncThrowingStream { continuation in
            let task = Task {
                let intake = SegmentedIntake()
                // A busy decoder keeps only one pending refresh.
                let (refreshes, refresh) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let producer = Task {
                    defer { refresh.finish() }
                    var next = minimumSamples
                    for await buffer in audio {
                        try Task.checkCancellation()
                        let count = await intake.append(buffer)
                        guard count >= next else { continue }
                        refresh.yield(())
                        next = count + resolvedCadence
                    }
                }
                do {
                    try await withTaskCancellationHandler {
                        try await withCleanup(
                            operation: {
                                var transcript = SegmentedTranscript()
                                var settled = SettledWords()
                                var lastEmitted = ""
                                func emitPartial(_ candidate: String) {
                                    let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !trimmed.isEmpty, trimmed != lastEmitted else { return }
                                    lastEmitted = trimmed
                                    continuation.yield(.partial(trimmed))
                                }

                                for await _ in refreshes {
                                    try Task.checkCancellation()
                                    // A segment that fails is kept, and tried again with the next refresh.
                                    if let segment = await intake.segment(of: resolvedSegmentSamples) {
                                        guard let words = try? await decode(segment, true) else { continue }
                                        let closed = transcript.closeWithDetail(
                                            words, in: segment, keeping: minimumSamples
                                        )
                                        await intake.drop(closed.dropCount)
                                        if reportingPartials {
                                            // Carry over only words already shown past the segment cut
                                            // so the next open segment starts fresh with zero drift.
                                            let carried = settled.carryOver(afterClosing: closed.closedWordCount)
                                            settled = SettledWords(initialGiven: carried)
                                            let combined = [transcript.closedText, carried.joined(separator: " ")]
                                                .filter { !$0.isEmpty }
                                                .joined(separator: " ")
                                            emitPartial(combined)
                                        }
                                    } else if reportingPartials,
                                        let segment = await intake.segmentWithNews(minimum: minimumSamples)
                                    {
                                        guard let words = try? await decode(segment, false) else { continue }
                                        let openTokens = transcript.openWords(from: words).map(\.text)
                                        if let openText = settled.update(withWords: openTokens) {
                                            let combined = [transcript.closedText, openText]
                                                .filter { !$0.isEmpty }
                                                .joined(separator: " ")
                                            emitPartial(combined)
                                        }
                                    }
                                }
                                try await producer.value
                                guard await intake.hasReceivedAudio else { throw NuviError.noAudioReceived }

                                var failure: Error?
                                var text = ""
                                var isFinished = false
                                while !isFinished {
                                    try Task.checkCancellation()
                                    let full = await intake.segment(of: resolvedSegmentSamples)
                                    let segment: [Float]
                                    if let full { segment = full } else { segment = await intake.pending }
                                    var words: [HeardWord] = []
                                    do {
                                        words = try await decodeTwice(segment) { try await decode($0, true) }
                                    } catch {
                                        try Task.checkCancellation()
                                        // The rest of a long recording is worth more than an error.
                                        NuviLog.write("Nuvi/speech: a segment could not be transcribed: \(error)")
                                        failure = error
                                    }
                                    if full != nil {
                                        await intake.drop(transcript.close(words, in: segment, keeping: minimumSamples))
                                    } else {
                                        text = transcript.text(with: words)
                                        isFinished = true
                                    }
                                }
                                if text.isEmpty, let failure { throw failure }
                                try Task.checkCancellation()
                                continuation.yield(.final(text))
                            },
                            cleanup: {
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

    private static func decodeTwice(
        _ samples: [Float], with decode: @Sendable ([Float]) async throws -> [HeardWord]
    ) async throws -> [HeardWord] {
        guard !samples.isEmpty else { return [] }
        do { return try await decode(samples) } catch {
            try Task.checkCancellation()
            return try await decode(samples)
        }
    }

    /// The quietest moment between two samples, so that no word is cut in two.
    static func pause(in samples: [Float], from first: Int, to last: Int, window: Int = 1_280) -> Int {
        let lowest = max(0, first - window / 2), highest = min(samples.count, last + window / 2) - window
        guard lowest <= highest else { return min(max(1, (first + last) / 2), samples.count) }
        var best = (center: 0, energy: Float.infinity)
        for start in stride(from: lowest, through: highest, by: max(1, window / 8)) {
            let energy = samples[start..<(start + window)].reduce(0) { $0 + $1 * $1 }
            if energy < best.energy { best = (start + window / 2, energy) }
        }
        return max(1, best.center)
    }
}

/// A word and where it is heard, in samples from the start of the audio that was decoded.
struct HeardWord: Equatable, Sendable {
    var text: String
    let start: Int
    let end: Int

    fileprivate var endsSentence: Bool { text.last.map { ".?!…".contains($0) } ?? false }
    fileprivate var endsClause: Bool { text.last.map { ",;:".contains($0) } ?? false }
    fileprivate var bare: String { text.lowercased().trimmingCharacters(in: .punctuationCharacters) }
}

/// The text of the segments that are closed, and how the next one joins it.
struct SegmentedTranscript {
    private var closed: [String] = []
    /// How the first word of the next segment is written when it does not start a sentence.
    private var continuation: HeardWord?

    var closedText: String { closed.joined(separator: " ") }

    /// The current open segment's words, adjusted for sentence continuation.
    func openWords(from words: [HeardWord]) -> [HeardWord] {
        joining(words)
    }

    /// The whole text, with the words heard so far in the current segment.
    func text(with words: [HeardWord]) -> String {
        (closed + joining(words).map(\.text)).joined(separator: " ")
    }

    /// Keeps the words up to the best place to stop, and returns where that is.
    mutating func close(_ words: [HeardWord], in samples: [Float], keeping tail: Int) -> Int {
        closeWithDetail(words, in: samples, keeping: tail).dropCount
    }

    /// Closes the segment and reports both the sample cut point and how many
    /// open-segment words were moved into `closed`.
    mutating func closeWithDetail(
        _ words: [HeardWord], in samples: [Float], keeping tail: Int
    ) -> (dropCount: Int, closedWordCount: Int) {
        let words = joining(words)
        guard !words.isEmpty else { return (max(1, samples.count - tail), 0) }

        // The last word may be incomplete, and a very early stop would repeat work.
        let places = words.indices.dropLast().filter {
            words[$0 + 1].start >= samples.count / 4 && words[$0 + 1].start <= samples.count - tail
        }
        let place =
            places.last { words[$0].endsSentence }
            ?? places.last { words[$0].endsClause }
            ?? places.max { words[$0 + 1].start - words[$0].end < words[$1 + 1].start - words[$1].end }
        guard let place else {
            let end = SpeechStreamSessions.pause(
                in: samples, from: samples.count / 2, to: max(samples.count / 2, samples.count - tail)
            )
            let kept = words.filter { $0.start < end }.map(\.text)
            closed += kept
            continuation = nil
            return (end, kept.count)
        }
        let kept = words[...place].map(\.text)
        closed += kept
        continuation = words[place].endsSentence ? nil : words[place + 1]
        let cut = SpeechStreamSessions.pause(in: samples, from: words[place].end, to: words[place + 1].start)
        return (cut, kept.count)
    }

    /// The model starts every segment with a capital letter.
    private func joining(_ words: [HeardWord]) -> [HeardWord] {
        guard let continuation, var first = words.first, first.bare == continuation.bare else { return words }
        first.text = continuation.text
        return [first] + words.dropFirst()
    }
}

/// Words two hypotheses in a row agree on. Once given they never change.
struct SettledWords {
    private var previous: [String] = []
    private var given: [String] = []

    init(initialGiven: [String] = []) {
        given = initialGiven
        previous = initialGiven
    }

    mutating func update(with hypothesis: String) -> String? {
        let words = hypothesis.split(whereSeparator: \.isWhitespace).map(String.init)
        return update(withWords: words)
    }

    mutating func update(withWords words: [String]) -> String? {
        let agreedCount = zip(previous, words).prefix { Self.isSame($0, $1) }.count
        previous = words
        guard agreedCount > 0 else { return nil }
        var agreed = Array(words.prefix(agreedCount))

        // Mid-sentence pauses make batch models predict a trailing period on the
        // very last word. Strip a single trailing period at the live edge until
        // a following word confirms a real sentence boundary.
        if agreedCount == words.count, let last = agreed.last {
            agreed[agreed.count - 1] = Self.stripTrailingEdgePeriod(last)
        }

        if given.isEmpty {
            given = agreed
            return given.joined(separator: " ")
        }

        // Fast path: the agreed prefix still begins with everything already given.
        if agreed.count > given.count, zip(given, agreed).allSatisfy(Self.isSame) {
            given += agreed[given.count...]
            return given.joined(separator: " ")
        }

        // If an earlier word split or merged ("a ver" <-> "haber"), align on the
        // tail of `given` so subsequent words are neither skipped nor duplicated.
        guard let nextIndex = Self.alignedNextIndex(after: given, in: agreed),
            nextIndex < agreed.count
        else { return nil }
        given += agreed[nextIndex...]
        return given.joined(separator: " ")
    }

    /// Returns any words already emitted past a segment boundary so they carry
    /// cleanly into the next segment without blinking or being duplicated.
    func carryOver(afterClosing closedWordCount: Int) -> [String] {
        guard closedWordCount < given.count else { return [] }
        return Array(given[max(0, closedWordCount)...])
    }

    private static func stripTrailingEdgePeriod(_ word: String) -> String {
        guard word.hasSuffix("."), !word.hasSuffix("..") else { return word }
        let stripped = String(word.dropLast())
        return stripped.isEmpty ? word : stripped
    }

    private static func alignedNextIndex(after given: [String], in agreed: [String]) -> Int? {
        let maxAnchor = min(4, given.count, agreed.count)
        guard maxAnchor > 0 else { return nil }
        for length in stride(from: maxAnchor, through: 1, by: -1) {
            let needle = given.suffix(length)
            let targetEnd = given.count
            let maxStart = agreed.count - length
            guard maxStart >= 0 else { continue }
            var bestEnd: Int?
            var bestDistance = Int.max
            for start in 0...maxStart {
                if zip(needle, agreed[start..<(start + length)]).allSatisfy(isSame) {
                    let end = start + length
                    let distance = abs(end - targetEnd)
                    if distance < bestDistance {
                        bestDistance = distance
                        bestEnd = end
                    }
                }
            }
            if let bestEnd { return bestEnd }
        }
        return nil
    }

    private static func isSame(_ left: String, _ right: String) -> Bool {
        left.lowercased().trimmingCharacters(in: .punctuationCharacters)
            == right.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }
}

/// Keeps the audio that is not in a closed segment yet.
private actor SegmentedIntake {
    /// About -66 dBFS: below it there is nothing new to decode.
    private static let silence: Float = 0.0005

    private(set) var pending: [Float] = []
    private var received = 0
    private var decoded = 0
    private var wasQuiet = false
    private let converter = BufferConverter(
        targetFormat: AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!)

    var hasReceivedAudio: Bool { received > 0 }

    /// The samples received so far.
    func append(_ buffer: AVAudioPCMBuffer) -> Int {
        guard let converted = converter.convert(buffer),
            let channel = converted.floatChannelData
        else { return received }
        let source = UnsafeBufferPointer(start: channel[0], count: Int(converted.frameLength))
        pending.append(contentsOf: source)
        received += source.count
        return received
    }

    func segment(of count: Int) -> [Float]? {
        pending.count >= count ? Array(pending.prefix(count)) : nil
    }

    /// The current segment, unless only silence arrived since the last two times.
    func segmentWithNews(minimum: Int) -> [Float]? {
        guard pending.count >= minimum else { return nil }
        let news = pending[decoded...]
        let level = (news.reduce(0) { $0 + $1 * $1 } / Float(max(1, news.count))).squareRoot()
        decoded = pending.count
        let isQuiet = level < Self.silence
        defer { wasQuiet = isQuiet }
        // The first quiet stretch still completes the last word.
        return isQuiet && wasQuiet ? nil : pending
    }

    func drop(_ count: Int) {
        pending.removeFirst(min(count, pending.count))
        decoded = max(0, decoded - count)
    }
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
        converter = BufferConverter(
            targetFormat: AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!)
    }

    func append(_ buffer: AVAudioPCMBuffer) -> Int {
        guard let converted = converter.convert(buffer),
            let channel = converted.floatChannelData
        else { return samples.count }
        let source = UnsafeBufferPointer(
            start: channel[0], count: min(Int(converted.frameLength), maximumSamples - samples.count)
        )
        samples.append(contentsOf: source)
        window.append(contentsOf: source)
        return samples.count
    }

    func windowSnapshot() -> [Float] { window.snapshot() }
    func finalSamples() -> [Float] { samples }
}
