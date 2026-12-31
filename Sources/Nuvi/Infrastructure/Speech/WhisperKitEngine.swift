import Foundation
import AVFoundation
#if canImport(WhisperKit)
    import WhisperKit
#endif

/// Fallback adapter: Whisper running natively on CoreML via WhisperKit.
///
/// The real implementation is compiled only when the WhisperKit package is
/// present (`#if canImport`), so the project always builds. To enable it:
///   1. Add to Package.swift:
///        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "1.2.0")
///      and the product `.product(name: "WhisperKit", package: "argmax-oss-swift")`.
///   2. Rebuild. `canImport(WhisperKit)` flips on and this becomes live.
///
/// Standard mode runs one settled pass after capture. Live mode periodically
/// decodes a bounded rolling 16 kHz window and emits provisional revisions, so
/// all currently catalogued Whisper model sizes participate in progressive delivery.
internal struct RollingAudioWindow {
    let capacity: Int
    private var storage: [Float]
    private var head = 0
    private(set) var count = 0

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        storage = Array(repeating: 0, count: capacity)
    }

    mutating func append(contentsOf source: [Float]) {
        source.withUnsafeBufferPointer { append(contentsOf: $0) }
    }

    mutating func append(contentsOf source: UnsafeBufferPointer<Float>) {
        guard !source.isEmpty else { return }

        if source.count >= capacity {
            let start = source.count - capacity
            for index in 0..<capacity {
                storage[index] = source[start + index]
            }
            head = 0
            count = capacity
            return
        }

        let overflow = max(0, count + source.count - capacity)
        if overflow > 0 {
            head = (head + overflow) % capacity
            count -= overflow
        }

        for value in source {
            let tail = (head + count) % capacity
            storage[tail] = value
            count += 1
        }
    }

    func snapshot() -> [Float] {
        guard count > 0 else { return [] }
        var result: [Float] = []
        result.reserveCapacity(count)
        for offset in 0..<count {
            result.append(storage[(head + offset) % capacity])
        }
        return result
    }
}

public final class WhisperKitEngine: TranscriptionEngine, @unchecked Sendable {
    public let identifier = "whisperkit"
    public let resultScope = TranscriptionResultScope.session

    /// The whole recording is kept for the final pass, about 4 MB per minute.
    public let longestDictation: TimeInterval? = 60 * 60
    /// The dictation ends before this. It only protects the memory if it does not.
    static let maximumSamples = 16_000 * 61 * 60

    /// Explicit WhisperKit model variant. If not provided, falls back dynamically
    /// to the model selected in SettingsStore.
    private let customModelName: String?

    private var modelName: String {
        Self.normalizedModelName(customModelName ?? SettingsStore.shared.selectedModelID)
    }

    /// Internal observability seam for verifying factory wiring without loading
    /// WhisperKit models or widening the public engine contract.
    var configuredModelID: String { modelName }

    public init(modelName: String? = nil) {
        self.customModelName = modelName
    }

    static func normalizedModelName(_ modelName: String) -> String {
        TranscriptionConfiguration(engine: .whisperKit, modelID: modelName).normalized.modelID
    }

    #if canImport(WhisperKit)
        private var pipe: WhisperKit?
        private var modelSnapshot: ModelReadSnapshot?
        private var preparedModelID: String?
        private var languageCode: String? = "es"

        public func prepare(locale: Locale) async throws {
            languageCode = TranscriptionLocaleCatalog.whisperLanguageCode(for: locale.identifier)
            let modelID = modelName
            if pipe != nil, modelSnapshot != nil, preparedModelID == modelID { return }
            do {
                let snapshot = try await ModelDownloadService.shared.prepareModelSnapshot(modelId: modelID)
                guard let tokenizer = snapshot.whisperTokenizer else {
                    throw TranscriptionError.engineUnavailable("Whisper tokenizer was not prepared")
                }
                let pipeline = try await WhisperKit(Self.localConfiguration(directory: snapshot.directory))
                // Pinned WhisperKit.loadTokenizerIfNeeded otherwise performs a Hub
                // fallback even with download:false. The coordinator already owns
                // that acquisition; inject its in-memory tokenizer before loading.
                Self.setTokenizer(tokenizer, modelID: modelID, in: pipeline)
                try await pipeline.loadModels()
                pipe = pipeline
                modelSnapshot = snapshot
                preparedModelID = modelID
            } catch is CancellationError { throw CancellationError() } catch {
                throw NuviError.modelNotLoaded("WhisperKit: \(error)")
            }
        }

        /// WhisperKit only looks at whether the model is multilingual while it loads its own tokenizer.
        /// Taken for an English model, it ignores the language and translates everything to English.
        static func setTokenizer(_ tokenizer: any WhisperTokenizer, modelID: String, in pipeline: WhisperKit) {
            pipeline.tokenizer = tokenizer
            pipeline.textDecoder.isModelMultilingual = ModelDownloadService.whisperVariant(for: modelID)?.isMultilingual ?? true
        }

        static func localConfiguration(directory: URL) -> WhisperKitConfig {
            WhisperKitConfig(
                modelFolder: directory.path, tokenizerFolder: directory,
                verbose: false, logLevel: .error, load: false, download: false)
        }

        deinit {
            pipe = nil
            modelSnapshot = nil
        }

        public func transcribe(
            _ audio: AsyncStream<AVAudioPCMBuffer>
        ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
            transcribe(audio, reportingPartials: false)
        }

        private final class SendableWhisperBox: @unchecked Sendable {
            let pipe: WhisperKit
            let snapshot: ModelReadSnapshot?

            init(pipe: WhisperKit, snapshot: ModelReadSnapshot?) {
                self.pipe = pipe
                self.snapshot = snapshot
            }
        }

        public func transcribe(
            _ audio: AsyncStream<AVAudioPCMBuffer>,
            reportingPartials: Bool
        ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
            guard let pipe else {
                return AsyncThrowingStream {
                    $0.finish(
                        throwing:
                            TranscriptionError.engineUnavailable("WhisperKit not prepared"))
                }
            }
            // SpeechStreamSessions.whisper invokes `decode` strictly sequentially
            // from one consumer task, so sharing `pipe` across the closure boundary
            // does not introduce concurrent access.
            let box = SendableWhisperBox(pipe: pipe, snapshot: modelSnapshot)
            let options = DecodingOptions(language: languageCode)
            return SpeechStreamSessions.whisper(
                audio: audio,
                minimumSamples: reportingPartials ? 32_000 : .max, // Standard only needs the final pass.
                cadence: Self.liveCadenceSamples(for: modelName)
            ) { samples in
                defer { withExtendedLifetime(box.snapshot) {} }
                return Self.joinedText(try await box.pipe.transcribe(audioArray: samples, decodeOptions: options))
            }
        }

        static func liveCadenceSamples(for modelID: String) -> Int {
            let seconds: Double
            if modelID.contains("large") || modelID.contains("medium") {
                seconds = 3.0
            } else if modelID.contains("small") {
                seconds = 2.0
            } else {
                seconds = 1.5
            }
            return Int(16_000 * seconds)
        }

        /// Whisper's native feature extractor uses a 30-second window. Keeping the
        /// live decode input at that bound avoids re-decoding the entire session;
        /// Standard mode still uses the complete `samples` buffer for its final pass.
        internal static let liveWindowSamples = 16_000 * 30

        internal static func normalizedTranscriptionError(_ error: Error) -> Error {
            if error is CancellationError {
                return CancellationError()
            }
            if let coded = error as? NuviError {
                return coded
            }
            if let coded = error as? TranscriptionError {
                return coded
            }
            return TranscriptionError.underlying(String(describing: error))
        }

        /// Whisper writes "[BLANK_AUDIO]" where it hears nothing.
        static func spokenText(_ pieces: [String]) -> String {
            pieces.map { $0.replacingOccurrences(of: "[BLANK_AUDIO]", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }

        private static func joinedText(_ results: [TranscriptionResult]) -> String {
            spokenText(results.map(\.text))
        }
    #else
        public func prepare(locale: Locale) async throws {
            throw TranscriptionError.engineUnavailable(
                "WhisperKit package not added. Add argmax-oss-swift to Package.swift to enable the fallback."
            )
        }

        public func transcribe(
            _ audio: AsyncStream<AVAudioPCMBuffer>
        ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
            AsyncThrowingStream { continuation in
                continuation.finish(
                    throwing: TranscriptionError.engineUnavailable("WhisperKit package not added")
                )
            }
        }
    #endif
}
