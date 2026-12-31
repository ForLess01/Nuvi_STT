import AVFoundation
import AppKit
import Combine
import ServiceManagement
import SwiftUI

/// Drives the three-step first-run setup guide: permissions, recommended model,
/// and Push-to-Talk quick try.
@MainActor
final class OnboardingModel: ObservableObject {
    enum Step: Int, CaseIterable {
        case permissions
        case model
        case ready
    }

    static let recommendedModelID = "parakeet-ultra"

    @Published var step: Step = .permissions
    @Published private(set) var micAuthorized = false
    @Published private(set) var accessibilityTrusted = false
    @Published var launchAtLogin = false
    @Published var testText = ""

    let settings: SettingsStore
    let shortcuts: ShortcutsStore
    let downloads: ModelDownloadService
    private let checkMic: () -> Bool
    private let checkAccessibility: () -> Bool
    private let requestMic: (@escaping @Sendable (Bool) -> Void) -> Void
    private let requestAccessibility: () -> Void
    private var cancellables = Set<AnyCancellable>()
    var onFinish: (() -> Void)?

    init(
        settings: SettingsStore? = nil,
        shortcuts: ShortcutsStore? = nil,
        downloads: ModelDownloadService? = nil,
        checkMic: @escaping () -> Bool = { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized },
        checkAccessibility: @escaping () -> Bool = { TextInjector.isTrusted },
        requestMic: @escaping (@escaping @Sendable (Bool) -> Void) -> Void = { completion in
            AVCaptureDevice.requestAccess(for: .audio, completionHandler: completion)
        },
        requestAccessibility: @escaping () -> Void = { _ = TextInjector.ensureAccessibilityPermission() }
    ) {
        let settings = settings ?? .shared
        let shortcuts = shortcuts ?? .shared
        let downloads = downloads ?? .shared
        self.settings = settings
        self.shortcuts = shortcuts
        self.downloads = downloads
        self.checkMic = checkMic
        self.checkAccessibility = checkAccessibility
        self.requestMic = requestMic
        self.requestAccessibility = requestAccessibility
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        refreshPermissions()

        downloads.$downloadedModels
            .sink { [weak self] downloaded in
                guard let self else { return }
                if downloaded.contains(Self.recommendedModelID),
                    self.settings.enginePreference == .speechAnalyzer
                {
                    self.settings.selectModel(id: Self.recommendedModelID, engine: .parakeet)
                }
            }
            .store(in: &cancellables)

        downloads.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        shortcuts.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    var isRecommendedModelDownloaded: Bool {
        downloads.downloadedModels.contains(Self.recommendedModelID)
    }

    var recommendedModelProgress: Double? {
        downloads.downloadProgress[Self.recommendedModelID]
    }

    var isRecommendedModelSelected: Bool {
        settings.enginePreference == .parakeet && settings.selectedModelID == Self.recommendedModelID
    }

    var isFnPushToTalkEnabled: Bool {
        shortcuts.pushToTalk == KeyCombo(modifierOnly: .function)
    }

    func refreshPermissions() {
        micAuthorized = checkMic()
        accessibilityTrusted = checkAccessibility()
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func requestMicrophonePermission() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .denied || status == .restricted {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        requestMic { [weak self] granted in
            Task { @MainActor [weak self] in
                self?.micAuthorized = granted
            }
        }
    }

    func requestAccessibilityPermission() {
        requestAccessibility()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshPermissions()
    }

    func chooseRecommendedModel() {
        objectWillChange.send()
        if isRecommendedModelDownloaded {
            settings.selectModel(id: Self.recommendedModelID, engine: .parakeet)
        } else {
            downloads.startDownload(modelId: Self.recommendedModelID)
        }
    }

    func chooseAppleEngine() {
        objectWillChange.send()
        settings.enginePreference = .speechAnalyzer
    }

    @discardableResult
    func enableFnPushToTalk() -> Bool {
        shortcuts.update(.pushToTalk, to: KeyCombo(modifierOnly: .function))
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NuviLog.write("Nuvi/onboarding: launch at login failed: \(error)")
        }
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func advance() {
        if let next = Step(rawValue: step.rawValue + 1) {
            step = next
        } else {
            complete()
        }
    }

    func goBack() {
        if let previous = Step(rawValue: step.rawValue - 1) {
            step = previous
        }
    }

    func complete() {
        settings.hasCompletedOnboarding = true
        onFinish?()
    }
}

/// Hosts the first-run onboarding window.
@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?
    private var model: OnboardingModel?

    func show() {
        if let window {
            model?.refreshPermissions()
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let model = OnboardingModel()
        model.onFinish = { [weak self] in
            self?.close()
        }
        self.model = model

        let hosting = NSHostingController(rootView: OnboardingView(model: model))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Welcome to Nuvi"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.center()
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
        window = nil
        model = nil
    }
}

struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    @ObservedObject private var loc = LocalizationStore.shared
    private let pollTimer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            stepIndicators

            Group {
                switch model.step {
                case .permissions: permissionsStep
                case .model: modelStep
                case .ready: readyStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider().overlay(NuviPalette.softWhite.opacity(0.08))
            footer
        }
        .padding(28)
        .frame(width: 560, height: 520)
        .background(NuviTheme.background)
        .toggleStyle(NuviSwitchStyle())
        .preferredColorScheme(.dark)
        .fontDesign(.rounded)
        .tint(NuviPalette.lavender)
        .foregroundStyle(NuviPalette.softWhite)
        .onReceive(pollTimer) { _ in
            if model.step == .permissions {
                model.refreshPermissions()
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            if let wordmark = NuviBrand.wordmarkImage() {
                Image(nsImage: wordmark)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 32)
                    .accessibilityLabel("Nuvi")
            }
            Spacer()
            Button(tr("Skip", "Omitir")) {
                model.complete()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }

    private var stepIndicators: some View {
        HStack(spacing: 8) {
            ForEach(OnboardingModel.Step.allCases, id: \.self) { step in
                Capsule()
                    .fill(step.rawValue <= model.step.rawValue ? NuviPalette.lavender : NuviPalette.softWhite.opacity(0.14))
                    .frame(height: 4)
            }
        }
    }

    private var permissionsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Grant permissions", "Concede los permisos"))
                .font(.system(size: 22, weight: .bold))
            Text(
                tr(
                    "Nuvi runs locally in your menu bar. Grant Microphone to hear your voice and Accessibility to write into any app.",
                    "Nuvi corre localmente en tu barra de menú. Concede Micrófono para escuchar tu voz y Accesibilidad para escribir en cualquier app."
                )
            )
            .font(.system(size: 13))
            .foregroundStyle(.secondary)

            VStack(spacing: 10) {
                permissionRow(
                    icon: "mic.fill",
                    title: tr("Microphone", "Micrófono"),
                    subtitle: tr("Required to capture your voice locally", "Necesario para capturar tu voz localmente"),
                    granted: model.micAuthorized,
                    buttonTitle: tr("Allow", "Permitir"),
                    action: model.requestMicrophonePermission
                )
                permissionRow(
                    icon: "hand.raised.fill",
                    title: tr("Accessibility", "Accesibilidad"),
                    subtitle: tr("Required to insert text and hold fn to talk", "Necesario para insertar texto y mantener fn para hablar"),
                    granted: model.accessibilityTrusted,
                    buttonTitle: tr("Open Settings", "Abrir Ajustes"),
                    action: model.requestAccessibilityPermission
                )
            }
        }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tr("Choose your speech model", "Elige tu modelo de voz"))
                .font(.system(size: 22, weight: .bold))
            Text(
                tr(
                    "Everything stays on your Mac. Parakeet Ultra is our fastest and most accurate model; Apple's engine works right away with no extra download.",
                    "Todo queda en tu Mac. Parakeet Ultra es nuestro modelo más rápido y preciso; el motor de Apple funciona al instante sin descargas extra."
                )
            )
            .font(.system(size: 13))
            .foregroundStyle(.secondary)

            VStack(spacing: 10) {
                modelCard(
                    title: "Parakeet Ultra",
                    badge: tr("Recommended", "Recomendado"),
                    detail: tr("97.2% Spanish · 95.7% English · 0.07 s · 632 MB", "97,2 % español · 95,7 % inglés · 0,07 s · 632 MB"),
                    selected: model.isRecommendedModelSelected
                ) {
                    if let progress = model.recommendedModelProgress {
                        VStack(alignment: .trailing, spacing: 4) {
                            ProgressView(value: progress)
                                .frame(width: 110)
                            Text("\(Int(progress * 100))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    } else if model.isRecommendedModelDownloaded {
                        Button(model.isRecommendedModelSelected ? tr("Active", "Activo") : tr("Use", "Usar")) {
                            model.chooseRecommendedModel()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.isRecommendedModelSelected)
                    } else {
                        Button(tr("Download", "Descargar")) {
                            model.chooseRecommendedModel()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                modelCard(
                    title: tr("Apple SpeechAnalyzer", "Apple SpeechAnalyzer"),
                    badge: tr("Built-in", "Integrado"),
                    detail: tr("System-managed · Zero extra download", "Gestionado por macOS · Sin descarga extra"),
                    selected: model.settings.enginePreference == .speechAnalyzer
                ) {
                    Button(
                        model.settings.enginePreference == .speechAnalyzer
                            ? tr("Active", "Activo")
                            : tr("Use", "Usar")
                    ) {
                        model.chooseAppleEngine()
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.settings.enginePreference == .speechAnalyzer)
                }
            }
        }
    }

    private var readyStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("Try your first dictation", "Prueba tu primer dictado"))
                .font(.system(size: 22, weight: .bold))

            VStack(spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Hold fn for Push to Talk", "Mantener fn para hablar"))
                            .font(.system(size: 13, weight: .semibold))
                        Text(tr("Hold to record, let go to insert", "Mantén para grabar, suelta para insertar"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.isFnPushToTalkEnabled {
                        Label(tr("Enabled", "Activado"), systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(NuviPalette.lavender)
                    } else {
                        Button(tr("Enable fn", "Activar fn")) {
                            _ = model.enableFnPushToTalk()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(12)
                .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr("Launch at login", "Abrir al iniciar sesión"))
                            .font(.system(size: 13, weight: .semibold))
                        Text(tr("Keep Nuvi ready in your menu bar after restarts", "Mantén Nuvi lista en tu barra de menú tras reiniciar"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { model.launchAtLogin },
                            set: { model.setLaunchAtLogin($0) }
                        )
                    )
                    .labelsHidden()
                }
                .padding(12)
                .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                let testShortcut = model.shortcuts.pushToTalk?.displayString ?? model.shortcuts.toggle.displayString
                Text(
                    tr(
                        "Click below and press \(testShortcut) to test:",
                        "Haz clic abajo y usa \(testShortcut) para probar:"
                    )
                )
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

                TextEditor(text: $model.testText)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(height: 86)
                    .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous)
                            .strokeBorder(NuviTheme.cardStroke, lineWidth: 1)
                    )
            }
        }
    }

    private var footer: some View {
        HStack {
            if model.step != .permissions {
                Button(tr("Back", "Atrás")) {
                    model.goBack()
                }
                .buttonStyle(.bordered)
            }
            Spacer()
            Button(model.step == .ready ? tr("Start using Nuvi", "Empezar a usar Nuvi") : tr("Continue", "Continuar")) {
                model.advance()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func permissionRow(
        icon: String,
        title: String,
        subtitle: String,
        granted: Bool,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(granted ? NuviPalette.lavender : .secondary)
                .frame(width: 28, height: 28)
                .background(NuviPalette.softWhite.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Label(tr("Granted", "Concedido"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NuviPalette.lavender)
            } else {
                Button(buttonTitle, action: action)
                    .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous)
                .strokeBorder(NuviTheme.cardStroke, lineWidth: 1)
        )
    }

    private func modelCard<Action: View>(
        title: String,
        badge: String,
        detail: String,
        selected: Bool,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(NuviPalette.lavender.opacity(0.18), in: Capsule())
                        .foregroundStyle(NuviPalette.lavender)
                }
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            action()
        }
        .padding(14)
        .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous)
                .strokeBorder(selected ? NuviPalette.lavender.opacity(0.7) : NuviTheme.cardStroke, lineWidth: selected ? 1.5 : 1)
        )
    }
}
