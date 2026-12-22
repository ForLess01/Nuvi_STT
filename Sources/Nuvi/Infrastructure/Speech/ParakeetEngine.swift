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
/// Parakeet is batch-oriented, but it decodes 15 s in little more than 100 ms. The last
/// seconds are decoded again and again to show words as they are spoken, and the whole
/// 16kHz mono recording once on stop for the final result.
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

    /// Nothing is decoded ahead of time when there is no pill to show it.
    private let showsPreview: @Sendable () -> Bool

    public init(modelId: String? = nil) {
        self.customModelId = modelId
        showsPreview = { SettingsStore.shared.showPill }
    }

    static func normalizedModelID(_ modelID: String) -> String {
        TranscriptionConfiguration(engine: .parakeet, modelID: modelID).normalized.modelID
    }

#if canImport(FluidAudio)
    private var manager: AsrManager?
    private var models: AsrModels?
    private var modelSnapshot: ModelReadSnapshot?
    private var preparedModelID: String?

    public func prepare(locale: Locale) async throws {
        let modelID = selectedModelId
        if models != nil, manager != nil, modelSnapshot != nil, preparedModelID == modelID { return }
        do {
            let snapshot = try await ModelDownloadService.shared.prepareModelSnapshot(modelId: modelID)
            let version = Self.version(for: modelID)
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
        } catch is CancellationError { throw CancellationError() }
        catch {
            throw TranscriptionError.underlying("Parakeet could not load the local model. Delete and download it again in Settings. \(error.localizedDescription)")
        }
    }

    // Match pinned AsrModels.createModelSpecs/defaultConfiguration for catalog
    // v2/v3 INT8 models. AsrModels.load is NOT local-only: DownloadUtils catches
    // CoreML errors and deletes/re-downloads. Use public native constructors.
    static func localModelManifest(version: AsrModelVersion) -> [(String, MLComputeUnits)] {
        let units = AsrModels.defaultConfiguration().computeUnits
        return [(ModelNames.ASR.preprocessorFile, .cpuOnly),
                (ModelNames.ASR.encoderFile, units),
                (ModelNames.ASR.decoderFile, units),
                (version == .v2 ? ModelNames.ASR.jointFile : ModelNames.ASR.jointV3File, units)]
    }

    static func localVocabulary(at url: URL) throws -> [Int: String] {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        let vocabulary: [Int: String]
        if let values = object as? [String] { vocabulary = Dictionary(uniqueKeysWithValues: values.enumerated().map { ($0.offset, $0.element) }) }
        else if let values = object as? [String: String] {
            var decoded: [Int: String] = [:]
            for (key, value) in values { if let id = Int(key) { decoded[id] = value } }
            vocabulary = decoded
        } else { throw TranscriptionError.underlying("Invalid Parakeet vocabulary") }
        guard !vocabulary.isEmpty else { throw TranscriptionError.underlying("Empty Parakeet vocabulary") }
        return vocabulary
    }

    static func loadLocalModels(directory: URL, version: AsrModelVersion,
                                loader: (URL, MLModelConfiguration) throws -> MLModel = { try MLModel(contentsOf: $0, configuration: $1) }) throws -> AsrModels {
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
        return AsrModels(encoder: loaded[1], preprocessor: loaded[0], decoder: loaded[2], joint: loaded[3],
                         configuration: AsrModels.defaultConfiguration(), vocabulary: vocabulary, version: version)
    }

    deinit {
        manager = nil
        models = nil
        modelSnapshot = nil
    }

    /// Maps a catalog model id to a FluidAudio model version. "v2" → English-only
    /// (highest recall); everything else defaults to "v3" (multilingual).
    private static func version(for modelId: String) -> AsrModelVersion {
        modelId.contains("v2") ? .v2 : .v3
    }

    public func transcribe(
        _ audio: AsyncStream<AVAudioPCMBuffer>
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        transcribe(audio, reportingPartials: false)
    }

    /// Words are shown while they are spoken either way. Live inserts them in a document,
    /// so it only gets words that two hypotheses in a row agree on. The final text always
    /// comes from one pass over the whole recording.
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
        return SpeechStreamSessions.incremental(
            audio: audio,
            hypotheses: reportingPartials ? .settledWords : showsPreview() ? .latest : .none
        ) { samples in
            defer { withExtendedLifetime(snapshot) {} }
            // Each pass is independent, so it starts from a fresh decoder state.
            var decoderState = try TdtDecoderState()
            let result = try await manager.transcribe(samples, decoderState: &decoderState)
            return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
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
