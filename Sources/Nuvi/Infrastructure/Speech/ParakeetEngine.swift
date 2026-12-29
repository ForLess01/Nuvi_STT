import Foundation
import AVFoundation
#if canImport(FluidAudio)
    import FluidAudio
    import CoreML
#endif

/// Adapter for Parakeet TDT ASR running on CoreML via FluidAudio.
///
/// Compiled only when the FluidAudio package is present (`#if canImport`), so the
/// project always builds. FluidAudio owns model download and on-disk caching
/// internally — unlike WhisperKit, there is no direct `.zip` URL to fetch.
///
/// Parakeet is batch-oriented and hears 15 s at a time, but it decodes them in little more
/// than 100 ms: the recording is transcribed in segments while it arrives.
public final class ParakeetEngine: TranscriptionEngine, @unchecked Sendable {
    public let identifier = "parakeet"
    public let resultScope = TranscriptionResultScope.session

    /// Explicit Parakeet model id. If not provided, falls back dynamically to the
    /// model selected in SettingsStore.
    private let customModelId: String?

    private var selectedModelId: String {
        Self.normalizedModelID(customModelId ?? SettingsStore.shared.selectedModelID)
    }

    /// Internal observability seam for verifying factory wiring without loading
    /// FluidAudio models or widening the public engine contract.
    var configuredModelID: String { selectedModelId }

    public init(modelId: String? = nil) {
        self.customModelId = modelId
    }

    static func normalizedModelID(_ modelID: String) -> String {
        TranscriptionConfiguration(engine: .parakeet, modelID: modelID).normalized.modelID
    }

    #if canImport(FluidAudio)
        private var manager: AsrManager?
        private var models: AsrModels?
        private var modelSnapshot: ModelReadSnapshot?
        private var preparedModelID: String?

        private var alphabet: Language?

        /// The hint for the decoder. With any other Latin language it also replaces common English
        /// words, and "The Dark Side of the Moon" in a Spanish sentence was lost.
        static func alphabet(for locale: Locale) -> Language? {
            guard let language = locale.language.languageCode.flatMap({ Language(rawValue: $0.identifier) }) else { return nil }
            return language.script == .latin ? .english : language
        }

        public func prepare(locale: Locale) async throws {
            alphabet = Self.alphabet(for: locale)
            let modelID = selectedModelId
            if models != nil, manager != nil, modelSnapshot != nil, preparedModelID == modelID { return }
            do {
                let snapshot = try await ModelDownloadService.shared.prepareModelSnapshot(modelId: modelID)
                let version = ModelStorage.asrVersion(ModelStorage.parakeetVersion(modelID: modelID))
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try Self.loadLocalModels(directory: snapshot.directory, version: version)
                }.value
                try Task.checkCancellation()
                let manager = AsrManager(config: .default)
                try await manager.loadModels(loaded)
                self.models = loaded
                self.manager = manager
                modelSnapshot = snapshot
                preparedModelID = modelID
            } catch is CancellationError { throw CancellationError() } catch {
                throw NuviError.modelNotLoaded("Parakeet: \(error)")
            }
        }

        // Match pinned AsrModels.createModelSpecs/defaultConfiguration for catalog
        // models (v2, v3, Ultra). AsrModels.load is NOT local-only: DownloadUtils catches
        // CoreML errors and deletes/re-downloads. Use public native constructors.
        static func localModelManifest(version: AsrModelVersion) -> [(String, MLComputeUnits)] {
            let units = AsrModels.defaultConfiguration().computeUnits
            return [
                (ModelNames.ASR.preprocessorFile, .cpuOnly),
                (ModelNames.ASR.encoderFile, units),
                (ModelNames.ASR.decoderFile, units),
                (version == .v2 ? ModelNames.ASR.jointFile : ModelNames.ASR.jointV3File, units)
            ]
        }

        static func localVocabulary(at url: URL) throws -> [Int: String] {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
            let vocabulary: [Int: String]
            if let values = object as? [String] {
                vocabulary = Dictionary(uniqueKeysWithValues: values.enumerated().map { ($0.offset, $0.element) })
            } else if let values = object as? [String: String] {
                var decoded: [Int: String] = [:]
                for (key, value) in values { if let id = Int(key) { decoded[id] = value } }
                vocabulary = decoded
            } else {
                throw TranscriptionError.underlying("Invalid Parakeet vocabulary")
            }
            guard !vocabulary.isEmpty else { throw TranscriptionError.underlying("Empty Parakeet vocabulary") }
            return vocabulary
        }

        static func loadLocalModels(
            directory: URL, version: AsrModelVersion,
            loader: (URL, MLModelConfiguration) throws -> MLModel = { try MLModel(contentsOf: $0, configuration: $1) }
        ) throws -> AsrModels {
            let vocabulary = try localVocabulary(at: directory.appendingPathComponent(ModelNames.ASR.vocabularyFile))
            let manifest = localModelManifest(version: version)
            for (name, _) in manifest {
                guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) else {
                    throw TranscriptionError.underlying("Missing Parakeet model file: \(name)")
                }
            }
            var loaded: [MLModel] = []
            for (name, units) in manifest {
                let configuration = AsrModels.defaultConfiguration()
                configuration.computeUnits = units
                loaded.append(try loader(directory.appendingPathComponent(name), configuration))
            }
            return AsrModels(
                encoder: loaded[1], preprocessor: loaded[0], decoder: loaded[2], joint: loaded[3],
                configuration: AsrModels.defaultConfiguration(), vocabulary: vocabulary, version: version)
        }

        deinit {
            manager = nil
            models = nil
            modelSnapshot = nil
        }

        public func transcribe(
            _ audio: AsyncStream<AVAudioPCMBuffer>
        ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
            transcribe(audio, reportingPartials: false)
        }

        /// Live gets words while they are spoken, once two hypotheses in a row agree on them.
        public func transcribe(
            _ audio: AsyncStream<AVAudioPCMBuffer>,
            reportingPartials: Bool
        ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
            guard let manager else {
                return AsyncThrowingStream {
                    $0.finish(throwing: TranscriptionError.engineUnavailable("Parakeet not prepared"))
                }
            }
            let snapshot = modelSnapshot
            let alphabet = alphabet
            return SpeechStreamSessions.incremental(audio: audio, reportingPartials: reportingPartials) {
                samples, isFinal in
                defer { withExtendedLifetime(snapshot) {} }
                // Each pass is independent, so it starts from a fresh decoder state.
                var decoderState = try TdtDecoderState()
                // A full 1 s silence pad helps final-word punctuation, whereas a
                // short 0.25 s pad on mid-stream partials avoids hallucinating
                // sentence-ending periods during brief breaths.
                let padTarget = isFinal ? 16_000 : 4_000
                let silence = min(padTarget, max(0, ASRConstants.maxModelSamples - samples.count))
                let result = try await manager.transcribe(
                    samples + [Float](repeating: 0, count: silence), decoderState: &decoderState, language: alphabet
                )
                return Self.words(result.tokenTimings ?? [])
            }
        }

        /// Tokens are pieces of words; the first one of each word starts with a space.
        static func words(_ tokens: [TokenTiming]) -> [HeardWord] {
            var words: [HeardWord] = []
            for token in tokens {
                let start = Int(token.startTime * 16_000)
                let piece = token.token.trimmingCharacters(in: .whitespaces)
                guard !piece.isEmpty || token.token.first?.isWhitespace == true else { continue }
                if token.token.first?.isWhitespace == true || words.isEmpty {
                    words.append(HeardWord(text: piece, start: start, end: start))
                } else if let word = words.popLast() {
                    // Punctuation may come much later than the word it follows.
                    let isSpoken = piece.contains { $0.isLetter || $0.isNumber }
                    words.append(HeardWord(text: word.text + piece, start: word.start, end: isSpoken ? start : word.end))
                }
            }
            return words.filter { !$0.text.isEmpty }
        }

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
    #else
        public func prepare(locale: Locale) async throws {
            throw TranscriptionError.engineUnavailable(
                "FluidAudio package not added. Add FluidAudio to Package.swift to enable Parakeet."
            )
        }

        public func transcribe(
            _ audio: AsyncStream<AVAudioPCMBuffer>
        ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
            AsyncThrowingStream { continuation in
                continuation.finish(
                    throwing: TranscriptionError.engineUnavailable("FluidAudio package not added")
                )
            }
        }
    #endif
}
