import XCTest
import FluidAudio
import CoreML
import WhisperKit
@testable import Nuvi

@MainActor
final class ModelPreparationTests: XCTestCase {
    private var model: AppModel {
        AppModel(
            id: "openai_whisper-test", name: "Test", desc: "Fixture", engine: .whisperKit,
            sizeBytes: 1, ramBytes: 1, icon: "waveform")
    }

    func testAutomaticAcquisitionCoalescesAndReturnsIndependentReadSnapshot() async throws {
        let root = temporaryRoot()
        let began = expectation(description: "Provider started")
        let release = PreparationSignal()
        var calls = 0
        let service = ModelDownloadService(
            testingCatalog: [model], modelDownloadBase: root,
            stagedDownloadOperation: { model, base, _ in
                calls += 1
                began.fulfill()
                await release.wait()
                return try Self.writeModel(model, base: base)
            })
        let first = Task { try await service.prepareModelSnapshot(modelId: model.id) }
        let second = Task { try await service.prepareModelSnapshot(modelId: model.id) }
        await fulfillment(of: [began], timeout: 2)
        await release.signal()
        let a = try await first.value
        let b = try await second.value
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(a === b, "Concurrent preparations share one owned read copy")
        let canonical = ModelStorage.whisperModelDirectory(modelID: model.id, base: root)
        XCTAssertNotEqual(a.directory, canonical)
        service.deleteModel(modelId: model.id)
        await waitUntil { !FileManager.default.fileExists(atPath: canonical.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonical.path))
        XCTAssertEqual(try Data(contentsOf: a.directory.appendingPathComponent("marker")), Data("original".utf8))
    }

    func testReadSnapshotIsReusedAndRemovedAfterLastOwnerReleasesIt() async throws {
        let root = temporaryRoot()
        _ = try Self.writeModel(model, base: root)
        let service = ModelDownloadService(
            testingCatalog: [model], modelDownloadBase: root,
            stagedDownloadOperation: { _, _, _ in throw PreparationError.unexpectedDownload })
        var first: ModelReadSnapshot? = try await service.prepareModelSnapshot(modelId: model.id)
        var second: ModelReadSnapshot? = try await service.prepareModelSnapshot(modelId: model.id)
        let directory = try XCTUnwrap(first?.directory)
        XCTAssertTrue(first === second)
        first = nil
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        second = nil
        await waitUntil { !FileManager.default.fileExists(atPath: directory.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testDeleteWaitsForReadCopyAndInvalidatesPendingPreparation() async throws {
        let root = temporaryRoot()
        let canonical = try Self.writeModel(model, base: root)
        let copying = expectation(description: "Copy owns canonical read")
        let release = DispatchSemaphore(value: 0)
        let service = ModelDownloadService(
            testingCatalog: [model], modelDownloadBase: root,
            stagedDownloadOperation: { _, _, _ in throw PreparationError.unexpectedDownload },
            snapshotCopyOperation: { source, destination in
                copying.fulfill()
                release.wait()
                try FileManager.default.copyItem(at: source, to: destination)
            })
        let preparation = Task { try await service.prepareModelSnapshot(modelId: model.id) }
        await fulfillment(of: [copying], timeout: 2)
        service.deleteModel(modelId: model.id)
        for _ in 0..<100 { await Task.yield() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: canonical.path))
        release.signal()
        do { _ = try await preparation.value; XCTFail("Deletion must invalidate the pending preparation") } catch is CancellationError {} catch {
            XCTFail("Unexpected error: \(error)")
        }
        await waitUntil { !FileManager.default.fileExists(atPath: canonical.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonical.path))
    }

    func testFailedAttemptPreservesPreviouslyCompleteCanonicalModel() async throws {
        let root = temporaryRoot()
        let canonical = try Self.writeModel(model, base: root)
        let before = try Data(contentsOf: canonical.appendingPathComponent("marker"))
        let service = ModelDownloadService(
            testingCatalog: [model], modelDownloadBase: root,
            stagedDownloadOperation: { _, _, _ in throw PreparationError.failedProvider })
        service.startDownload(modelId: model.id)
        await waitUntil { service.lastError != nil }
        XCTAssertNotNil(service.lastError)
        XCTAssertEqual(try Data(contentsOf: canonical.appendingPathComponent("marker")), before)
    }

    func testSuccessfulAcquisitionAtomicallyReplacesOnlyIncompleteCanonicalModel() async throws {
        let root = temporaryRoot()
        let canonical = ModelStorage.whisperModelDirectory(modelID: model.id, base: root)
        try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: canonical.appendingPathComponent("incomplete"))
        let service = ModelDownloadService(
            testingCatalog: [model], modelDownloadBase: root,
            stagedDownloadOperation: { model, base, _ in try Self.writeModel(model, base: base) })
        let snapshot = try await service.prepareModelSnapshot(modelId: model.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: canonical.appendingPathComponent("incomplete").path))
        XCTAssertEqual(try Data(contentsOf: canonical.appendingPathComponent("marker")), Data("original".utf8))
        XCTAssertEqual(try Data(contentsOf: snapshot.directory.appendingPathComponent("marker")), Data("original".utf8))
    }

    func testFailedReadCopyCleansOwnedSnapshotAndPreservesCanonical() async throws {
        let root = temporaryRoot()
        let canonical = try Self.writeModel(model, base: root)
        let service = ModelDownloadService(
            testingCatalog: [model], modelDownloadBase: root,
            stagedDownloadOperation: { _, _, _ in throw PreparationError.unexpectedDownload },
            snapshotCopyOperation: { _, destination in
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                throw PreparationError.failedProvider
            })
        do { _ = try await service.prepareModelSnapshot(modelId: model.id); XCTFail("Expected copy failure") } catch {}
        let readers = try ModelStorage.downloadWorkspace(whisperBase: root).appendingPathComponent("Readers")
        await waitUntil { (try? FileManager.default.contentsOfDirectory(atPath: readers.path).isEmpty) == true }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: readers.path), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: canonical.path))
    }

    func testWhisperLocalConfigurationDisablesSDKAcquisitionAndAutomaticLoading() {
        let directory = temporaryRoot()
        let config = WhisperKitEngine.localConfiguration(directory: directory)
        XCTAssertEqual(config.modelFolder, directory.path)
        XCTAssertEqual(config.tokenizerFolder, directory)
        XCTAssertEqual(config.load, false)
        XCTAssertFalse(config.download)
        XCTAssertFalse(config.useBackgroundDownloadSession)
    }

    /// Without it Whisper ignores the chosen language and answers in English.
    func testWhisperKnowsThatItsModelIsMultilingual() async throws {
        for id in ["openai_whisper-tiny", "openai_whisper-large-v3-v20240930_626MB"] {
            let pipeline = try await WhisperKit(WhisperKitEngine.localConfiguration(directory: temporaryRoot()))
            WhisperKitEngine.setTokenizer(PreparationTokenizer(), modelID: id, in: pipeline)
            XCTAssertNotNil(pipeline.tokenizer)
            XCTAssertTrue(pipeline.textDecoder.isModelMultilingual, id)
        }
    }

    func testWhisperSilenceIsNotText() {
        XCTAssertEqual(WhisperKitEngine.spokenText(["[BLANK_AUDIO]"]), "")
        XCTAssertEqual(WhisperKitEngine.spokenText([" Hola.", "[BLANK_AUDIO] ", "¿Qué tal? "]), "Hola. ¿Qué tal?")
        XCTAssertEqual(WhisperKitEngine.spokenText(["Uno [dos]"]), "Uno [dos]")
    }

    func testCompleteWhisperAndLegacyTokenizerPrepareOfflineAcrossServiceRestart() async throws {
        let root = temporaryRoot()
        var cached = model
        cached.id = "openai_whisper-tiny"
        _ = try Self.writeModel(cached, base: root)
        let legacyTokenizer = root.appendingPathComponent("models/openai/whisper-tiny")
        try FileManager.default.createDirectory(at: legacyTokenizer, withIntermediateDirectories: true)
        try Data("cached tokenizer".utf8).write(to: legacyTokenizer.appendingPathComponent("tokenizer.json"))
        var acquisitionCalls = 0
        var tokenizerCalls = 0
        func service() -> ModelDownloadService {
            let service = ModelDownloadService(testingCatalog: [cached], modelDownloadBase: root)
            service.whisperAssetAcquisitionOverride = { _, _, _ in
                acquisitionCalls += 1
                throw PreparationError.unexpectedDownload
            }
            service.whisperTokenizerPreparationOverride = { variant, base, _ in
                tokenizerCalls += 1
                XCTAssertEqual(variant.description, "tiny")
                let file = base.appendingPathComponent("models/openai/whisper-tiny/tokenizer.json")
                XCTAssertEqual(try Data(contentsOf: file), Data("cached tokenizer".utf8))
                return PreparationTokenizer()
            }
            return service
        }
        let first = try await service().prepareModelSnapshot(modelId: cached.id)
        XCTAssertNotNil(first.whisperTokenizer)
        XCTAssertEqual(acquisitionCalls, 0, "Complete local model must not call Hub model listing/download")
        // The coordinator published a private tokenizer cache; next process no
        // longer depends on the old SDK cache location or in-memory tokenizer.
        try FileManager.default.removeItem(at: legacyTokenizer)
        let restarted = service()
        let second = try await restarted.prepareModelSnapshot(modelId: cached.id)
        XCTAssertNotNil(second.whisperTokenizer)
        XCTAssertEqual(acquisitionCalls, 0)
        XCTAssertEqual(tokenizerCalls, 2)
        XCTAssertTrue(
            restarted.retainedSDKRoots.isEmpty,
            "Reloading a complete local Whisper model with a cached tokenizer must not create retained SDKAttempts"
        )
        let sdkAttempts = try ModelStorage.downloadWorkspace(whisperBase: root).appendingPathComponent("SDKAttempts")
        let leakedAttempts = (try? FileManager.default.contentsOfDirectory(atPath: sdkAttempts.path)) ?? []
        XCTAssertTrue(leakedAttempts.isEmpty, "Cached local Whisper reload must not leak SDKAttempts directories")
    }

    func testReclaimOrphanedArtifactsRemovesPriorSessionDirectoriesAndPreservesActiveSessionAndTokenizers() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let canonical = try Self.writeModel(model, base: root)
        let workspace = try ModelStorage.downloadWorkspace(whisperBase: root)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let leakedReader = workspace.appendingPathComponent("Readers/23E7F9FF-5851-40A7-B4A1-00444085BD70")
        let leakedPub = workspace.appendingPathComponent("Publications/s-old-session-1234")
        let leakedAttempt = workspace.appendingPathComponent("SDKAttempts/s-old-session-5678")
        let tokenizerCache = workspace.appendingPathComponent("Tokenizers/\(model.id)")
        for dir in [leakedReader, leakedPub, leakedAttempt, tokenizerCache] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: dir.appendingPathComponent("file.bin"))
        }

        let service = ModelDownloadService(
            testingCatalog: [model],
            modelDownloadBase: root,
            stagedDownloadOperation: { _, _, _ in throw PreparationError.unexpectedDownload }
        )
        let activeSnapshot = try await service.prepareModelSnapshot(modelId: model.id)

        service.reclaimOrphanedWorkspaceArtifactsSync()

        XCTAssertFalse(FileManager.default.fileExists(atPath: leakedReader.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: leakedPub.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: leakedAttempt.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeSnapshot.directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tokenizerCache.appendingPathComponent("file.bin").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: canonical.path))
    }

    func testCleanupActiveSessionSnapshotsSynchronouslyRemovesCurrentSessionReaders() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try Self.writeModel(model, base: root)
        let workspace = try ModelStorage.downloadWorkspace(whisperBase: root)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let service = ModelDownloadService(
            testingCatalog: [model],
            modelDownloadBase: root,
            stagedDownloadOperation: { _, _, _ in throw PreparationError.unexpectedDownload }
        )
        let snapshot = try await service.prepareModelSnapshot(modelId: model.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshot.directory.path))

        service.cleanupActiveSessionSnapshots()

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: snapshot.directory.path),
            "Termination cleanup must synchronously remove current session read snapshots"
        )
    }

    /// A new path makes macOS prepare the model again, which takes more than ten seconds.
    func testParakeetKeepsTheSameCopyUntilTheModelChangesOrIsDeleted() async throws {
        let root = temporaryRoot()
        let parakeet = AppModel(
            id: "parakeet-test-v3", name: "Test", desc: "Fixture", engine: .parakeet,
            sizeBytes: 1, ramBytes: 1, icon: "waveform", parakeetVersion: "v3")
        let canonical = try XCTUnwrap(ModelStorage.parakeetDirectory(version: "v3", root: root))
        let required = try XCTUnwrap(ModelStorage.parakeetRequiredFiles(version: "v3"))
        func writeModel() throws {
            for bundle in required.bundles {
                let directory = canonical.appendingPathComponent(bundle)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Data("model".utf8).write(to: directory.appendingPathComponent("model.mil"))
            }
            try Data(#"{"0":"a"}"#.utf8).write(to: canonical.appendingPathComponent(required.vocabulary))
        }
        func launch() -> ModelDownloadService {
            ModelDownloadService(
                testingCatalog: [parakeet], modelDownloadBase: root, parakeetModelBase: root,
                stagedDownloadOperation: { _, _, _ in throw PreparationError.unexpectedDownload })
        }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        try writeModel()

        let first = launch()
        var snapshot: ModelReadSnapshot? = try await first.prepareModelSnapshot(modelId: parakeet.id)
        let directory = try XCTUnwrap(snapshot?.directory)
        XCTAssertNotEqual(directory, canonical)
        first.cleanupActiveSessionSnapshots()
        snapshot = nil

        let second = launch()
        second.reclaimOrphanedWorkspaceArtifactsSync()
        snapshot = try await second.prepareModelSnapshot(modelId: parakeet.id)
        XCTAssertEqual(snapshot?.directory.path, directory.path)

        second.deleteModel(modelId: parakeet.id)
        await waitUntil { !exists(canonical) }
        XCTAssertTrue(exists(directory), "Still being read")
        snapshot = nil
        await waitUntil { !exists(directory) }
        XCTAssertFalse(exists(directory))

        try writeModel()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: canonical.path)
        let third = launch()
        let replaced = try await third.prepareModelSnapshot(modelId: parakeet.id).directory
        XCTAssertNotEqual(replaced.path, directory.path)
        third.deleteModel(modelId: parakeet.id)
        await waitUntil { !exists(replaced) }
        XCTAssertFalse(exists(replaced), "Nobody reads it, so deleting the model removes it")
    }

    func testEachParakeetModelUsesItsOwnFiles() throws {
        let root = temporaryRoot()
        let expected: [(id: String, name: String, version: AsrModelVersion)] = [
            ("parakeet-tdt-0.6b-v2", "v2", .v2), ("parakeet-tdt-0.6b-v3", "v3", .v3), ("parakeet-ultra", "ultra", .ultra)
        ]
        for model in expected {
            XCTAssertEqual(ModelStorage.parakeetVersion(modelID: model.id), model.name)
            XCTAssertEqual(ModelStorage.asrVersion(model.name), model.version)
        }
        let folders = expected.compactMap { ModelStorage.parakeetDirectory(version: $0.name, root: root)?.lastPathComponent }
        XCTAssertEqual(folders, ["parakeet-tdt-0.6b-v2", "parakeet-tdt-0.6b-v3", "parakeet-ultra"])
    }

    func testAnotherParakeetModelOnDiskDoesNotMakeUltraReady() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ version: String) throws {
            let directory = try XCTUnwrap(ModelStorage.parakeetDirectory(version: version, root: root))
            let files = try XCTUnwrap(ModelStorage.parakeetRequiredFiles(version: version))
            for name in files.bundles {
                let bundle = directory.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
                try Data([1]).write(to: bundle.appendingPathComponent("weights.bin"))
            }
            try Data("{\"0\":\"hello\"}".utf8).write(to: directory.appendingPathComponent(files.vocabulary))
        }
        let ultra = TranscriptionConfiguration(engine: .parakeet, modelID: "parakeet-ultra")
        XCTAssertEqual(ultra.normalized.modelID, "parakeet-ultra")
        try write("v3")
        XCTAssertFalse(ModelDownloadService.isLocallyReadyForPrewarm(configuration: ultra, whisperBase: root, parakeetBase: root))
        try write("ultra")
        XCTAssertTrue(ModelDownloadService.isLocallyReadyForPrewarm(configuration: ultra, whisperBase: root, parakeetBase: root))
    }

    func testWhisperVariantsWithADateOrASizeKeepTheirTokenizer() {
        let expected: [(String, ModelVariant?)] = [
            ("openai_whisper-tiny", .tiny), ("openai_whisper-small", .small), ("openai_whisper-medium", .medium),
            ("openai_whisper-large-v3", .largev3), ("openai_whisper-large-v3_turbo", .largev3),
            ("openai_whisper-large-v3_947MB", .largev3), ("openai_whisper-large-v3-v20240930_626MB", .largev3),
            ("openai_whisper-unknown", nil)
        ]
        for (id, variant) in expected { XCTAssertEqual(ModelDownloadService.whisperVariant(for: id), variant, id) }
    }

    func testParakeetDownloadShowsItsProgress() {
        func fraction(_ value: Double, _ phase: DownloadPhase) -> Double? {
            ModelDownloadService.parakeetFraction(DownloadProgress(fractionCompleted: value, phase: phase))
        }
        // The library gives the download half of the bar and the preparation the other half.
        XCTAssertEqual(fraction(0.25, .downloading(completedFiles: 1, totalFiles: 20)), 0.5)
        XCTAssertEqual(fraction(0.5, .downloading(completedFiles: 20, totalFiles: 20)), 1)
        XCTAssertNil(fraction(0, .listing))
        XCTAssertNil(fraction(0.5, .downloading(completedFiles: 0, totalFiles: 0)), "Files already there are not progress")
        XCTAssertNil(fraction(0.75, .compiling(modelName: "Encoder")))
    }

    func testParakeetManifestMatchesInt8ComputeConfiguration() {
        for version: AsrModelVersion in [.v2, .v3, .ultra] {
            let manifest = ParakeetEngine.localModelManifest(version: version)
            XCTAssertEqual(
                manifest.map(\.0),
                [
                    ModelNames.ASR.preprocessorFile, ModelNames.ASR.encoderFile,
                    ModelNames.ASR.decoderFile, version == .v2 ? ModelNames.ASR.jointFile : ModelNames.ASR.jointV3File
                ])
            XCTAssertEqual(manifest[0].1, .cpuOnly)
            XCTAssertTrue(manifest.dropFirst().allSatisfy { $0.1 == AsrModels.defaultConfiguration().computeUnits })
        }
    }

    func testParakeetMissingCorruptAssetsFailLocallyWithoutRetryingLoader() throws {
        let root = temporaryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let vocabulary = root.appendingPathComponent(ModelNames.ASR.vocabularyFile)
        var loads = 0
        let load: (URL, MLModelConfiguration) throws -> MLModel = { _, _ in
            loads += 1
            throw PreparationError.corruptModel
        }
        try Data("broken".utf8).write(to: vocabulary)
        XCTAssertThrowsError(try ParakeetEngine.loadLocalModels(directory: root, version: .v3, loader: load))
        XCTAssertEqual(loads, 0)
        try Data("{\"0\":\"token\"}".utf8).write(to: vocabulary)
        XCTAssertThrowsError(try ParakeetEngine.loadLocalModels(directory: root, version: .v3, loader: load))
        XCTAssertEqual(loads, 0)
        for (name, _) in ParakeetEngine.localModelManifest(version: .v3) {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        XCTAssertThrowsError(try ParakeetEngine.loadLocalModels(directory: root, version: .v3, loader: load))
        XCTAssertEqual(loads, 1, "A corrupt CoreML load must not trigger download/retry or deletion")
        XCTAssertTrue(FileManager.default.fileExists(atPath: vocabulary.path))
        try Data("[\"a\",\"b\"]".utf8).write(to: vocabulary)
        XCTAssertEqual(try ParakeetEngine.localVocabulary(at: vocabulary), [0: "a", 1: "b"])
    }

    func testIsLocallyReadyForPrewarmRequiresCompleteLocalAssetsAndSkipsSystemEngines() throws {
        let whisperRoot = temporaryRoot()
        let parakeetRoot = temporaryRoot()
        let workspace = try ModelStorage.downloadWorkspace(whisperBase: whisperRoot)
        defer {
            try? FileManager.default.removeItem(at: whisperRoot)
            try? FileManager.default.removeItem(at: parakeetRoot)
            try? FileManager.default.removeItem(at: workspace)
        }

        XCTAssertFalse(
            ModelDownloadService.isLocallyReadyForPrewarm(
                configuration: TranscriptionConfiguration(engine: .speechAnalyzer, modelID: "openai_whisper-tiny"),
                whisperBase: whisperRoot,
                parakeetBase: parakeetRoot
            ))
        XCTAssertFalse(
            ModelDownloadService.isLocallyReadyForPrewarm(
                configuration: TranscriptionConfiguration(engine: .auto, modelID: "openai_whisper-tiny"),
                whisperBase: whisperRoot,
                parakeetBase: parakeetRoot
            ))

        let parakeetConfig = TranscriptionConfiguration(engine: .parakeet, modelID: "parakeet-tdt-0.6b-v3")
        XCTAssertFalse(
            ModelDownloadService.isLocallyReadyForPrewarm(
                configuration: parakeetConfig,
                whisperBase: whisperRoot,
                parakeetBase: parakeetRoot
            ))
        let parakeetDir = try XCTUnwrap(ModelStorage.parakeetDirectory(version: "v3", root: parakeetRoot))
        try FileManager.default.createDirectory(at: parakeetDir, withIntermediateDirectories: true)
        let required = try XCTUnwrap(ModelStorage.parakeetRequiredFiles(version: "v3"))
        for bundle in required.bundles {
            let bundleDir = parakeetDir.appendingPathComponent(bundle, isDirectory: true)
            try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
            try Data([1]).write(to: bundleDir.appendingPathComponent("weights.bin"))
        }
        try Data("{\"0\":\"hello\"}".utf8).write(to: parakeetDir.appendingPathComponent(required.vocabulary))
        XCTAssertTrue(
            ModelDownloadService.isLocallyReadyForPrewarm(
                configuration: parakeetConfig,
                whisperBase: whisperRoot,
                parakeetBase: parakeetRoot
            ))

        let whisperConfig = TranscriptionConfiguration(engine: .whisperKit, modelID: model.id)
        XCTAssertFalse(
            ModelDownloadService.isLocallyReadyForPrewarm(
                configuration: whisperConfig,
                whisperBase: whisperRoot,
                parakeetBase: parakeetRoot
            ))
        _ = try Self.writeModel(model, base: whisperRoot)
        // Model bundles exist, but without a cached tokenizer.json prewarm must NOT trigger a download.
        XCTAssertFalse(
            ModelDownloadService.isLocallyReadyForPrewarm(
                configuration: whisperConfig,
                whisperBase: whisperRoot,
                parakeetBase: parakeetRoot
            ))
        let tokenizerDir = workspace.appendingPathComponent("Tokenizers/\(model.id)", isDirectory: true)
        try FileManager.default.createDirectory(at: tokenizerDir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: tokenizerDir.appendingPathComponent("tokenizer.json"))
        XCTAssertTrue(
            ModelDownloadService.isLocallyReadyForPrewarm(
                configuration: whisperConfig,
                whisperBase: whisperRoot,
                parakeetBase: parakeetRoot
            ))
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("NuviTests-Preparation-\(UUID().uuidString)")
    }

    private static func writeModel(_ model: AppModel, base: URL) throws -> URL {
        let directory = ModelStorage.whisperModelDirectory(modelID: model.id, base: base)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appendingPathComponent("config.json"))
        try Data("original".utf8).write(to: directory.appendingPathComponent("marker"))
        for name in ["one", "two", "three"] {
            let bundle = directory.appendingPathComponent("\(name).mlmodelc")
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data([1]).write(to: bundle.appendingPathComponent("weights.bin"))
        }
        return directory
    }

    private func waitUntil(_ predicate: () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while !predicate() && Date() < deadline { await Task.yield() }
    }
}

private enum PreparationError: Error { case unexpectedDownload, failedProvider, corruptModel }

private struct PreparationTokenizer: WhisperTokenizer {
    let specialTokens = SpecialTokens(
        endToken: 1, englishToken: 2, noSpeechToken: 3, noTimestampsToken: 4,
        specialTokenBegin: 5, startOfPreviousToken: 6, startOfTranscriptToken: 7, timeTokenBegin: 8,
        transcribeToken: 9, translateToken: 10, whitespaceToken: 11)
    let allLanguageTokens: Set<Int> = []
    func encode(text: String) -> [Int] { [] }
    func decode(tokens: [Int]) -> String { "" }
    func convertTokenToId(_ token: String) -> Int? { nil }
    func convertIdToToken(_ id: Int) -> String? { nil }
    func splitToWordTokens(tokenIds: [Int]) -> (words: [String], wordTokens: [[Int]]) { ([], []) }
}

private actor PreparationSignal {
    private var open = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        if open { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func signal() {
        open = true
        continuation?.resume()
        continuation = nil
    }
}
