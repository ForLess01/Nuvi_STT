import SwiftUI

/// Download state for a model card. `determinate` carries a 0...1 fraction,
/// `indeterminate` is a running spinner until the first bytes arrive.
enum DownloadActivity: Equatable {
    case determinate(Double)
    case indeterminate
}

/// One measured figure of a model, in words anybody understands.
struct ModelMetric: Identifiable, Equatable {
    let title: String
    let value: String
    /// Length of the bar, from 0 to 1.
    let fraction: Double
    let isBest: Bool
    let explanation: String
    var id: String { title }

    /// Empty when the model was not measured. `offered` decides which is the best.
    static func all(for model: AppModel, among offered: [AppModel], language: AppLanguage) -> [ModelMetric] {
        guard let speed = model.speed else { return [] }
        let spanish = language == .spanish
        func text(_ en: String, _ es: String) -> String { spanish ? es : en }
        func number(_ value: Double, digits: Int) -> String {
            value.formatted(.number.precision(.fractionLength(digits)).locale(Locale(identifier: spanish ? "es_ES" : "en_US")))
        }
        func accuracy(_ title: String, _ path: KeyPath<AppModel, Double?>) -> ModelMetric {
            guard let errors = model[keyPath: path] else {
                return ModelMetric(
                    title: title, value: text("Not supported", "No lo entiende"), fraction: 0, isBest: false,
                    explanation: text("This model does not know this language.", "Este modelo no conoce este idioma."))
            }
            let right = number(100 - errors, digits: 1)
            return ModelMetric(
                title: title, value: text("\(right)%", "\(right) %"), fraction: 1 - errors / 100,
                isBest: offered.compactMap { $0[keyPath: path] }.allSatisfy { errors <= $0 },
                explanation: text(
                    "Out of 100 words, it gets \(number(errors, digits: 1)) wrong.",
                    "De cada 100 palabras, se equivoca en \(number(errors, digits: 1)).")
            )
        }
        func wait(_ speed: Double) -> String { number(10 / speed, digits: 10 / speed < 0.095 ? 2 : 1) + " s" }
        let speeds = offered.compactMap(\.speed)
        let fastest = speeds.max() ?? speed
        return [
            accuracy(text("Words right in Spanish", "Aciertos en español"), \.errorsEs),
            accuracy(text("Words right in English", "Aciertos en inglés"), \.errorsEn),
            ModelMetric(
                title: text("Time for 10 s of speech", "Tiempo para 10 s de voz"), value: wait(speed),
                fraction: min(1, speed / fastest),
                isBest: speed >= fastest || wait(speed) == wait(fastest), // the same, for whoever reads it
                explanation: text(
                    "How long it takes to transcribe 10 seconds of speech.",
                    "Lo que tarda en transcribir 10 segundos de voz.")
            )
        ]
    }
}

struct ModelCardView: View {
    let model: AppModel
    let metrics: [ModelMetric]
    let isDownloaded: Bool
    let isActive: Bool
    let isPaused: Bool
    let activity: DownloadActivity? // nil si no se está descargando

    let onDownload: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onCancel: () -> Void
    let onSelect: () -> Void
    let onDelete: () -> Void

    @State private var showDeleteConfirmation = false
    @ObservedObject private var loc = LocalizationStore.shared

    private var isWhisper: Bool { model.engine == .whisperKit }
    private var accentColor: Color { NuviPalette.lavender }
    private var familyLabel: String { isWhisper ? "Whisper" : "Parakeet" }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Cabecera: Icono, Nombre, Estado Oficial
            HStack(alignment: .top, spacing: 12) {
                // Icono con fondo de color sutil
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(accentColor.opacity(0.15))
                        .frame(width: 44, height: 44)

                    Image(systemName: model.icon)
                        .font(.title3)
                        .foregroundColor(accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(model.name)
                            .font(.headline)
                            .foregroundColor(.primary)

                        Text(familyLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accentColor.opacity(0.2))
                            .foregroundColor(accentColor)
                            .cornerRadius(4)

                        if model.recommended {
                            Label(tr("Recommended", "Recomendado"), systemImage: "star.fill")
                                .labelStyle(.titleAndIcon)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(accentColor)
                                .foregroundColor(NuviPalette.charcoal)
                                .cornerRadius(4)
                        }
                    }

                    Text(model.localizedDesc(spanish: loc.language == .spanish))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                // Botón interactivo
                actionButton
            }

            Rectangle().fill(NuviTheme.separator).frame(height: 1)

            if !metrics.isEmpty {
                VStack(spacing: 10) {
                    ForEach(metrics) { metricRow($0) }
                }
            }

            // What it takes, and the delete button
            HStack {
                Text(requirements)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)

                Spacer()

                if isDownloaded && !isActive {
                    Button(action: { showDeleteConfirmation = true }) {
                        Image(systemName: "trash")
                            .foregroundColor(.secondary)
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .help(tr("Delete from disk", "Eliminar del disco"))
                    .alert(isPresented: $showDeleteConfirmation) {
                        Alert(
                            title: Text(tr("Delete model?", "¿Eliminar modelo?")),
                            message: Text(
                                tr(
                                    "Remove '\(model.name)' from local storage?",
                                    "¿Seguro que quieres eliminar el modelo '\(model.name)' del almacenamiento local?")),
                            primaryButton: .destructive(Text(tr("Delete", "Eliminar"))) {
                                onDelete()
                            },
                            secondaryButton: .cancel(Text(tr("Cancel", "Cancelar")))
                        )
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous).fill(NuviTheme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous)
                .strokeBorder(isActive ? NuviPalette.lavender.opacity(0.5) : NuviTheme.cardStroke, lineWidth: 1)
        )
    }

    // Botón de acción contextual
    @ViewBuilder
    private var actionButton: some View {
        if let activity {
            // Descarga en curso
            HStack(spacing: 8) {
                switch activity {
                case .determinate(let fraction):
                    CircularProgressView(progress: fraction)
                        .frame(width: 18, height: 18)
                case .indeterminate:
                    if isPaused {
                        Image(systemName: "pause.circle.fill")
                            .font(.title3)
                            .foregroundColor(NuviPalette.lavender.opacity(0.8))
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if isPaused {
                    Button(action: onResume) {
                        Image(systemName: "play.fill")
                            .font(.title3)
                            .foregroundColor(NuviPalette.lavender.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .help(tr("Resume download", "Reanudar descarga"))
                    .accessibilityLabel(tr("Resume download", "Reanudar descarga"))
                    .accessibilityHint(tr("Continue this download from its cached files.", "Continuar esta descarga desde sus archivos en caché."))
                } else {
                    Button(action: onPause) {
                        Image(systemName: "pause.fill")
                            .font(.title3)
                            .foregroundColor(NuviPalette.lavender.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .help(tr("Pause download", "Pausar descarga"))
                    .accessibilityLabel(tr("Pause download", "Pausar descarga"))
                    .accessibilityHint(tr("Keep downloaded files and pause this operation.", "Conservar los archivos descargados y pausar esta operación."))
                }

                Button(action: onCancel) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(NuviPalette.lavender.opacity(0.8))
                }
                .buttonStyle(.plain)
                .help(tr("Cancel download", "Cancelar descarga"))
                .accessibilityLabel(tr("Cancel download", "Cancelar descarga"))
                .accessibilityHint(
                    tr("Stop this operation; cached partial files are kept.", "Detener esta operación; se conservan los archivos parciales en caché."))
            }
        } else if isDownloaded {
            if isActive {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(NuviPalette.lavender)
                    Text(tr("Active", "Activo"))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(NuviPalette.lavender)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(NuviPalette.lavender.opacity(0.15))
                .cornerRadius(8)
            } else {
                Button(action: onSelect) {
                    Text(tr("Use", "Usar"))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(NuviPalette.softWhite.opacity(0.1))
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }
        } else {
            Button(action: onDownload) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.to.line")
                    Text(tr("Download", "Descargar"))
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(NuviPalette.charcoal)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(NuviPalette.softWhite)
                .cornerRadius(8)
            }
            .buttonStyle(.plain)
        }
    }

    private func metricRow(_ metric: ModelMetric) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(metric.title)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Spacer()
                if metric.isBest {
                    Image(systemName: "crown.fill")
                        .font(.system(size: 9))
                        .foregroundColor(accentColor)
                        .help(tr("The best of the library", "El mejor de la biblioteca"))
                }
                Text(metric.value)
                    .font(.system(size: 11, weight: .bold))
                    .monospacedDigit()
                    .foregroundColor(metric.isBest ? accentColor : .primary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(NuviPalette.softWhite.opacity(0.08))
                    Capsule()
                        .fill(accentColor.opacity(metric.isBest ? 1 : 0.6))
                        .frame(width: geo.size.width * metric.fraction)
                }
            }
            .frame(height: 5)
        }
        .help(metric.explanation)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metric.title)
        .accessibilityValue(metric.isBest ? "\(metric.value), \(tr("the best", "el mejor"))" : metric.value)
        .accessibilityHint(metric.explanation)
    }

    private var requirements: String {
        var parts = [
            model.languages == 1
                ? tr("English only", "Solo inglés")
                : tr("\(model.languages) languages", "\(model.languages) idiomas")
        ]
        parts.append(tr("\(formatBytes(model.sizeBytes)) on disk", "\(formatBytes(model.sizeBytes)) en disco"))
        if let ram = model.ramBytes { parts.append(tr("\(formatBytes(ram)) of memory", "\(formatBytes(ram)) de memoria")) }
        return parts.joined(separator: "  •  ")
    }

    // Formatear bytes a MB / GB
    private func formatBytes(_ bytes: Int64) -> String {
        let isLarge = bytes >= 1_000_000_000
        let number = (Double(bytes) / (isLarge ? 1e9 : 1e6)).formatted(
            .number.precision(.fractionLength(isLarge ? 1 : 0)).locale(Locale(identifier: loc.language == .spanish ? "es_ES" : "en_US"))
        )
        return "\(number) \(isLarge ? "GB" : "MB")"
    }
}

// Circular progress indicator para descargas
struct CircularProgressView: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(NuviPalette.softWhite.opacity(0.1), lineWidth: 2)
            Circle()
                .trim(from: 0, to: CGFloat(max(0, min(1, progress))))
                .stroke(NuviPalette.lavender, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear, value: progress)
        }
    }
}
