import Foundation
import Combine
#if canImport(WhisperKit)
    import WhisperKit
#endif
#if canImport(FluidAudio)
    import FluidAudio
#endif

/// Which transcription backend a catalog model belongs to. The two families
/// download in incompatible ways: WhisperKit pulls a `.zip` from a direct URL,
/// while Parakeet models are fetched and managed internally by FluidAudio.
public enum ModelEngine: String, Codable, Equatable {
    case whisperKit
    case parakeet
}

public struct AppModel: Identifiable, Codable, Equatable {
    public var id: String
    public var name: String
    /// English description.
    public var desc: String
    /// Spanish description; falls back to `desc` when absent.
    public var descEs: String?
    public var engine: ModelEngine
    /// Wrong words per 100 spoken, measured with the same recordings for every model.
    /// Nil when nobody measured it, or it does not know the language.
    public var errorsEs: Double?
    public var errorsEn: Double?
    /// Seconds of speech it transcribes in one second.
    public var speed: Double?
    public var sizeBytes: Int64
    /// Peak memory while transcribing, the Neural Engine's included.
    public var ramBytes: Int64?
    /// How many languages it understands.
    public var languages: Int
    public var icon: String
    /// Direct download URL. Present for WhisperKit models; `nil` for Parakeet,
    /// where FluidAudio owns the download.
    public var downloadUrl: String?
    /// FluidAudio model version ("v2" | "v3" | "ultra"). Only set for Parakeet models.
    public var parakeetVersion: String?
    /// The one to suggest to somebody who does not know which to pick.
    public var recommended: Bool
    /// No longer offered. Whoever downloaded it keeps using it.
    public var retired: Bool

    /// Description in the requested language; English when no Spanish is set.
    public func localizedDesc(spanish: Bool) -> String {
        spanish ? (descEs ?? desc) : desc
    }

    // Backwards-compatible default so older JSON without an `engine` key still
    // decodes as a WhisperKit model.
    enum CodingKeys: String, CodingKey {
        case id, name, desc, descEs, engine, errorsEs, errorsEn, speed, languages, sizeBytes, ramBytes, icon, downloadUrl, parakeetVersion, recommended, retired
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        desc = try c.decode(String.self, forKey: .desc)
        descEs = try c.decodeIfPresent(String.self, forKey: .descEs)
        engine = try c.decodeIfPresent(ModelEngine.self, forKey: .engine) ?? .whisperKit
        errorsEs = try c.decodeIfPresent(Double.self, forKey: .errorsEs)
        errorsEn = try c.decodeIfPresent(Double.self, forKey: .errorsEn)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed)
        languages = try c.decode(Int.self, forKey: .languages)
        sizeBytes = try c.decode(Int64.self, forKey: .sizeBytes)
        ramBytes = try c.decodeIfPresent(Int64.self, forKey: .ramBytes)
        icon = try c.decode(String.self, forKey: .icon)
        downloadUrl = try c.decodeIfPresent(String.self, forKey: .downloadUrl)
        parakeetVersion = try c.decodeIfPresent(String.self, forKey: .parakeetVersion)
        recommended = try c.decodeIfPresent(Bool.self, forKey: .recommended) ?? false
        retired = try c.decodeIfPresent(Bool.self, forKey: .retired) ?? false
    }

    public init(
        id: String, name: String, desc: String, descEs: String? = nil, engine: ModelEngine,
        errorsEs: Double? = nil, errorsEn: Double? = nil, speed: Double? = nil,
        sizeBytes: Int64 = 1, ramBytes: Int64? = nil, languages: Int = 1,
        icon: String = "waveform", downloadUrl: String? = nil, parakeetVersion: String? = nil,
        recommended: Bool = false, retired: Bool = false
    ) {
        self.id = id
        self.name = name
        self.desc = desc
        self.descEs = descEs
        self.engine = engine
        self.errorsEs = errorsEs
        self.errorsEn = errorsEn
        self.speed = speed
        self.sizeBytes = sizeBytes
        self.ramBytes = ramBytes
        self.languages = languages
        self.icon = icon
        self.downloadUrl = downloadUrl
        self.parakeetVersion = parakeetVersion
        self.recommended = recommended
        self.retired = retired
    }
}

@MainActor
public final class ModelDownloadService: NSObject, ObservableObject {
    /// Download progress (0...1).
    @Published public var downloadProgress: [String: Double] = [:]
    /// Parakeet downloads that have not reported how much arrived yet.
    @Published public var indeterminateDownloads: Set<String> = []
    /// Downloads paused by the user. The underlying SDK task is cancelled while
    /// its on-disk cache is retained so a later resume can continue the same
    /// operation.
    @Published public private(set) var pausedDownloads: Set<String> = []
    @Published public var downloadedModels: Set<String> = []
    /// Last user-facing error from a download/unzip failure, or nil.
    @Published public var lastError: String?

    @Published public private(set) var isRefreshingModels = false

    public var catalog: [AppModel] = []
    /// In-flight download tasks, keyed by model id (both engines).
    private final class DownloadAttempt {
        let token: UUID
        var task: Task<Void, Never>?
        #if canImport(WhisperKit)
            var whisperTokenizer: (any WhisperTokenizer)?
        #endif

        init(token: UUID) {
            self.token = token
        }
    }

    /// Sendable bridge for provider progress callbacks. The callback itself
    /// may run off-main, while all ObservableObject state is updated on main.
    private final class DownloadProgressReporter: @unchecked Sendable {
        weak var service: ModelDownloadService?
        let modelId: String
        let token: UUID

        init(service: ModelDownloadService, modelId: String, token: UUID) {
            self.service = service
            self.modelId = modelId
            self.token = token
        }

        func report(_ fraction: Double) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let service = self.service else { return }
                service.updateProgress(modelId: self.modelId, token: self.token, fraction: fraction)
            }
        }
    }

    /// A download operation receives only the model identity and a progress
    /// callback. Keeping the seam at this boundary lets tests suspend and
    /// release a download without touching WhisperKit's network stack.
    internal typealias WhisperDownloadOperation = (
        _ modelId: String,
        _ progress: (Double) -> Void
    ) async throws -> Void
    internal typealias ParakeetDownloadOperation = (_ version: String) async throws -> Void

    private var downloadTasks: [String: DownloadAttempt] = [:]
    /// A resume is serialized behind the cancelled provider task. Keeping this
    /// set separate from `pausedDownloads` prevents repeated taps from queuing
    /// multiple operations against the same on-disk cache.
    private var pendingResumes: Set<String> = []
    private let whisperDownloadOperation: WhisperDownloadOperation?
    private let parakeetDownloadOperation: ParakeetDownloadOperation?
    private let modelDownloadBaseOverride: URL?
    private var endingDownloads: Set<String> = []
    private var queuedStarts: Set<String> = []
    private var deletionTasks: [String: Task<Void, Never>] = [:]
    private var readCopyTasks: [String: (token: UUID, task: Task<ModelReadSnapshot, Error>)] = [:]
    private final class WeakSnapshot {
        weak var value: ModelReadSnapshot?
        init(_ value: ModelReadSnapshot) { self.value = value }
    }
    private var readSnapshots: [String: WeakSnapshot] = [:]
    private var modelRevisions: [String: Int] = [:]
    /// Unique prefix for transient workspace directories owned by this process.
    /// Startup reclamation removes only entries from prior processes that do not
    /// share this prefix, eliminating any race with concurrent downloads/readers.
    internal let sessionPrefix = "s-\(UUID().uuidString)-"
    /// Retained because SDK cancellation does not expose joinable child I/O.
    /// These roots are never re-used, published, scanned, or auto-deleted
    /// within the current process; subsequent launches reclaim them safely.
    private(set) var retainedSDKRoots: [URL] = []
    #if canImport(WhisperKit)
        private var whisperTokenizers: [String: any WhisperTokenizer] = [:]
        internal var whisperAssetAcquisitionOverride: StagedDownloadOperation?
        internal var whisperTokenizerPreparationOverride: ((ModelVariant, URL, [URL]) async throws -> any WhisperTokenizer)?
    #endif
    private var inventoryGeneration = 0
    private var inventoryTask: Task<Void, Never>?
    private let parakeetModelBaseOverride: URL?
    internal typealias StagedDownloadOperation = (AppModel, URL, (Double) -> Void) async throws -> URL
    private let snapshotCopyOperation: (@Sendable (URL, URL) throws -> Void)?
    private let stagedDownloadOperation: StagedDownloadOperation?
    private let deletionOperation: ((String) async throws -> Void)?
    private let inventoryOperation: (@Sendable () -> Set<String>)?

    public static let shared = ModelDownloadService()

    private override init() {
        whisperDownloadOperation = nil
        parakeetDownloadOperation = nil
        modelDownloadBaseOverride = nil
        inventoryOperation = nil
        parakeetModelBaseOverride = nil
        deletionOperation = nil
        stagedDownloadOperation = nil
        snapshotCopyOperation = nil
        super.init()
        loadCatalog()
        refreshDownloadedModels()
    }

    /// Test-only initializer. Production uses the shared instance above so
    /// the real WhisperKit and FluidAudio operations remain the default.
    internal init(
        testingCatalog: [AppModel],
        whisperDownloadOperation: WhisperDownloadOperation? = nil,
        parakeetDownloadOperation: ParakeetDownloadOperation? = nil,
        modelDownloadBase: URL? = nil,
        inventoryOperation: (@Sendable () -> Set<String>)? = nil,
        parakeetModelBase: URL? = nil,
        deletionOperation: ((String) async throws -> Void)? = nil,
        stagedDownloadOperation: StagedDownloadOperation? = nil,
        snapshotCopyOperation: (@Sendable (URL, URL) throws -> Void)? = nil
    ) {
        self.whisperDownloadOperation = whisperDownloadOperation
        self.parakeetDownloadOperation = parakeetDownloadOperation
        self.modelDownloadBaseOverride =
            modelDownloadBase ?? FileManager.default.temporaryDirectory.appendingPathComponent("nuvi-test-models-\(UUID().uuidString)")
        self.parakeetModelBaseOverride = parakeetModelBase ?? self.modelDownloadBaseOverride
        self.deletionOperation = deletionOperation
        self.stagedDownloadOperation = stagedDownloadOperation
        self.snapshotCopyOperation = snapshotCopyOperation
        self.inventoryOperation = inventoryOperation
        super.init()
        catalog = testingCatalog
    }

    public func loadCatalog() {
        guard let url = Self.catalogURL() else {
            NuviLog.write("Nuvi: ModelsCatalog.json not found in any known location")
            return
        }
        do {
            let data = try Data(contentsOf: url)
            self.catalog = try JSONDecoder().decode([AppModel].self, from: data)
        } catch {
            NuviLog.write("Nuvi: Failed to load models catalog: \(error.localizedDescription)")
        }
    }

    /// Resolves the bundled catalog robustly.
    ///
    /// SPM's generated `Bundle.module` accessor only looks at
    /// `Bundle.main.bundleURL/Nuvi_Nuvi.bundle` and a hardcoded `.build/...`
    /// path — neither matches where the packaged `.app` actually stores the
    /// resource bundle (`Contents/Resources/Nuvi_Nuvi.bundle`). So we search the
    /// real locations first and only fall back to `Bundle.module` (which can
    /// `fatalError`) when nothing else worked — e.g. under `swift test`.
    private static func catalogURL() -> URL? {
        let name = "ModelsCatalog"
        let ext = "json"

        // 1. Loose copy directly in the app's Resources (most robust).
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            return url
        }
        // 2. Inside the SPM resource bundle copied into Contents/Resources.
        if let resources = Bundle.main.resourceURL {
            let nested = resources.appendingPathComponent("Nuvi_Nuvi.bundle")
            if let bundle = Bundle(url: nested),
                let url = bundle.url(forResource: name, withExtension: ext)
            {
                return url
            }
        }
        // 3. SPM module bundle — works under `swift test` / `swift run`.
        if let url = Bundle.module.url(forResource: name, withExtension: ext) {
            return url
        }
        return nil
    }

    public func refreshDownloadedModels() {
        inventoryGeneration += 1
        let generation = inventoryGeneration
        inventoryTask?.cancel()
        isRefreshingModels = true
        let catalog = catalog
        let base = modelDownloadBaseOverride
        let parakeetBase = parakeetModelBaseOverride
        let operation = inventoryOperation
        inventoryTask = Task.detached(priority: .utility) { [weak self] in
            let downloaded: Set<String>
            if let operation {
                downloaded = operation()
            } else {
                let whisperBase = base ?? (try? ModelStorage.whisperKitBase(create: false))
                var available = Self.downloadedWhisperVariants(
                    base: whisperBase,
                    knownVariants: Set(catalog.filter { $0.engine == .whisperKit }.map(\.id)))
                for model in catalog where model.engine == .parakeet && !Task.isCancelled {
                    if Self.isCompleteParakeetModel(version: model.parakeetVersion ?? "v3", root: parakeetBase) {
                        available.insert(model.id)
                    }
                }
                downloaded = available
            }
            guard !Task.isCancelled else { return }
            await self?.publishInventory(downloaded, generation: generation)
        }
    }

    private func publishInventory(_ downloaded: Set<String>, generation: Int) {
        guard generation == inventoryGeneration else { return }
        // An active writer may have produced a temporarily complete-looking
        // directory. Only publish cache state once ownership is released.
        downloadedModels = downloaded.subtracting(downloadTasks.keys).subtracting(deletionTasks.keys)
        isRefreshingModels = false
        inventoryTask = nil
    }

    private func invalidateInventory() {
        inventoryGeneration += 1
        inventoryTask?.cancel()
        inventoryTask = nil
        isRefreshingModels = false
    }

    private nonisolated static func isCompleteParakeetModel(version: String, root: URL?) -> Bool {
        guard let directory = ModelStorage.parakeetDirectory(version: version, root: root),
            let required = ModelStorage.parakeetRequiredFiles(version: version),
            required.bundles.allSatisfy({ containsNonEmptyRegularFile(in: directory.appendingPathComponent($0)) }),
            let data = try? Data(contentsOf: directory.appendingPathComponent(required.vocabulary)),
            let vocabulary = try? JSONSerialization.jsonObject(with: data)
        else { return false }
        return (vocabulary as? [String: Any])?.isEmpty == false || (vocabulary as? [Any])?.isEmpty == false
    }

    private nonisolated static func downloadedWhisperVariants(base: URL?, knownVariants: Set<String>) -> Set<String> {
        var variants = Set<String>()
        guard let base,
            let enumerator = FileManager.default.enumerator(
                at: base, includingPropertiesForKeys: nil)
        else { return variants }
        for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "config.json" {
            if Task.isCancelled { break }
            let modelDirectory = fileURL.deletingLastPathComponent()
            let variant = modelDirectory.lastPathComponent
            guard knownVariants.contains(variant), isCompleteWhisperModel(at: modelDirectory) else {
                continue
            }
            variants.insert(variant)
        }
        return variants
    }

    /// WhisperKit considers a model usable only when its metadata and all of
    /// its CoreML bundles are present. A config file can be written before the
    /// model bundles finish downloading, so it is not a completion marker by
    /// itself. Bundle names are intentionally not hardcoded here: the current
    /// WhisperKit layout contains three `.mlmodelc` bundles, while future
    /// releases may use `.mlpackage` bundles instead.
    private nonisolated static func isCompleteWhisperModel(at directory: URL) -> Bool {
        let configURL = directory.appendingPathComponent("config.json")
        guard hasNonEmptyRegularFile(at: configURL),
            let configData = try? Data(contentsOf: configURL),
            (try? JSONSerialization.jsonObject(with: configData)) != nil
        else {
            return false
        }

        let coreMLBundles =
            (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ))?.filter { url in
                let extensionName = url.pathExtension.lowercased()
                return extensionName == "mlmodelc" || extensionName == "mlpackage"
            } ?? []

        // WhisperKit's standard pipeline requires feature extraction, audio
        // encoding, and text decoding bundles. Requiring three non-empty
        // bundles rejects config-only and partially downloaded cache folders
        // without depending on brittle model filenames.
        guard coreMLBundles.count >= 3 else { return false }
        return coreMLBundles.allSatisfy { containsNonEmptyRegularFile(in: $0) }
    }

    private nonisolated static func hasNonEmptyRegularFile(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true
        else {
            return false
        }
        return (values.fileSize ?? 0) > 0
    }

    private nonisolated static func containsNonEmptyRegularFile(in directory: URL) -> Bool {
        guard
            let enumerator = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return false
        }

        for case let fileURL as URL in enumerator {
            if hasNonEmptyRegularFile(at: fileURL) {
                return true
            }
        }
        return false
    }

    public func startDownload(modelId: String) {
        guard let model = catalog.first(where: { $0.id == modelId }) else { return }
        if endingDownloads.contains(modelId) || deletionTasks[modelId] != nil {
            queuedStarts.insert(modelId)
            downloadProgress[modelId] = 0.01
            return
        }
        invalidateInventory()
        switch model.engine {
        case .whisperKit:
            startWhisperDownload(model)
        case .parakeet:
            startParakeetDownload(model)
        }
    }

    private func startWhisperDownload(_ model: AppModel) {
        let modelId = model.id
        guard downloadTasks[modelId] == nil else { return }
        let token = UUID()
        let attempt = DownloadAttempt(token: token)
        downloadTasks[modelId] = attempt

        DispatchQueue.main.async {
            guard self.isCurrentAttempt(modelId: modelId, token: token),
                !self.pausedDownloads.contains(modelId),
                !self.endingDownloads.contains(modelId)
            else { return }
            if self.downloadProgress[modelId] == nil {
                self.downloadProgress[modelId] = 0.01 // Mark start
            }
        }

        // Strong capture is fine: this is the shared singleton, which lives for
        // the whole app, so there is no meaningful retain cycle to break.
        let progressReporter = DownloadProgressReporter(service: self, modelId: modelId, token: token)
        let task = Task {
            do {
                try Task.checkCancellation()
                if let operation = self.whisperDownloadOperation {
                    try await operation(modelId, progressReporter.report)
                } else {
                    try await self.downloadAndPublish(model: model, token: token, progress: progressReporter.report)
                }
                // A provider may ignore cancellation and return normally. The
                // token guard below prevents that stale attempt from completing
                // a restarted download.
                await MainActor.run {
                    self.completeDownload(modelId: modelId, token: token)
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.cancelledDownload(modelId: modelId, token: token)
                }
            } catch {
                let wasCancelled = Task.isCancelled
                await MainActor.run {
                    if wasCancelled {
                        self.cancelledDownload(modelId: modelId, token: token)
                    } else {
                        self.failDownload(
                            modelId: modelId,
                            token: token,
                            message: tr(
                                "Could not download \(model.name): \(error.localizedDescription)",
                                "No se pudo descargar \(model.name): \(error.localizedDescription)"
                            )
                        )
                    }
                }
            }
        }
        attempt.task = task
    }

    private func startParakeetDownload(_ model: AppModel) {
        let modelId = model.id
        guard downloadTasks[modelId] == nil else { return }
        let token = UUID()
        let attempt = DownloadAttempt(token: token)
        downloadTasks[modelId] = attempt

        DispatchQueue.main.async {
            guard self.isCurrentAttempt(modelId: modelId, token: token),
                !self.pausedDownloads.contains(modelId),
                !self.endingDownloads.contains(modelId)
            else { return }
            self.indeterminateDownloads.insert(modelId)
        }

        let progressReporter = DownloadProgressReporter(service: self, modelId: modelId, token: token)
        let task = Task {
            do {
                try Task.checkCancellation()
                if let operation = self.parakeetDownloadOperation {
                    try await operation(model.parakeetVersion ?? "v3")
                } else {
                    try await self.downloadAndPublish(model: model, token: token, progress: progressReporter.report)
                }
                await MainActor.run {
                    self.completeParakeetDownload(modelId: modelId, token: token)
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.cancelledDownload(modelId: modelId, token: token)
                }
            } catch {
                let wasCancelled = Task.isCancelled
                await MainActor.run {
                    if wasCancelled {
                        self.cancelledDownload(modelId: modelId, token: token)
                    } else {
                        self.failDownload(
                            modelId: modelId,
                            token: token,
                            message: tr(
                                "Could not download \(model.name): \(error.localizedDescription)",
                                "No se pudo descargar \(model.name): \(error.localizedDescription)"
                            )
                        )
                    }
                }
            }
        }
        attempt.task = task
    }

    private func canonicalDirectory(for model: AppModel) throws -> URL {
        switch model.engine {
        case .whisperKit:
            return ModelStorage.whisperModelDirectory(modelID: model.id, base: try modelDownloadBase())
        case .parakeet:
            guard let directory = ModelStorage.parakeetDirectory(version: model.parakeetVersion ?? "v3", root: parakeetModelBaseOverride) else {
                throw DownloadServiceError.fluidAudioUnavailable
            }
            return directory
        }
    }

    private nonisolated static func isComplete(_ model: AppModel, directory: URL) -> Bool {
        switch model.engine {
        case .whisperKit: return isCompleteWhisperModel(at: directory)
        case .parakeet:
            return isCompleteParakeetModel(version: model.parakeetVersion ?? "v3", root: directory.deletingLastPathComponent())
        }
    }

    /// Returns `true` only when the configured local engine already has every
    /// required model bundle (and, for WhisperKit, a cached `tokenizer.json`)
    /// on disk. Startup pre-warming checks this first so launching Nuvi never
    /// triggers an unexpected download or Speech Recognition permission prompt.
    nonisolated static func isLocallyReadyForPrewarm(
        configuration: TranscriptionConfiguration,
        whisperBase: URL? = nil,
        parakeetBase: URL? = nil
    ) -> Bool {
        let normalized = configuration.normalized
        switch normalized.engine {
        case .auto, .speechAnalyzer:
            return false
        case .parakeet:
            let version = ModelStorage.parakeetVersion(modelID: normalized.modelID)
            return isCompleteParakeetModel(version: version, root: parakeetBase)
        case .whisperKit:
            guard let resolvedWhisperBase = whisperBase ?? (try? ModelStorage.whisperKitBase(create: false)) else {
                return false
            }
            let canonical = ModelStorage.whisperModelDirectory(modelID: normalized.modelID, base: resolvedWhisperBase)
            guard isCompleteWhisperModel(at: canonical),
                let workspace = try? ModelStorage.downloadWorkspace(whisperBase: whisperBase)
            else {
                return false
            }
            var tokenizerCandidates: [URL] = [
                workspace.appendingPathComponent("Tokenizers/\(normalized.modelID)"),
                canonical
            ]
            #if canImport(WhisperKit)
                if let variant = whisperVariant(for: normalized.modelID) {
                    let relative = "models/" + ("openai/whisper-" + variant.description)
                    tokenizerCandidates.append(resolvedWhisperBase.appendingPathComponent(relative))
                }
            #endif
            return tokenizerCandidates.contains { directory in
                hasNonEmptyRegularFile(at: directory.appendingPathComponent("tokenizer.json"))
            }
        }
    }

    private func downloadAndPublish(model: AppModel, token: UUID, progress: @escaping @Sendable (Double) -> Void) async throws {
        let workspace = try ModelStorage.downloadWorkspace(whisperBase: modelDownloadBaseOverride)
        let providerRoot = workspace.appendingPathComponent("SDKAttempts/\(sessionPrefix)\(token.uuidString)")
        let publicationRoot = workspace.appendingPathComponent("Publications/\(sessionPrefix)\(token.uuidString)")
        let canonical = try canonicalDirectory(for: model)
        let tokenizerCache = workspace.appendingPathComponent("Tokenizers/\(model.id)")
        let tokenizerPublication = publicationRoot.appendingPathComponent("tokenizer-cache")
        let whisperBase = modelDownloadBaseOverride
        retainedSDKRoots.append(providerRoot)
        // Seed only a COPY. Reusing a cancelled generation's root or moving its
        // files would allow late file handles to mutate a new published model.
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: providerRoot, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: providerRoot.path)
            if Self.isComplete(model, directory: canonical) {
                let seed =
                    model.engine == .whisperKit
                    ? ModelStorage.whisperModelDirectory(modelID: model.id, base: providerRoot)
                    : ModelStorage.parakeetDirectory(version: model.parakeetVersion ?? "v3", root: providerRoot)!
                try FileManager.default.createDirectory(at: seed.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: canonical, to: seed)
            }
            #if canImport(WhisperKit)
                if model.engine == .whisperKit, let variant = Self.whisperVariant(for: model.id) {
                    let relative = "models/" + ("openai/whisper-" + variant.description)
                    let legacy = (try whisperBase ?? ModelStorage.whisperKitBase(create: false)).appendingPathComponent(relative)
                    let source = FileManager.default.fileExists(atPath: tokenizerCache.appendingPathComponent("tokenizer.json").path) ? tokenizerCache : legacy
                    if FileManager.default.fileExists(atPath: source.path) {
                        let target = providerRoot.appendingPathComponent(relative)
                        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try FileManager.default.copyItem(at: source, to: target)
                    }
                }
            #endif
        }.value
        try Task.checkCancellation()
        let downloaded: URL
        if let stagedDownloadOperation {
            downloaded = try await stagedDownloadOperation(model, providerRoot, progress)
        } else {
            switch model.engine {
            case .whisperKit:
                #if canImport(WhisperKit)
                    let seed = ModelStorage.whisperModelDirectory(modelID: model.id, base: providerRoot)
                    let hasSeed = await Task.detached(priority: .utility) { Self.isCompleteWhisperModel(at: seed) }.value
                    if hasSeed {
                        downloaded = seed
                    } else if let operation = whisperAssetAcquisitionOverride {
                        downloaded = try await operation(model, providerRoot, progress)
                    } else {
                        downloaded = try await WhisperKit.download(
                            variant: model.id, downloadBase: providerRoot,
                            progressCallback: { progress($0.fractionCompleted) })
                    }
                    // download:false does not disable tokenizer fallback. Acquire
                    // here, using copied local assets first; any SDK writes remain
                    // in this generation's root, never canonical/read snapshots.
                    guard let variant = Self.whisperVariant(for: model.id) else { throw DownloadServiceError.invalidModel }
                    let tokenizer: any WhisperTokenizer
                    if let operation = whisperTokenizerPreparationOverride {
                        tokenizer = try await operation(variant, providerRoot, [downloaded])
                    } else {
                        tokenizer = try await ModelUtilities.loadTokenizer(
                            for: variant, tokenizerFolder: providerRoot,
                            additionalSearchPaths: [downloaded])
                    }
                    downloadTasks[model.id]?.whisperTokenizer = tokenizer
                #else
                    throw DownloadServiceError.whisperKitUnavailable
                #endif
            case .parakeet:
                #if canImport(FluidAudio)
                    downloaded = ModelStorage.parakeetDirectory(version: model.parakeetVersion ?? "v3", root: providerRoot)!
                    _ = try await AsrModels.downloadAndLoad(
                        to: downloaded, version: ModelStorage.asrVersion(model.parakeetVersion ?? "v3"),
                        progressHandler: { update in Self.parakeetFraction(update).map(progress) })
                #else
                    throw DownloadServiceError.fluidAudioUnavailable
                #endif
            }
        }
        try Task.checkCancellation()
        guard isCurrentAttempt(modelId: model.id, token: token), !pausedDownloads.contains(model.id), !endingDownloads.contains(model.id) else {
            throw CancellationError()
        }
        let snapshot = publicationRoot.appendingPathComponent(canonical.lastPathComponent)
        defer {
            // This is our private copy, not the SDK's unjoinable writable root.
            Task.detached(priority: .utility) {
                if FileManager.default.fileExists(atPath: publicationRoot.path) {
                    try? FileManager.default.removeItem(at: publicationRoot)
                }
            }
        }
        let keepExisting = try await Task.detached(priority: .utility) {
            let prefix = providerRoot.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            guard downloaded.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(prefix) else {
                throw DownloadServiceError.invalidModel
            }
            try FileManager.default.createDirectory(at: publicationRoot, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: downloaded, to: snapshot)
            #if canImport(WhisperKit)
                if model.engine == .whisperKit, let variant = Self.whisperVariant(for: model.id) {
                    let hub = providerRoot.appendingPathComponent("models/" + ("openai/whisper-" + variant.description))
                    let source = FileManager.default.fileExists(atPath: hub.appendingPathComponent("tokenizer.json").path) ? hub : downloaded
                    if FileManager.default.fileExists(atPath: source.appendingPathComponent("tokenizer.json").path) {
                        try FileManager.default.createDirectory(at: tokenizerPublication, withIntermediateDirectories: true)
                        for name in ["tokenizer.json", "tokenizer_config.json", "config.json", "special_tokens_map.json", "added_tokens.json"] {
                            let file = source.appendingPathComponent(name)
                            if FileManager.default.fileExists(atPath: file.path) {
                                try FileManager.default.copyItem(at: file, to: tokenizerPublication.appendingPathComponent(name))
                            }
                        }
                    }
                }
            #endif
            guard Self.isComplete(model, directory: snapshot) else { throw DownloadServiceError.invalidModel }
            return Self.isComplete(model, directory: canonical)
        }.value
        try Task.checkCancellation()
        guard isCurrentAttempt(modelId: model.id, token: token), !pausedDownloads.contains(model.id), !endingDownloads.contains(model.id) else {
            throw CancellationError()
        }
        // No await between the generation check and commit. Keep an existing
        // complete cache rather than overwriting it during a redundant download.
        if !keepExisting { try ModelStorage.publishSnapshot(snapshot, to: canonical) }
        if FileManager.default.fileExists(atPath: tokenizerPublication.path) {
            try ModelStorage.publishSnapshot(tokenizerPublication, to: tokenizerCache)
        }
        #if canImport(WhisperKit)
            if let tokenizer = downloadTasks[model.id]?.whisperTokenizer { whisperTokenizers[model.id] = tokenizer }
        #endif
    }

    #if canImport(WhisperKit)
        /// The id may add a date or a size to the variant: "large-v3-v20240930_626MB".
        nonisolated static func whisperVariant(for modelID: String) -> ModelVariant? {
            let name = modelID.replacingOccurrences(of: "openai_whisper-", with: "")
            return ModelVariant.allCases
                .filter { name == $0.description || name.hasPrefix($0.description + "-") || name.hasPrefix($0.description + "_") }
                .max { $0.description.count < $1.description.count }
        }
    #endif

    #if canImport(FluidAudio)
        /// How much of the files arrived; nil while there is nothing to count.
        nonisolated static func parakeetFraction(_ update: DownloadProgress) -> Double? {
            // FluidAudio gives the download the first half of its progress.
            guard case .downloading(_, let files) = update.phase, files > 0 else { return nil }
            return min(1, update.fractionCompleted * 2)
        }
    #endif

    /// Automatic engine acquisition uses exactly the UI download coordinator.
    /// Readers receive an owned copy, so deleting canonical files cannot break
    /// an already-loaded CoreML pipeline or race its lazy file reads.
    func prepareModelSnapshot(modelId: String) async throws -> ModelReadSnapshot {
        guard let model = catalog.first(where: { $0.id == modelId }) else { throw DownloadServiceError.invalidModel }
        let revision = modelRevisions[modelId, default: 0]
        guard deletionTasks[modelId] == nil else { throw CancellationError() }
        if let cached = readSnapshots[modelId]?.value { return cached }
        let canonical = try canonicalDirectory(for: model)
        var ready = await Task.detached(priority: .utility) { Self.isComplete(model, directory: canonical) }.value
        #if canImport(WhisperKit)
            if ready, model.engine == .whisperKit, stagedDownloadOperation == nil, whisperTokenizers[modelId] == nil {
                if let cachedTokenizer = try await loadCachedWhisperTokenizer(for: model, canonical: canonical) {
                    try Task.checkCancellation()
                    guard modelRevisions[modelId, default: 0] == revision else { throw CancellationError() }
                    whisperTokenizers[modelId] = cachedTokenizer
                } else {
                    ready = false
                }
            }
        #endif
        try Task.checkCancellation()
        guard modelRevisions[modelId, default: 0] == revision else { throw CancellationError() }
        if !ready {
            guard !pausedDownloads.contains(modelId) else { throw DownloadServiceError.pausedModel }
            startDownload(modelId: modelId)
            // At most one queued restart exists per model; wait for whichever
            // generation currently owns acquisition rather than bypassing it.
            while let task = downloadTasks[modelId]?.task {
                await task.value
                try Task.checkCancellation()
                guard !pausedDownloads.contains(modelId) else { throw DownloadServiceError.pausedModel }
                guard modelRevisions[modelId, default: 0] == revision else { throw CancellationError() }
                if endingDownloads.contains(modelId) { await Task.yield() }
            }
        }
        guard modelRevisions[modelId, default: 0] == revision, deletionTasks[modelId] == nil else { throw CancellationError() }
        if let cached = readSnapshots[modelId]?.value { return cached }
        let read: (token: UUID, task: Task<ModelReadSnapshot, Error>)
        if let existing = readCopyTasks[modelId] {
            read = existing
        } else {
            let readers = try ModelStorage.downloadWorkspace(whisperBase: modelDownloadBaseOverride)
                .appendingPathComponent("Readers")
            let root = readers.appendingPathComponent("\(sessionPrefix)\(UUID().uuidString)")
            let copy = snapshotCopyOperation
            let lasting = Self.lastingReaderName(for: model, canonical: canonical).map(readers.appendingPathComponent)
            let task = Task.detached(priority: .userInitiated) {
                if let lasting {
                    let directory = lasting.appendingPathComponent(canonical.lastPathComponent)
                    if !Self.isComplete(model, directory: directory) {
                        // Complete or absent: the copy gets its lasting name in one step.
                        defer { try? FileManager.default.removeItem(at: root) } // only there after a failure
                        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                        try (copy ?? FileManager.default.copyItem)(canonical, root.appendingPathComponent(canonical.lastPathComponent))
                        if FileManager.default.fileExists(atPath: lasting.path) { try FileManager.default.removeItem(at: lasting) }
                        try FileManager.default.moveItem(at: root, to: lasting)
                    }
                    guard Self.isComplete(model, directory: directory) else { throw DownloadServiceError.invalidModel }
                    return ModelReadSnapshot(directory: directory, ownedRoot: lasting, outlivesSession: true)
                }
                let directory = root.appendingPathComponent(canonical.lastPathComponent)
                let snapshot = ModelReadSnapshot(directory: directory, ownedRoot: root)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                if let copy { try copy(canonical, directory) } else { try FileManager.default.copyItem(at: canonical, to: directory) }
                guard Self.isComplete(model, directory: directory) else { throw DownloadServiceError.invalidModel }
                return snapshot
            }
            read = (UUID(), task)
            readCopyTasks[modelId] = read
        }
        do {
            let snapshot = try await read.task.value
            if readCopyTasks[modelId]?.token == read.token { readCopyTasks.removeValue(forKey: modelId) }
            try Task.checkCancellation()
            guard modelRevisions[modelId, default: 0] == revision else { throw CancellationError() }
            #if canImport(WhisperKit)
                snapshot.whisperTokenizer = whisperTokenizers[modelId]
            #endif
            readSnapshots[modelId] = WeakSnapshot(snapshot)
            return snapshot
        } catch {
            if readCopyTasks[modelId]?.token == read.token { readCopyTasks.removeValue(forKey: modelId) }
            throw error
        }
    }

    /// macOS prepares a model for the Neural Engine once per path, and Parakeet's encoder
    /// needs more than ten seconds. Its copy keeps the same path until the model changes.
    private nonisolated static func lastingReaderName(for model: AppModel, canonical: URL) -> String? {
        guard model.engine == .parakeet,
            let attributes = try? FileManager.default.attributesOfItem(atPath: canonical.path),
            let file = attributes[.systemFileNumber] as? Int,
            let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return "\(model.id)-\(file)-\(Int(modified.timeIntervalSince1970))"
    }

    private func lastingReader(for model: AppModel) -> URL? {
        guard let canonical = try? canonicalDirectory(for: model),
            let name = Self.lastingReaderName(for: model, canonical: canonical),
            let workspace = try? ModelStorage.downloadWorkspace(whisperBase: modelDownloadBaseOverride)
        else { return nil }
        return workspace.appendingPathComponent("Readers/\(name)")
    }

    private func lastingReaderNames() -> Set<String> {
        Set(
            catalog.compactMap { model in
                (try? canonicalDirectory(for: model)).flatMap { Self.lastingReaderName(for: model, canonical: $0) }
            })
    }

    private enum DownloadServiceError: LocalizedError {
        case whisperKitUnavailable
        case fluidAudioUnavailable
        case invalidModel
        case pausedModel

        var errorDescription: String? {
            switch self {
            case .invalidModel:
                return trLocalized(
                    "Model files are missing or invalid. Delete and download this model again in Settings.",
                    "Los archivos del modelo faltan o no son válidos. Elimina y vuelve a descargar este modelo en Configuración."
                )
            case .pausedModel:
                return trLocalized(
                    "Model download is paused. Resume it in Settings before dictating.",
                    "La descarga del modelo está en pausa. Reanúdala en Configuración antes de dictar."
                )
            case .whisperKitUnavailable:
                return trLocalized(
                    "WhisperKit is not available in this build.",
                    "WhisperKit no está disponible en esta compilación."
                )
            case .fluidAudioUnavailable:
                return trLocalized(
                    "FluidAudio is not available in this build.",
                    "FluidAudio no está disponible en esta compilación."
                )
            }
        }
    }

    private func isCurrentAttempt(modelId: String, token: UUID) -> Bool {
        downloadTasks[modelId]?.token == token
    }

    /// Exposes only the current-attempt bit to deterministic unit tests; the
    /// UI continues to derive its state from the published collections.
    internal func isDownloadActive(modelId: String) -> Bool {
        queuedStarts.contains(modelId) || (downloadTasks[modelId] != nil && !pausedDownloads.contains(modelId) && !endingDownloads.contains(modelId))
    }

    /// Returns whether the model has a paused download that can be resumed.
    public func isDownloadPaused(modelId: String) -> Bool {
        pausedDownloads.contains(modelId) && downloadTasks[modelId] != nil
    }

    private func updateProgress(modelId: String, token: UUID, fraction: Double) {
        guard isCurrentAttempt(modelId: modelId, token: token),
            !pausedDownloads.contains(modelId), !endingDownloads.contains(modelId)
        else { return }
        indeterminateDownloads.remove(modelId)
        downloadProgress[modelId] = fraction
    }

    private func completeDownload(modelId: String, token: UUID) {
        guard !pausedDownloads.contains(modelId), !endingDownloads.contains(modelId) else { return }
        guard finishDownload(modelId: modelId, token: token) else { return }
        refreshDownloadedModels()
    }

    private func completeParakeetDownload(modelId: String, token: UUID) {
        guard isCurrentAttempt(modelId: modelId, token: token),
            !pausedDownloads.contains(modelId), !endingDownloads.contains(modelId)
        else { return }
        guard finishDownload(modelId: modelId, token: token) else { return }
        refreshDownloadedModels()
    }

    private func failDownload(modelId: String, token: UUID, message: String) {
        guard isCurrentAttempt(modelId: modelId, token: token),
            !pausedDownloads.contains(modelId), !endingDownloads.contains(modelId)
        else { return }
        lastError = message
        finishDownload(modelId: modelId, token: token)
    }

    private func cancelledDownload(modelId: String, token: UUID) {
        // Cancellation is an expected user action, not a user-facing error.
        // A paused attempt remains owned by the service so a resume can create
        // a fresh generation without losing the provider's partial cache.
        guard !pausedDownloads.contains(modelId), !endingDownloads.contains(modelId) else { return }
        _ = finishDownload(modelId: modelId, token: token)
    }

    @discardableResult
    private func finishDownload(modelId: String, token: UUID) -> Bool {
        guard isCurrentAttempt(modelId: modelId, token: token) else { return false }
        downloadProgress.removeValue(forKey: modelId)
        indeterminateDownloads.remove(modelId)
        pendingResumes.remove(modelId)
        pausedDownloads.remove(modelId)
        downloadTasks.removeValue(forKey: modelId)
        return true
    }

    /// Pauses a download without deleting or resetting the provider's cache.
    /// The cancelled task is deliberately left behind until its callbacks have
    /// drained; resume replaces its UUID generation before starting again.
    public func pauseDownload(modelId: String) {
        guard let attempt = downloadTasks[modelId],
            !pausedDownloads.contains(modelId),
            !endingDownloads.contains(modelId),
            attempt.task != nil
        else { return }

        pausedDownloads.insert(modelId)
        indeterminateDownloads.remove(modelId)
        attempt.task?.cancel()
    }

    /// Resumes a paused download using the same catalog operation. A new UUID
    /// generation makes every callback from the cancelled task stale, while
    /// WhisperKit/FluidAudio reuse whatever partial files remain in their cache.
    public func resumeDownload(modelId: String) {
        guard pausedDownloads.contains(modelId),
            !pendingResumes.contains(modelId),
            let model = catalog.first(where: { $0.id == modelId }),
            let attempt = downloadTasks[modelId]
        else { return }

        pendingResumes.insert(modelId)
        let token = attempt.token
        let cancelledTask = attempt.task
        cancelledTask?.cancel()

        // Retain ownership until the provider call returns. Cancellation is a
        // request, not proof that its file-writing operation has completed.
        Task { @MainActor [weak self] in
            if let cancelledTask {
                await cancelledTask.value
            }
            self?.startResumedDownload(model: model, modelId: modelId, token: token)
        }
    }

    private func startResumedDownload(model: AppModel, modelId: String, token: UUID) {
        guard pendingResumes.remove(modelId) != nil,
            pausedDownloads.contains(modelId),
            isCurrentAttempt(modelId: modelId, token: token)
        else { return }

        downloadTasks.removeValue(forKey: modelId)
        pausedDownloads.remove(modelId)

        switch model.engine {
        case .whisperKit:
            startWhisperDownload(model)
        case .parakeet:
            startParakeetDownload(model)
        }
    }

    public func cancelDownload(modelId: String) {
        queuedStarts.remove(modelId)
        downloadProgress.removeValue(forKey: modelId)
        indeterminateDownloads.remove(modelId)
        pendingResumes.remove(modelId)
        pausedDownloads.remove(modelId)
        guard let attempt = downloadTasks[modelId], endingDownloads.insert(modelId).inserted else { return }
        invalidateInventory()
        attempt.task?.cancel()
        Task { [weak self] in
            await attempt.task?.value
            guard let self, self.isCurrentAttempt(modelId: modelId, token: attempt.token) else { return }
            self.endingDownloads.remove(modelId)
            self.downloadTasks.removeValue(forKey: modelId)
            self.restartIfQueued(modelId: modelId)
            self.refreshDownloadedModels()
        }
    }

    private func restartIfQueued(modelId: String) {
        guard deletionTasks[modelId] == nil, !endingDownloads.contains(modelId),
            queuedStarts.remove(modelId) != nil
        else { return }
        startDownload(modelId: modelId)
    }

    public func deleteModel(modelId: String) {
        guard let model = catalog.first(where: { $0.id == modelId }), deletionTasks[modelId] == nil else { return }
        modelRevisions[modelId, default: 0] += 1
        let snapshot = readSnapshots.removeValue(forKey: modelId)?.value
        snapshot?.discardAfterUse()
        // Without a reader nobody else would remove the copy.
        let unusedReader = snapshot == nil ? lastingReader(for: model) : nil
        #if canImport(WhisperKit)
            whisperTokenizers.removeValue(forKey: modelId)
        #endif
        let readCopy = readCopyTasks[modelId]
        let provider = downloadTasks[modelId]?.task
        cancelDownload(modelId: modelId)
        invalidateInventory()
        downloadedModels.remove(modelId)
        let operation = deletionOperation
        let whisperBase = modelDownloadBaseOverride
        let parakeetBase = parakeetModelBaseOverride
        deletionTasks[modelId] = Task { [weak self] in
            await provider?.value
            if let copied = try? await readCopy?.task.value {
                copied.discardAfterUse()
            } else if let unusedReader {
                await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: unusedReader) }.value
            }
            do {
                if let operation {
                    try await operation(modelId)
                } else {
                    try await Task.detached(priority: .utility) {
                        switch model.engine {
                        case .whisperKit:
                            let base = try whisperBase ?? ModelStorage.whisperKitBase(create: false)
                            try Self.removeWhisperModelFiles(baseDir: base, modelId: modelId)
                            let tokens = try ModelStorage.downloadWorkspace(whisperBase: whisperBase)
                                .appendingPathComponent("Tokenizers/\(modelId)")
                            if FileManager.default.fileExists(atPath: tokens.path) { try FileManager.default.removeItem(at: tokens) }
                        case .parakeet:
                            if let directory = ModelStorage.parakeetDirectory(version: model.parakeetVersion ?? "v3", root: parakeetBase),
                                FileManager.default.fileExists(atPath: directory.path)
                            {
                                try FileManager.default.removeItem(at: directory)
                            }
                        }
                    }.value
                }
            } catch {
                self?.lastError = tr(
                    "Could not delete \(model.name): \(error.localizedDescription)",
                    "No se pudo eliminar \(model.name): \(error.localizedDescription)"
                )
            }
            guard let self else { return }
            self.deletionTasks.removeValue(forKey: modelId)
            self.restartIfQueued(modelId: modelId)
            self.refreshDownloadedModels()
        }
    }

    private nonisolated static func removeWhisperModelFiles(baseDir: URL, modelId: String) throws {
        guard FileManager.default.fileExists(atPath: baseDir.path) else { return }
        var traversalError: Error?
        guard
            let enumerator = FileManager.default.enumerator(
                at: baseDir, includingPropertiesForKeys: nil,
                errorHandler: { _, error in
                    traversalError = error; return false
                })
        else {
            throw CocoaError(.fileReadUnknown)
        }
        var toRemove: [URL] = []
        for case let directory as URL in enumerator where directory.lastPathComponent == modelId {
            toRemove.append(directory)
            enumerator.skipDescendants()
        }
        if let traversalError { throw traversalError }
        for directory in toRemove { try FileManager.default.removeItem(at: directory) }
    }

    /// Reclaims orphaned `Readers/`, `Publications/`, and `SDKAttempts/` left
    /// behind by prior processes. Safe to invoke after `SingleInstanceGuard`
    /// guarantees this process is the sole running Nuvi instance.
    public func reclaimOrphanedWorkspaceArtifacts() {
        let baseOverride = modelDownloadBaseOverride
        let prefix = sessionPrefix
        let lasting = lastingReaderNames()
        Task.detached(priority: .utility) {
            guard let workspace = try? ModelStorage.downloadWorkspace(whisperBase: baseOverride) else { return }
            ModelStorage.reclaimOrphanedArtifacts(in: workspace, keepingSessionPrefix: prefix, readers: lasting)
        }
    }

    internal func reclaimOrphanedWorkspaceArtifactsSync() {
        guard let workspace = try? ModelStorage.downloadWorkspace(whisperBase: modelDownloadBaseOverride) else { return }
        ModelStorage.reclaimOrphanedArtifacts(
            in: workspace, keepingSessionPrefix: sessionPrefix, readers: lastingReaderNames()
        )
    }

    /// Synchronously deletes active read snapshots owned by this session on
    /// clean application termination.
    public func cleanupActiveSessionSnapshots() {
        let snapshots = readSnapshots.values.compactMap(\.value)
        readSnapshots.removeAll()
        for snapshot in snapshots {
            snapshot.cleanupSynchronously()
        }
    }

    #if canImport(WhisperKit)
        /// Loads a previously cached Whisper tokenizer directly from disk without
        /// entering `downloadAndPublish()` or duplicating CoreML model bundles into
        /// `SDKAttempts/`. Returns `nil` when no complete local tokenizer exists.
        private func loadCachedWhisperTokenizer(for model: AppModel, canonical: URL) async throws -> (any WhisperTokenizer)? {
            guard let variant = Self.whisperVariant(for: model.id) else { return nil }
            let workspace = try ModelStorage.downloadWorkspace(whisperBase: modelDownloadBaseOverride)
            let tokenizerCache = workspace.appendingPathComponent("Tokenizers/\(model.id)")
            let whisperBase = modelDownloadBaseOverride
            let relative = "models/" + ("openai/whisper-" + variant.description)
            let tempRoot = workspace.appendingPathComponent("Publications/\(sessionPrefix)tok-\(UUID().uuidString)")
            let tokenizerNames = ["tokenizer.json", "tokenizer_config.json", "config.json", "special_tokens_map.json", "added_tokens.json"]

            let staged: (needsPublish: Bool, stagedDir: URL)? = try await Task.detached(priority: .utility) {
                let manager = FileManager.default
                let legacy = try (whisperBase ?? ModelStorage.whisperKitBase(create: false)).appendingPathComponent(relative)
                let candidates: [(URL, Bool)] = [
                    (tokenizerCache, false),
                    (legacy, true),
                    (canonical, true)
                ]
                guard
                    let match = candidates.first(where: {
                        manager.fileExists(atPath: $0.0.appendingPathComponent("tokenizer.json").path)
                    })
                else {
                    return nil
                }
                let target = tempRoot.appendingPathComponent(relative, isDirectory: true)
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
                for name in tokenizerNames {
                    let file = match.0.appendingPathComponent(name)
                    if manager.fileExists(atPath: file.path) {
                        try manager.copyItem(at: file, to: target.appendingPathComponent(name))
                    }
                }
                return (needsPublish: match.1, stagedDir: target)
            }.value

            guard let staged else { return nil }
            defer {
                Task.detached(priority: .utility) {
                    try? FileManager.default.removeItem(at: tempRoot)
                }
            }

            let tokenizer: any WhisperTokenizer
            do {
                if let operation = whisperTokenizerPreparationOverride {
                    tokenizer = try await operation(variant, tempRoot, [canonical])
                } else {
                    tokenizer = try await ModelUtilities.loadTokenizer(
                        for: variant,
                        tokenizerFolder: tempRoot,
                        additionalSearchPaths: [canonical]
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                NuviLog.write("Nuvi: Local Whisper tokenizer reload failed for \(model.id): \(error.localizedDescription)")
                return nil
            }

            if staged.needsPublish {
                try? await Task.detached(priority: .utility) {
                    let manager = FileManager.default
                    let publication = tempRoot.appendingPathComponent("tokenizer-publish", isDirectory: true)
                    try manager.createDirectory(at: publication, withIntermediateDirectories: true)
                    for name in tokenizerNames {
                        let file = staged.stagedDir.appendingPathComponent(name)
                        if manager.fileExists(atPath: file.path) {
                            try manager.copyItem(at: file, to: publication.appendingPathComponent(name))
                        }
                    }
                    try ModelStorage.publishSnapshot(publication, to: tokenizerCache)
                }.value
            }

            return tokenizer
        }
    #endif

    /// WhisperKit download/load directory. Delegates to the shared `ModelStorage`
    /// so the engine and this service never look in different places.
    public func modelDownloadBase() throws -> URL {
        if let modelDownloadBaseOverride {
            return modelDownloadBaseOverride
        }
        return try ModelStorage.whisperKitBase()
    }
}
