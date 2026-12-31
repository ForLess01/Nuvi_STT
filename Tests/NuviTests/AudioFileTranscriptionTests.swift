@preconcurrency import AVFoundation
import XCTest
@testable import Nuvi

final class AudioFileTranscriptionTests: XCTestCase {
    func testSRTFormatterSplitsTextIntoValidNumberedCues() {
        let srt = SRTFormatter.format(
            text: "Hello world this is a short test. Now comes the second sentence cleanly.",
            durationSeconds: 10
        )
        XCTAssertTrue(srt.contains("1\n00:00:00,000 --> "))
        XCTAssertTrue(srt.contains("Hello world this is a short test."))
        XCTAssertTrue(srt.contains("\n\n2\n"))
        XCTAssertTrue(srt.contains("--> 00:00:10,000"))
        XCTAssertTrue(srt.contains("Now comes the second sentence cleanly."))
    }

    func testSRTFormatterReturnsEmptyForWhitespaceOnly() {
        XCTAssertEqual(SRTFormatter.format(text: "   \n ", durationSeconds: 5), "")
    }

    func testAudioFileServiceStreamsRealWavFileThroughEngineAndReportsProgress() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nuvi-file-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        // Write and close a 0.5 s 16 kHz mono WAV file so its RIFF header is flushed.
        do {
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
            let file = try AVAudioFile(forWriting: tempURL, settings: format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000)!
            buffer.frameLength = 8_000
            for i in 0..<8_000 {
                buffer.floatChannelData![0][i] = sin(Float(i) * 0.1) * 0.2
            }
            try file.write(from: buffer)
        }

        let engine = CountingFileEngine()
        let progressRecorder = ProgressRecorder()
        let result = try await AudioFileTranscriptionService.transcribe(
            fileURL: tempURL,
            engine: engine,
            locale: Locale(identifier: "en-US"),
            onProgress: { value in progressRecorder.record(value) }
        )

        XCTAssertEqual(result.text, "transcribed 8000 samples")
        XCTAssertEqual(result.durationSeconds, 0.5, accuracy: 0.05)
        XCTAssertEqual(progressRecorder.last, 1.0)
    }

    func testWhisperLocaleCatalogSupportsAutoDetectAndGlobalLanguages() {
        XCTAssertNil(TranscriptionLocaleCatalog.whisperLanguageCode(for: "auto"))
        XCTAssertEqual(TranscriptionLocaleCatalog.whisperLanguageCode(for: "es-419"), "es")
        XCTAssertEqual(TranscriptionLocaleCatalog.whisperLanguageCode(for: "ja-JP"), "ja")
        XCTAssertEqual(TranscriptionLocaleCatalog.concreteLocale(for: "auto").identifier, "es-ES")
        XCTAssertTrue(TranscriptionLocaleCatalog.locales(for: .whisperKit).contains("auto"))
        XCTAssertTrue(TranscriptionLocaleCatalog.locales(for: .whisperKit).contains("ja-JP"))
        XCTAssertFalse(TranscriptionLocaleCatalog.locales(for: .speechAnalyzer).contains("auto"))
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func record(_ value: Double) {
        lock.lock()
        values.append(value)
        lock.unlock()
    }
    var last: Double? {
        lock.lock()
        defer { lock.unlock() }
        return values.last
    }
}

private final class UncheckedStreamBox: @unchecked Sendable {
    let stream: AsyncStream<AVAudioPCMBuffer>
    init(_ stream: AsyncStream<AVAudioPCMBuffer>) { self.stream = stream }
}

private final class CountingFileEngine: TranscriptionEngine, @unchecked Sendable {
    let identifier = "counting-file"
    let resultScope = TranscriptionResultScope.session

    func prepare(locale: Locale) async throws {}

    func transcribe(
        _ audio: AsyncStream<AVAudioPCMBuffer>
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        let box = UncheckedStreamBox(audio)
        return AsyncThrowingStream { continuation in
            Task {
                var total = 0
                for await buffer in box.stream {
                    total += Int(buffer.frameLength)
                }
                continuation.yield(.final("transcribed \(total) samples"))
                continuation.finish()
            }
        }
    }
}
