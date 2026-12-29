import SwiftUI

/// Pure selection/fallback rules for the Models Library so catalog cards stay
/// consistent with the active engine and deleting an active model never forces
/// an undownloaded model.
enum ModelLibrarySelection {
    static func isActive(model: AppModel, configuration: TranscriptionConfiguration) -> Bool {
        let normalized = configuration.normalized
        switch model.engine {
        case .parakeet:
            return normalized.engine == .parakeet && normalized.modelID == model.id
        case .whisperKit:
            return (normalized.engine == .whisperKit || normalized.engine == .auto)
                && normalized.modelID == model.id
        }
    }

    /// Retired models show only while the user has them.
    static func offered(_ catalog: [AppModel], keeping ids: Set<String>) -> [AppModel] {
        catalog.filter { !$0.retired || ids.contains($0.id) }
    }

    static func fallbackConfiguration(
        afterDeleting deletedModelID: String,
        catalog: [AppModel],
        downloadedModelIDs: Set<String>
    ) -> TranscriptionConfiguration {
        if let remaining = catalog.first(where: {
            $0.id != deletedModelID && downloadedModelIDs.contains($0.id)
        }) {
            let engine: EnginePreference = (remaining.engine == .parakeet) ? .parakeet : .whisperKit
            return TranscriptionConfiguration(engine: engine, modelID: remaining.id).normalized
        }
        return TranscriptionConfiguration(
            engine: .speechAnalyzer,
            modelID: TranscriptionConfiguration.defaultWhisperModelID
        ).normalized
    }
}

struct ModelsLibraryView: View {
    @ObservedObject private var downloadService = ModelDownloadService.shared
    @ObservedObject private var loc = LocalizationStore.shared
    @State private var selectedFilter: FilterType = .all
    @State private var configuration: TranscriptionConfiguration = SettingsStore.shared.transcriptionConfiguration

    enum FilterType: String, CaseIterable, Identifiable {
        case all, whisper, parakeet, downloaded

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: return tr("All", "Todos")
            case .whisper: return "Whisper"
            case .parakeet: return "Parakeet"
            case .downloaded: return tr("Downloaded", "Descargados")
            }
        }
    }

    var filteredModels: [AppModel] {
        ModelLibrarySelection.offered(downloadService.catalog, keeping: keptModels).filter { model in
            switch selectedFilter {
            case .all:
                return true
            case .whisper:
                return model.engine == .whisperKit
            case .parakeet:
                return model.engine == .parakeet
            case .downloaded:
                return downloadService.downloadedModels.contains(model.id)
            }
        }
    }

    /// Downloaded, downloading or in use.
    private var keptModels: Set<String> {
        downloadService.downloadedModels
            .union(downloadService.downloadProgress.keys)
            .union([configuration.modelID])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Models Library", "Biblioteca de modelos"))
                .font(.system(size: 24, weight: .bold))

            // Descripción general
            Text(
                tr(
                    "Everything runs on this Mac. Parakeet is the fastest and enough for most people; Whisper knows more languages. Using a model also switches Nuvi to its engine.",
                    "Todo funciona en esta Mac. Parakeet es el más rápido y alcanza para la mayoría; Whisper conoce más idiomas. Al usar un modelo, Nuvi también cambia a su motor."
                )
            )
            .font(.subheadline)
            .foregroundColor(.secondary)

            Text(
                tr(
                    "Figures measured with Nuvi on a Mac with an M5 Pro: 100 public recordings per language, the same for every model. An older Mac takes longer; the accuracy is the same.",
                    "Cifras medidas con Nuvi en una Mac con M5 Pro: 100 grabaciones públicas por idioma, las mismas para todos los modelos. Una Mac más antigua tarda más; la precisión es la misma."
                )
            )
            .font(.caption)
            .foregroundColor(.secondary)

            Picker("", selection: $selectedFilter) {
                ForEach(FilterType.allCases) { filter in
                    Text(filter.label).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 360)

            // Banner de error, si lo hay
            if let error = downloadService.lastError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(NuviPalette.lavender)
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: { downloadService.lastError = nil }) {
                        Image(systemName: "xmark")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                .background(NuviPalette.lavender.opacity(0.12))
                .cornerRadius(8)
            }

            // Grid de Cards con scroll
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 16)], spacing: 16) {
                    ForEach(filteredModels) { model in
                        ModelCardView(
                            model: model,
                            metrics: ModelMetric.all(for: model, among: downloadService.catalog.filter { !$0.retired }, language: loc.language),
                            isDownloaded: downloadService.downloadedModels.contains(model.id),
                            isActive: ModelLibrarySelection.isActive(model: model, configuration: configuration),
                            isPaused: downloadService.isDownloadPaused(modelId: model.id),
                            activity: downloadActivity(for: model),
                            onDownload: {
                                downloadService.startDownload(modelId: model.id)
                            },
                            onPause: {
                                downloadService.pauseDownload(modelId: model.id)
                            },
                            onResume: {
                                downloadService.resumeDownload(modelId: model.id)
                            },
                            onCancel: {
                                downloadService.cancelDownload(modelId: model.id)
                            },
                            onSelect: {
                                activate(model)
                            },
                            onDelete: {
                                let wasActive = ModelLibrarySelection.isActive(model: model, configuration: configuration)
                                downloadService.deleteModel(modelId: model.id)
                                if wasActive {
                                    let fallback = ModelLibrarySelection.fallbackConfiguration(
                                        afterDeleting: model.id,
                                        catalog: downloadService.catalog,
                                        downloadedModelIDs: downloadService.downloadedModels
                                    )
                                    SettingsStore.shared.selectModel(id: fallback.modelID, engine: fallback.engine)
                                    configuration = SettingsStore.shared.transcriptionConfiguration
                                }
                            }
                        )
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
        }
        .padding(.horizontal, 28)
        .onAppear {
            downloadService.refreshDownloadedModels()
            configuration = SettingsStore.shared.transcriptionConfiguration
        }
        .onReceive(NotificationCenter.default.publisher(for: .nuviTranscriptionConfigurationDidChange)) { _ in
            configuration = SettingsStore.shared.transcriptionConfiguration
        }
    }

    /// Activating a model also switches the engine so the runtime loads the right
    /// backend for the selected model id.
    private func activate(_ model: AppModel) {
        SettingsStore.shared.selectModel(
            id: model.id,
            engine: (model.engine == .parakeet) ? .parakeet : .whisperKit
        )
        configuration = SettingsStore.shared.transcriptionConfiguration
    }

    private func downloadActivity(for model: AppModel) -> DownloadActivity? {
        if downloadService.isDownloadPaused(modelId: model.id) {
            if let fraction = downloadService.downloadProgress[model.id] {
                return .determinate(fraction)
            }
            // Nothing had arrived yet. Keep the activity indeterminate while paused, but the card renders a static pause
            // glyph instead of a misleading spinner.
            return .indeterminate
        }
        if downloadService.indeterminateDownloads.contains(model.id) {
            return .indeterminate
        }
        if let fraction = downloadService.downloadProgress[model.id] {
            return .determinate(fraction)
        }
        return nil
    }
}
