import SwiftUI

struct AppUpdatesCard: View {
    @ObservedObject var updates: AppUpdateService
    @ObservedObject private var loc = LocalizationStore.shared

    private var statusText: String {
        switch updates.installState {
        case .downloading(let progress):
            let percent = Int((min(1, max(0, progress)) * 100).rounded())
            if let release = updates.availableRelease {
                return tr(
                    "Downloading Nuvi \(release.version)… \(percent)%",
                    "Descargando Nuvi \(release.version)… \(percent) %")
            }
            return tr("Downloading update… \(percent)%", "Descargando actualización… \(percent) %")
        case .verifying:
            return tr("Verifying signature and checksum…", "Verificando firma y suma de verificación…")
        case .installing:
            return tr("Installing update and restarting…", "Instalando actualización y reiniciando…")
        case .failed(let message):
            return message
        case .idle:
            break
        }

        if updates.isChecking { return tr("Checking for updates…", "Buscando actualizaciones…") }
        switch updates.status {
        case .idle: return tr("Checks automatically every 12 hours.", "Se comprueba automáticamente cada 12 horas.")
        case .current:
            guard let release = updates.availableRelease else {
                return tr("You're up to date.", "La aplicación está actualizada.")
            }
            return release.asset != nil
                ? tr("Download, verify and install directly from Nuvi.", "Descarga, verifica e instala directamente desde Nuvi.")
                : tr("Open the release page to install the update.", "Abre la página de la versión para instalar la actualización.")
        case .failed:
            return tr("Couldn't check for updates. Try again when connected.", "No se pudo buscar actualizaciones. Inténtalo de nuevo cuando tengas conexión.")
        case .rateLimited:
            return tr("The update server is busy. Nuvi will retry later.", "El servidor de actualizaciones está ocupado. Nuvi lo intentará más tarde.")
        }
    }

    private var isInstallFailed: Bool {
        if case .failed = updates.installState { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionHeader(text: tr("Updates", "Actualizaciones"))
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text(tr("Installed version: \(updates.installedVersion)", "Versión instalada: \(updates.installedVersion)"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if let release = updates.availableRelease {
                        Label(tr("Nuvi \(release.version) is available", "Nuvi \(release.version) está disponible"), systemImage: "arrow.down.circle")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    HStack(spacing: 8) {
                        if updates.isChecking || updates.installState == .verifying || updates.installState == .installing {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel(statusText)
                        }
                        Text(statusText)
                            .font(.system(size: 12))
                            .foregroundStyle(isInstallFailed ? Color.orange : Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if case .downloading(let progress) = updates.installState {
                        ProgressView(value: min(1, max(0, progress)))
                            .progressViewStyle(.linear)
                    }
                    if let date = updates.lastChecked {
                        Text(tr("Last checked: ", "Última comprobación: ") + date.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if updates.availableRelease != nil {
                        switch updates.notificationStatus {
                        case .denied:
                            Text(
                                tr(
                                    "Allow Nuvi in System Settings → Notifications for automatic alerts.",
                                    "Permite las notificaciones de Nuvi en Ajustes del Sistema → Notificaciones para recibir avisos automáticos.")
                            )
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        case .unavailable, .failed:
                            Text(
                                tr(
                                    "System alerts aren't available. Your update remains available here.",
                                    "Los avisos del sistema no están disponibles. La actualización sigue disponible aquí.")
                            )
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        case .idle, .delivered: EmptyView()
                        }
                    }
                    HStack(spacing: 10) {
                        if let release = updates.availableRelease, release.asset != nil {
                            if case .downloading = updates.installState {
                                Button(tr("Cancel", "Cancelar")) {
                                    updates.cancelInstall()
                                }
                                .buttonStyle(.bordered)
                            } else {
                                Button(tr("Update & Restart", "Actualizar y reiniciar")) {
                                    Task { await updates.installAvailableRelease() }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!updates.canInstallAvailableRelease)
                                .help(
                                    tr(
                                        "Download, verify the signing identity, back up the current app, and restart into the new version.",
                                        "Descarga, verifica la identidad de firma, guarda un respaldo de la app actual y reinicia en la nueva versión."))
                            }
                        }
                        Button(tr("Check for updates", "Buscar actualizaciones")) {
                            Task { await updates.check(force: true) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(updates.isChecking || updates.isInstalling)
                        .help(tr("Refresh update availability without installing anything.", "Comprueba las actualizaciones sin instalar nada."))
                        if let release = updates.availableRelease {
                            Link(tr("View update", "Ver actualización"), destination: release.url)
                                .buttonStyle(.bordered)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
        }
    }
}
