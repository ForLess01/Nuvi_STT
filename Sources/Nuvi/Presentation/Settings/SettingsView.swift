import SwiftUI
import ServiceManagement
import AppKit

/// Sidebar sections for the Nuvi Settings window.
enum SettingsSection: String, CaseIterable, Identifiable {
    case home = "Home"
    case configuration = "Configuration"
    case appearance = "Appearance"
    case vocabulary = "Vocabulary"
    case history = "History"
    case modes = "Modes"
    case sound = "Sound"
    case models = "Models library"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .home: return "house"
        case .configuration: return "gearshape"
        case .appearance: return "drop"
        case .vocabulary: return "character.book.closed"
        case .history: return "clock"
        case .modes: return "textformat"
        case .sound: return "speaker.wave.2"
        case .models: return "square.stack.3d.up"
        }
    }
}

/// Which section Settings shows. The menu can open it in one of them.
@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var section: SettingsSection = .configuration
}

struct SettingsView: View {
    @ObservedObject var updates: AppUpdateService
    @ObservedObject var navigation: SettingsNavigation
    var onOpenOnboarding: (() -> Void)? = nil
    @ObservedObject private var loc = LocalizationStore.shared

    private func sectionName(_ s: SettingsSection) -> String {
        switch s {
        case .home: return tr("Home", "Inicio")
        case .configuration: return tr("Configuration", "Configuración")
        case .appearance: return tr("Appearance", "Apariencia")
        case .vocabulary: return tr("Vocabulary", "Vocabulario")
        case .history: return tr("History", "Historial")
        case .modes: return tr("Modes", "Modos")
        case .sound: return tr("Sound", "Sonido")
        case .models: return tr("Models library", "Biblioteca de modelos")
        }
    }

    var body: some View {
        NavigationSplitView {
            // Not a List: its selection takes the system accent, usually blue.
            VStack(spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
                    SidebarRow(title: sectionName(section), symbol: section.icon, isSelected: section == navigation.section) {
                        navigation.section = section
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand(perform: moveSelection)
            .frame(width: 210)
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(210)
        } detail: {
            if navigation.section == .models {
                ModelsLibraryView()
                    .background(NuviTheme.background)
            } else {
                ScrollView { detail.padding(.horizontal, 28).padding(.bottom, 28) }
                    .background(NuviTheme.background)
            }
        }
        .frame(width: 820, height: 620)
        .toggleStyle(NuviSwitchStyle())
        .preferredColorScheme(.dark)
        .fontDesign(.rounded)
        .tint(NuviPalette.lavender)
        .foregroundStyle(NuviPalette.softWhite)
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        let sections = SettingsSection.allCases
        guard let index = sections.firstIndex(of: navigation.section) else { return }
        switch direction {
        case .up: navigation.section = sections[max(0, index - 1)]
        case .down: navigation.section = sections[min(sections.count - 1, index + 1)]
        default: break
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch navigation.section {
        case .home: HomePanel(updates: updates, onOpenOnboarding: onOpenOnboarding)
        case .configuration: ConfigurationPanel(updates: updates)
        case .appearance: AppearancePanel()
        case .vocabulary: VocabularyPanel()
        case .history: HistoryPanel()
        case .modes: ModesPanel()
        case .sound: SoundPanel()
        case .models: EmptyView()
        }
    }
}

// MARK: - Shared scaffold

private struct PanelScaffold<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title).font(.system(size: 24, weight: .bold))
            content
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - Home

private struct HomePanel: View {
    @ObservedObject var updates: AppUpdateService
    var onOpenOnboarding: (() -> Void)? = nil
    @ObservedObject private var shortcuts = ShortcutsStore.shared
    @ObservedObject private var loc = LocalizationStore.shared

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        return "v\(v)"
    }

    /// The same official isologo-only icon the app ships with, used as a faint
    /// background watermark.
    private var appLogo: Image {
        if let icon = NSImage(named: NSImage.applicationIconName) {
            return Image(nsImage: icon)
        }
        return Image(nsImage: NuviBrand.menuBarImage(pointSize: 256))
    }

    var body: some View {
        PanelScaffold(title: tr("Home", "Inicio")) {
            // Landing hero
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if let wordmark = NuviBrand.wordmarkImage() {
                        Image(nsImage: wordmark)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 162, height: 50)
                            .accessibilityLabel("Nuvi")
                    }
                    Text(appVersion)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(NuviPalette.softWhite.opacity(0.08))
                        .cornerRadius(6)
                        .foregroundStyle(.secondary)
                }
                Text(
                    tr(
                        "On-device dictation, anywhere on your Mac.",
                        "Dictado en el dispositivo, en cualquier parte de tu Mac.")
                )
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)
                Text(
                    tr(
                        "Hold your shortcut to talk, release to drop the text into whatever app is focused. Everything is transcribed locally — Apple SpeechAnalyzer, Whisper, or Parakeet — so your voice never leaves the device. The ferrofluid pill reacts to your voice while you speak.",
                        "Mantén tu atajo para hablar y suéltalo para insertar el texto en la app enfocada. Todo se transcribe localmente — Apple SpeechAnalyzer, Whisper o Parakeet — para que tu voz nunca salga del dispositivo. La píldora de ferrofluido reacciona a tu voz mientras hablas."
                    )
                )
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 4)

            AppUpdatesCard(updates: updates)

            SectionHeader(text: tr("Shortcuts", "Atajos"))
            Card {
                // Live: reflects whatever is configured in Configuration.
                SettingRow(title: tr("Toggle dictation", "Activar/desactivar dictado")) { Shortcut(keys: shortcuts.toggle.keyCaps) }
                if let ptt = shortcuts.pushToTalk {
                    RowDivider()
                    SettingRow(title: tr("Push to talk", "Mantener para hablar")) { Shortcut(keys: ptt.keyCaps) }
                }
                RowDivider()
                SettingRow(title: tr("Cancel", "Cancelar")) { Shortcut(keys: ["esc"]) }
            }

            SectionHeader(text: tr("Connect", "Conectar"))
            Card {
                if let onOpenOnboarding {
                    Button {
                        onOpenOnboarding()
                    } label: {
                        SettingRow(
                            title: tr("Setup guide", "Guía de configuración"),
                            subtitle: tr("Review permissions, model, and Push to Talk", "Revisa permisos, modelo y Mantener para hablar")
                        ) {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    RowDivider()
                }
                Link(destination: URL(string: "https://github.com/forless01")!) {
                    SettingRow(title: "GitHub", subtitle: "@forless01") {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 500, alignment: .topLeading)
        // Large, faint app-icon watermark spanning the window height.
        .background(alignment: .trailing) {
            appLogo
                .resizable()
                .scaledToFit()
                .frame(maxHeight: .infinity)
                .opacity(0.16)
                .offset(x: 90)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Configuration

private struct ConfigurationPanel: View {
    @ObservedObject var updates: AppUpdateService
    @State private var locale = SettingsStore.shared.localeIdentifier
    @State private var restoreClipboard = SettingsStore.shared.restoreClipboard
    @State private var saveHistory = SettingsStore.shared.saveHistory
    @State private var audioInput = SettingsStore.shared.audioInput
    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    @State private var launchAtLoginStatus = SMAppService.mainApp.status
    @State private var launchAtLoginError: String?
    @State private var engine = SettingsStore.shared.enginePreference
    @State private var selectedModelID = SettingsStore.shared.selectedModelID
    @State private var deliveryMode = SettingsStore.shared.dictationDeliveryMode
    @State private var translationTarget = SettingsStore.shared.translationTarget
    @State private var silenceDetection = SettingsStore.shared.silenceDetectionEnabled
    @State private var silenceDuration = SettingsStore.shared.silenceDurationThreshold
    @State private var listeningTimer = SettingsStore.shared.listeningTimer
    @ObservedObject private var shortcuts = ShortcutsStore.shared
    @ObservedObject private var loc = LocalizationStore.shared

    private var localeCodes: [String] {
        let base = TranscriptionLocaleCatalog.locales(for: engine)
        return base.contains(locale) ? base : [locale] + base
    }

    private func localeName(_ code: String) -> String {
        TranscriptionLocaleCatalog.displayName(for: code, in: loc.language)
    }

    var body: some View {
        PanelScaffold(title: tr("Configuration", "Configuración")) {
            AppUpdatesCard(updates: updates)

            SectionHeader(text: tr("Interface", "Interfaz"))
            Card {
                SettingRow(
                    title: tr("App language", "Idioma de la app"),
                    subtitle: tr("Language of the menus, messages and Settings", "Idioma de los menús, los mensajes y Configuración")
                ) {
                    Picker("", selection: $loc.language) {
                        ForEach(AppLanguage.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .settingPicker()
                }
            }

            SectionHeader(text: tr("Transcription", "Transcripción"))
            Card {
                SettingRow(title: tr("Language", "Idioma"), subtitle: languageSubtitle) {
                    Picker("", selection: $locale) {
                        ForEach(localeCodes, id: \.self) { Text(localeName($0)).tag($0) }
                    }
                    .settingPicker()
                    .onChange(of: locale) { _, new in SettingsStore.shared.localeIdentifier = new }
                }
                RowDivider()
                SettingRow(
                    title: tr("Engine", "Motor"),
                    subtitle: tr("Engine change applies to the next dictation", "El cambio de motor se aplica al próximo dictado")
                ) {
                    Picker("", selection: $engine) {
                        ForEach(EnginePreference.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .settingPicker()
                    .onChange(of: engine) { _, new in SettingsStore.shared.enginePreference = new }
                }
                RowDivider()
                SettingRow(
                    title: tr("Dictation mode", "Modo de dictado"),
                    subtitle: liveModeSubtitle
                ) {
                    Picker("", selection: $deliveryMode) {
                        Text(tr("Standard", "Estándar")).tag(DictationDeliveryMode.standard)
                        Text(tr("Live (Beta)", "En vivo (Beta)")).tag(DictationDeliveryMode.live)
                    }
                    .settingPicker()
                    .onChange(of: deliveryMode) { _, new in setDeliveryMode(new) }
                }
                RowDivider()
                SettingRow(
                    title: tr("Translation (Beta)", "Traducción (Beta)"),
                    subtitle: tr(
                        "Detects the spoken language and translates the settled result before delivery",
                        "Detecta el idioma hablado y traduce el resultado definitivo antes de entregarlo"
                    )
                ) {
                    Picker("", selection: $translationTarget) {
                        ForEach(TranslationTarget.allCases, id: \.self) { target in
                            Text(translationTargetName(target)).tag(target)
                        }
                    }
                    .settingPicker()
                    .onChange(of: translationTarget) { _, new in
                        SettingsStore.shared.translationTarget = new
                    }
                }
                RowDivider()
                SettingRow(
                    title: tr("Auto-stop on silence", "Auto-detener por silencio"),
                    subtitle: tr(
                        "Automatically finish dictation after a brief pause in speech",
                        "Finaliza automáticamente el dictado tras una breve pausa al hablar"
                    )
                ) {
                    Toggle("", isOn: $silenceDetection)
                        .labelsHidden()
                        .onChange(of: silenceDetection) { _, value in
                            SettingsStore.shared.silenceDetectionEnabled = value
                        }
                }
                if silenceDetection {
                    RowDivider()
                    SettingRow(
                        title: tr("Silence duration", "Duración de silencio"),
                        subtitle: tr("How long to wait after you stop speaking", "Tiempo de espera tras dejar de hablar")
                    ) {
                        Picker("", selection: $silenceDuration) {
                            Text("1.0s").tag(1.0)
                            Text("1.5s").tag(1.5)
                            Text("2.0s").tag(2.0)
                            Text("3.0s").tag(3.0)
                        }
                        .settingPicker()
                        .onChange(of: silenceDuration) { _, value in
                            SettingsStore.shared.silenceDurationThreshold = value
                        }
                    }
                }
                RowDivider()
                SettingRow(
                    title: StatusMenuCopy(language: loc.language).listeningTimer,
                    subtitle: StatusMenuCopy(language: loc.language).listeningTimerDetail
                ) {
                    Picker("", selection: $listeningTimer) {
                        ForEach(ListeningTimer.allCases, id: \.self) {
                            Text(StatusMenuCopy(language: loc.language).timerLabel($0)).tag($0)
                        }
                    }
                    .settingPicker()
                    .onChange(of: listeningTimer) { _, new in SettingsStore.shared.listeningTimer = new }
                }
                RowDivider()
                SettingRow(title: StatusMenuCopy(language: loc.language).listenTo, subtitle: inputSubtitle) {
                    HStack(spacing: 8) {
                        if audioInput.isPlayback {
                            Button(tr("Permission…", "Permiso…")) {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                            }
                            .controlSize(.small)
                        }
                        AudioInputPicker(selection: $audioInput, copy: StatusMenuCopy(language: loc.language))
                            .settingPicker()
                            .onChange(of: audioInput) { _, new in SettingsStore.shared.audioInput = new }
                    }
                }
            }

            SectionHeader(text: tr("Behavior", "Comportamiento"))
            Card {
                SettingRow(title: tr("Restore clipboard after pasting", "Restaurar portapapeles tras pegar")) {
                    Toggle("", isOn: $restoreClipboard).labelsHidden()
                        .onChange(of: restoreClipboard) { _, new in SettingsStore.shared.restoreClipboard = new }
                }
                RowDivider()
                SettingRow(
                    title: tr("Save dictation history", "Guardar historial de dictado"),
                    subtitle: tr(
                        "Off keeps transcribed text off disk and clears existing history",
                        "Apagado mantiene el texto fuera del disco y borra el historial existente")
                ) {
                    Toggle("", isOn: $saveHistory).labelsHidden()
                        .onChange(of: saveHistory) { _, new in
                            SettingsStore.shared.saveHistory = new
                            if !new { HistoryStore.shared.clear() }
                        }
                }
                RowDivider()
                SettingRow(
                    title: tr("Launch at login", "Abrir al iniciar sesión"),
                    subtitle: launchAtLoginSubtitle
                ) {
                    Toggle("", isOn: $launchAtLogin).labelsHidden()
                        .onChange(of: launchAtLogin) { _, new in setLaunchAtLogin(new) }
                }
            }

            SectionHeader(text: tr("Permissions", "Permisos"))
            Card {
                SettingRow(
                    title: tr("Accessibility", "Accesibilidad"),
                    subtitle: tr(
                        "Required to paste into apps and for modifier-only Push to Talk",
                        "Necesario para pegar en apps y para Mantener para hablar solo con modificadores")
                ) {
                    AccessibilityStatus()
                }
            }

            SectionHeader(text: tr("Keyboard Shortcuts", "Atajos de teclado"))
            Card {
                SettingRow(
                    title: tr("Toggle Recording", "Activar/desactivar grabación"), subtitle: tr("Starts and stops recordings", "Inicia y detiene la grabación")
                ) {
                    ShortcutRecorder(combo: shortcuts.toggle) { combo in
                        if let combo { shortcuts.toggle = combo }
                    }
                }
                RowDivider()
                SettingRow(
                    title: tr("Push to Talk", "Mantener para hablar"),
                    subtitle: tr("Hold to record, release when done", "Mantén para grabar, suelta al terminar")
                ) {
                    ShortcutRecorder(
                        combo: shortcuts.pushToTalk,
                        placeholder: tr("Off", "Apagado"),
                        allowsClear: true
                    ) { combo in
                        shortcuts.pushToTalk = combo
                    }
                }
                RowDivider()
                SettingRow(title: tr("Change Mode", "Cambiar modo"), subtitle: tr("Cycles to the next mode", "Pasa al siguiente modo")) {
                    ShortcutRecorder(combo: shortcuts.cycleMode) { combo in
                        if let combo { shortcuts.cycleMode = combo }
                    }
                }
                RowDivider()
                SettingRow(title: tr("Cancel Recording", "Cancelar grabación"), subtitle: tr("Discards the active recording", "Descarta la grabación activa")) {
                    Shortcut(keys: ["esc"])
                }
                if let issue = shortcuts.issue {
                    RowDivider()
                    Text(shortcutIssueText(issue))
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(12)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nuviOutputPreferencesDidChange)) { _ in
            deliveryMode = SettingsStore.shared.dictationDeliveryMode
            translationTarget = SettingsStore.shared.translationTarget
            listeningTimer = SettingsStore.shared.listeningTimer
            audioInput = SettingsStore.shared.audioInput
        }
        .onReceive(NotificationCenter.default.publisher(for: .nuviTranscriptionConfigurationDidChange)) { _ in
            engine = SettingsStore.shared.enginePreference
            selectedModelID = SettingsStore.shared.selectedModelID
        }
        .onAppear {
            syncSystemState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            syncSystemState()
        }
    }

    private func syncSystemState() {
        engine = SettingsStore.shared.enginePreference
        selectedModelID = SettingsStore.shared.selectedModelID
        launchAtLoginStatus = SMAppService.mainApp.status
        launchAtLogin = (launchAtLoginStatus == .enabled)
    }

    private func shortcutIssueText(_ issue: ShortcutsStore.Issue) -> String {
        switch issue {
        case .conflict:
            return tr(
                "This shortcut is already assigned to another action. Your previous shortcut was kept.",
                "Este atajo ya está asignado a otra acción. Se conservó el atajo anterior.")
        case .unsupported:
            return tr(
                "This shortcut would take a key you type with. Add ⌘, ⌥ or ⌃ (fn only works alone), or use a function key. Your previous shortcut was kept.",
                "Este atajo ocuparía una tecla con la que escribes. Agrega ⌘, ⌥ o ⌃ (fn solo funciona sola) o usa una tecla de función. Se conservó el atajo anterior."
            )
        case .savedShortcutIgnored:
            return tr(
                "A shortcut you had saved is off because it took a key you type with. Choose another one.",
                "Un atajo que tenías guardado está desactivado porque ocupaba una tecla con la que escribes. Elige otro.")
        case .registrationFailed:
            return tr(
                "A shortcut could not be activated. Check Accessibility permission or choose a different shortcut.",
                "No se pudo activar un atajo. Revisa el permiso de Accesibilidad o elige otro atajo.")
        }
    }

    private var languageSubtitle: String? {
        switch engine {
        case .parakeet:
            return tr(
                "Parakeet detects the language by itself. Parakeet v2 only understands English.",
                "Parakeet detecta el idioma por sí solo. Parakeet v2 solo entiende inglés.")
        case .whisperKit:
            return tr(
                "Choose Auto-detect for any of Whisper's 99 languages, or pin a specific one.",
                "Elige Detectar automáticamente para cualquiera de los 99 idiomas de Whisper, o fija uno.")
        case .speechAnalyzer, .auto:
            return nil
        }
    }

    private var liveModeSubtitle: String {
        StatusMenuCopy(language: loc.language).liveDetail(
            for: engine,
            modelID: selectedModelID
        )
    }

    private func translationTargetName(_ target: TranslationTarget) -> String {
        StatusMenuCopy(language: loc.language).translationLabel(target)
    }

    private func setDeliveryMode(_ mode: DictationDeliveryMode) {
        if mode == .live, !LiveModeConfirmation.requestIfNeeded() {
            deliveryMode = SettingsStore.shared.dictationDeliveryMode
            return
        }
        SettingsStore.shared.dictationDeliveryMode = mode
    }

    private var inputSubtitle: String {
        audioInput.isPlayback
            ? tr(
                "macOS asks for permission the first time. If nothing is transcribed, allow Nuvi under Screen & System Audio Recording.",
                "macOS pide permiso la primera vez. Si no se transcribe nada, autoriza a Nuvi en Grabación de pantalla y audio del sistema.")
            : tr(
                "Automatic keeps your Bluetooth headphones at full quality; their own microphone lowers it",
                "Automático mantiene la calidad de tus auriculares Bluetooth; usar su micrófono la reduce")
    }

    private var launchAtLoginSubtitle: String {
        if let launchAtLoginError { return launchAtLoginError }

        switch launchAtLoginStatus {
        case .enabled:
            return tr("Enabled for the installed app", "Activado para la app instalada")
        case .requiresApproval:
            return tr("Needs approval in System Settings > Login Items", "Requiere aprobación en Ajustes del Sistema > Ítems de inicio")
        case .notRegistered:
            return tr("Disabled", "Desactivado")
        case .notFound:
            return tr("Install Nuvi.app in /Applications to enable", "Instala Nuvi.app en /Aplicaciones para activarlo")
        @unknown default:
            return tr("Unknown login item status", "Estado de ítem de inicio desconocido")
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NuviLog.write("Nuvi: launch-at-login toggle failed: \(error)")
            launchAtLoginError = tr("Could not update login item", "No se pudo actualizar el ítem de inicio")
        }

        launchAtLoginStatus = SMAppService.mainApp.status
        launchAtLogin = (launchAtLoginStatus == .enabled)
    }
}

// MARK: - Appearance (ferrofluid live tuning)

private struct AppearancePanel: View {
    @ObservedObject private var store = FerrofluidSettingsStore.shared
    @ObservedObject private var loc = LocalizationStore.shared
    @StateObject private var mic = FerrofluidMicProbe()
    @State private var showPill = SettingsStore.shared.showPill
    @State private var showMenuBarStatus = SettingsStore.shared.showMenuBarStatus
    @State private var pillPosition = SettingsStore.shared.pillPosition

    var body: some View {
        PanelScaffold(title: tr("Appearance", "Apariencia")) {
            SectionHeader(text: tr("Visibility", "Visibilidad"))
            Card {
                SettingRow(
                    title: tr("Show transcription pill", "Mostrar pill de transcripción"),
                    subtitle: tr(
                        "Display the floating listening and completion indicator",
                        "Muestra el indicador flotante de escucha y finalización"
                    )
                ) {
                    Toggle("", isOn: $showPill)
                        .labelsHidden()
                        .onChange(of: showPill) { _, value in
                            SettingsStore.shared.showPill = value
                        }
                }
                RowDivider()
                SettingRow(
                    title: tr("Show status in menu bar", "Mostrar estado en la barra de menú"),
                    subtitle: tr(
                        "Only while the pill is hidden: Listening, LIVE and the result",
                        "Solo cuando la píldora está oculta: Escuchando, LIVE y el resultado"
                    )
                ) {
                    Toggle("", isOn: $showMenuBarStatus)
                        .labelsHidden()
                        .onChange(of: showMenuBarStatus) { _, value in
                            SettingsStore.shared.showMenuBarStatus = value
                        }
                }
                .disabled(showPill)
                .opacity(showPill ? 0.4 : 1)
            }

            SectionHeader(text: tr("Pill Placement", "Ubicación de la píldora"))
            Card {
                PillPlacementPreviewView(selectedPosition: $pillPosition)
            }

            SectionHeader(text: tr("Ferrofluid Visualizer", "Visualizador de ferrofluido"))
            Card {
                HStack(alignment: .top, spacing: 28) {
                    preview
                    VStack(alignment: .leading, spacing: 14) {
                        stylePickerRow
                        RowDivider().padding(.horizontal, -14)
                        presetRow
                        RowDivider().padding(.horizontal, -14)
                        brandPaletteRow
                        RowDivider().padding(.horizontal, -14)
                        slider(tr("Sensitivity", "Sensibilidad"), value: $store.settings.sensitivity, range: 0.2...3.0)
                        slider(tr("Core responsiveness", "Sensibilidad del núcleo"), value: $store.settings.coreSensitivity, range: 0.2...3.0)
                        slider(tr("Droplet responsiveness", "Sensibilidad de las gotas"), value: $store.settings.dropletSensitivity, range: 0.2...3.0)
                        slider(tr("Core size", "Tamaño del núcleo"), value: $store.settings.coreSize, range: 0.05...0.4)
                        slider(tr("Reach", "Alcance"), value: $store.settings.reach, range: 0.1...1.2)
                        slider(tr("Viscosity", "Viscosidad"), value: $store.settings.viscosity, range: 0.005...0.12)
                        slider(tr("Speed", "Velocidad"), value: $store.settings.speed, range: 0.1...3)
                        if store.settings.style == .spikes {
                            slider(tr("Spikiness", "Puntas"), value: $store.settings.spikiness, range: 1...8)
                            slider(tr("Spikes", "Espigas"), value: $store.settings.spikeCount, range: 3...14, step: 1)
                        }
                        Button(tr("Reset to default", "Restablecer valores")) { store.reset() }
                            .padding(.top, 2)
                    }
                }
                .padding(16)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nuviPillPositionDidChange)) { _ in
            pillPosition = SettingsStore.shared.pillPosition
        }
    }

    private var stylePickerRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("Style", "Estilo visual"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Picker("", selection: $store.settings.style) {
                ForEach(FerrofluidStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private var presetRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("Presets", "Presets"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(FerrofluidSettings.presets) { preset in
                    Button(preset.name) { store.settings = preset.settings }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
    }

    private var brandPaletteRow: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(tr("Brand palette", "Paleta de marca"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                paletteSwatch(NuviPalette.softWhite, label: "#F4F5F7")
                paletteSwatch(NuviPalette.charcoal, label: "#0F1116")
                paletteSwatch(NuviPalette.lavender, label: "#B89BFF")
            }
        }
    }

    private func paletteSwatch(_ color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 13, height: 13)
                .overlay(Circle().strokeBorder(NuviPalette.softWhite.opacity(0.18), lineWidth: 0.5))
            Text(label).font(.system(size: 10, design: .monospaced))
        }
    }

    private var preview: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(NuviPalette.softWhite)
                FerrofluidView(
                    level: mic.active ? mic.level : 0,
                    spectrum: mic.active ? mic.spectrum : .zero,
                    settings: store.settings,
                    simulate: !mic.active
                )
                .clipShape(Circle())
            }
            .frame(width: 150, height: 150)
            .overlay(Circle().strokeBorder(NuviPalette.softWhite.opacity(0.12), lineWidth: 1))
            .shadow(color: NuviPalette.charcoal.opacity(0.4), radius: 8, y: 2)

            Button {
                mic.toggle()
            } label: {
                Label(
                    mic.active ? tr("Stop", "Detener") : tr("Test with real sound", "Probar con sonido real"),
                    systemImage: mic.active ? "stop.fill" : "waveform"
                )
                .font(.system(size: 12))
            }
            .buttonStyle(.bordered)

            if mic.active, !mic.heard, mic.input.isPlayback {
                Text(
                    tr(
                        "Play something on this Mac. If it stays still,\ncheck Nuvi's system audio permission.",
                        "Reproduce algo en esta Mac. Si no se mueve,\nrevisa el permiso de audio del sistema.")
                )
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }

            if mic.denied {
                Text(
                    tr(
                        "Microphone access denied.\nEnable it in System Settings.",
                        "Acceso al micrófono denegado.\nActívalo en Ajustes del Sistema.")
                )
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
        }
        .onDisappear { mic.stop() }
    }

    private func slider(
        _ title: String, value: Binding<Float>,
        range: ClosedRange<Float>, step: Float? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.system(size: 12))
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if let step {
                Slider(value: value, in: range, step: step)
            } else {
                Slider(value: value, in: range)
            }
        }
    }
}

// MARK: - Pill Placement Mini-Screen Preview

private struct PillPlacementPreviewView: View {
    @Binding var selectedPosition: PillPosition

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr("Anchor point", "Punto de anclaje"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(NuviPalette.softWhite)
                    Text(
                        tr(
                            "Click any anchor to pin the pill, or drag the pill freely on screen.",
                            "Haz clic en un punto para anclar la píldora, o arrástrala libremente."
                        )
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }

                Spacer()

                // Active position indicator badge
                HStack(spacing: 6) {
                    Circle()
                        .fill(selectedPosition.isCustom ? NuviPalette.softWhite : NuviPalette.lavender)
                        .frame(width: 7, height: 7)
                    Text(selectedPosition.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(NuviPalette.softWhite)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(NuviPalette.softWhite.opacity(0.08))
                .clipShape(Capsule())
            }

            // Mini-Screen display
            ZStack {
                // Outer bezel
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 24 / 255, green: 26 / 255, blue: 32 / 255),
                                Color(red: 16 / 255, green: 18 / 255, blue: 23 / 255)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(NuviPalette.softWhite.opacity(0.12), lineWidth: 1)
                    )

                // Top notch hint
                VStack {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.black.opacity(0.85))
                        .frame(width: 38, height: 7)
                        .padding(.top, 1)
                    Spacer()
                }

                // Interactive safe area with 17 anchor dots + custom indicator
                GeometryReader { geo in
                    let padX: CGFloat = 24
                    let padY: CGFloat = 20
                    let safeW = max(1, geo.size.width - 2 * padX)
                    let safeH = max(1, geo.size.height - 2 * padY)

                    // Subtle dashed safe boundary guide
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            NuviPalette.softWhite.opacity(0.06),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 4])
                        )
                        .frame(width: safeW, height: safeH)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)

                    // 17 preset anchor dots
                    ForEach(PillPosition.allPresets, id: \.self) { preset in
                        let coords = preset.normalizedCoordinates
                        let px = padX + safeW * CGFloat(coords.xRatio)
                        let py = padY + safeH * CGFloat(coords.yRatio)
                        let isSelected = (selectedPosition == preset)

                        AnchorDotView(
                            preset: preset,
                            isSelected: isSelected,
                            action: {
                                selectedPosition = preset
                                SettingsStore.shared.pillPosition = preset
                            }
                        )
                        .position(x: px, y: py)
                    }

                    // Custom indicator if dragged
                    if case .custom(let rx, let ry) = selectedPosition {
                        let cx = padX + safeW * CGFloat(rx)
                        let cy = padY + safeH * CGFloat(ry)

                        CustomIndicatorDotView()
                            .position(x: cx, y: cy)
                    }
                }
            }
            .frame(height: 180)
            .frame(maxWidth: .infinity)
        }
        .padding(16)
    }
}

private struct AnchorDotView: View {
    let preset: PillPosition
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                // Generous 26x26 hit area
                Color.clear
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())

                // Selection aura
                if isSelected {
                    Circle()
                        .stroke(NuviPalette.lavender, lineWidth: 2)
                        .frame(width: 18, height: 18)
                        .shadow(color: NuviPalette.lavender.opacity(0.6), radius: 4)
                }

                // Dot
                Circle()
                    .fill(
                        isSelected
                            ? NuviPalette.lavender
                            : (isHovered ? NuviPalette.softWhite : NuviPalette.softWhite.opacity(0.35))
                    )
                    .frame(
                        width: isSelected ? 10 : (isHovered ? 9 : 7),
                        height: isSelected ? 10 : (isHovered ? 9 : 7)
                    )
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .help(preset.displayName)
    }
}

private struct CustomIndicatorDotView: View {
    var body: some View {
        ZStack {
            // Diamond ring
            Rectangle()
                .stroke(NuviPalette.lavender.opacity(0.7), lineWidth: 1.5)
                .frame(width: 16, height: 16)
                .rotationEffect(.degrees(45))

            // Diamond center
            Rectangle()
                .fill(NuviPalette.softWhite)
                .frame(width: 8, height: 8)
                .rotationEffect(.degrees(45))
                .shadow(color: NuviPalette.lavender.opacity(0.8), radius: 4)
        }
        .help(tr("Custom (dragged)", "Personalizada (arrastrada)"))
    }
}

// MARK: - Vocabulary

private struct VocabularyPanel: View {
    @ObservedObject private var store = VocabularyStore.shared
    @ObservedObject private var loc = LocalizationStore.shared

    private var wordIndices: [Int] {
        store.rules.indices.filter { !store.rules[$0].isSnippet }
    }

    private var snippetIndices: [Int] {
        store.rules.indices.filter { store.rules[$0].isSnippet }
    }

    var body: some View {
        PanelScaffold(title: tr("Vocabulary", "Vocabulario")) {
            Text(
                tr(
                    "Fix spelling for names and jargon, or define voice snippets that expand spoken triggers into emails, links, or templates.",
                    "Corrige nombres y jerga, o crea snippets por voz que expanden frases disparadoras en correos, enlaces o plantillas.")
            )
            .font(.system(size: 13))
            .foregroundStyle(.secondary)

            SectionHeader(text: tr("Replacements", "Reemplazos"))
            Card {
                if wordIndices.isEmpty {
                    Text(tr("No terms yet", "Aún no hay términos"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                } else {
                    ForEach(Array(wordIndices.enumerated()), id: \.element) { pos, idx in
                        if pos > 0 { RowDivider() }
                        HStack(spacing: 8) {
                            TextField(tr("Heard", "Escuchado"), text: $store.rules[idx].from).textFieldStyle(.roundedBorder)
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            TextField(tr("Replace with", "Reemplazar por"), text: $store.rules[idx].to).textFieldStyle(.roundedBorder)
                            RowIconButton(title: tr("Delete", "Eliminar"), symbol: "trash", role: .destructive) {
                                store.delete(store.rules[idx])
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                }
            }

            Button {
                store.add(isSnippet: false)
            } label: {
                Label(tr("Add term", "Agregar término"), systemImage: "plus")
            }
            .buttonStyle(.bordered)

            SectionHeader(text: tr("Voice Snippets", "Snippets por voz"))
            Card {
                if snippetIndices.isEmpty {
                    Text(
                        tr(
                            "Say a trigger phrase like “my email” or “meeting link” to expand it automatically.",
                            "Di una frase disparadora como «mi correo» o «link de reunión» para expandirla automáticamente."
                        )
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                } else {
                    ForEach(Array(snippetIndices.enumerated()), id: \.element) { pos, idx in
                        if pos > 0 { RowDivider() }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                TextField(tr("Trigger phrase (e.g. my email)", "Frase disparadora (ej. mi correo)"), text: $store.rules[idx].from)
                                    .textFieldStyle(.roundedBorder)
                                RowIconButton(title: tr("Delete", "Eliminar"), symbol: "trash", role: .destructive) {
                                    store.delete(store.rules[idx])
                                }
                            }
                            TextField(
                                tr("Expanded text (supports multiple lines)", "Texto expandido (admite varias líneas)"),
                                text: $store.rules[idx].to,
                                axis: .vertical
                            )
                            .lineLimit(2...5)
                            .textFieldStyle(.roundedBorder)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }

            Button {
                store.add(isSnippet: true)
            } label: {
                Label(tr("Add snippet", "Agregar snippet"), systemImage: "plus")
            }
            .buttonStyle(.bordered)
        }
    }
}

private struct AccessibilityStatus: View {
    @State private var trusted = TextInjector.isTrusted
    @ObservedObject private var loc = LocalizationStore.shared

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(NuviPalette.lavender)
            Text(trusted ? tr("Granted", "Concedido") : tr("Not granted", "No concedido"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if !trusted {
                Button(tr("Grant…", "Conceder…")) {
                    TextInjector.ensureAccessibilityPermission()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
                .controlSize(.small)
            }
        }
        .onAppear { trusted = TextInjector.isTrusted }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            trusted = TextInjector.isTrusted
        }
    }
}

// MARK: - Sound

private struct SoundPanel: View {
    @State private var enabled = SettingsStore.shared.soundEffects
    @State private var duckAudio = SettingsStore.shared.duckAudioDuringDictation
    @State private var audioInput = SettingsStore.shared.audioInput
    @ObservedObject private var loc = LocalizationStore.shared

    var body: some View {
        PanelScaffold(title: tr("Sound", "Sonido")) {
            SectionHeader(text: tr("Sound Effects", "Efectos de sonido"))
            Card {
                SettingRow(
                    title: tr("Play sounds", "Reproducir sonidos"),
                    subtitle: tr("Subtle cues when recording starts, stops, and text is inserted", "Señales sutiles al iniciar, detener e insertar texto")
                ) {
                    Toggle("", isOn: $enabled).labelsHidden()
                        .onChange(of: enabled) { _, new in SettingsStore.shared.soundEffects = new }
                }
            }

            SectionHeader(text: tr("Audio Ducking", "Atenuación de audio"))
            Card {
                SettingRow(
                    title: tr("Duck other audio", "Atenuar otros audios"),
                    subtitle: tr(
                        "Temporarily lowers output volume while dictating and restores it when finished",
                        "Reduce temporalmente el volumen de salida mientras dictas y lo restaura al terminar"
                    )
                ) {
                    Toggle("", isOn: $duckAudio)
                        .labelsHidden()
                        .onChange(of: duckAudio) { _, new in
                            SettingsStore.shared.duckAudioDuringDictation = new
                        }
                }
                // Nuvi never turns down the audio it is transcribing.
                .disabled(audioInput.isPlayback)
                .opacity(audioInput.isPlayback ? 0.4 : 1)
            }

            SectionHeader(text: tr("Sound Mapping", "Asignación de sonidos"))
            Card {
                ForEach(Array(SoundEvent.allCases.enumerated()), id: \.element) { index, event in
                    if index > 0 { RowDivider() }
                    SoundPresetRow(event: event)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nuviOutputPreferencesDidChange)) { _ in
            duckAudio = SettingsStore.shared.duckAudioDuringDictation
            audioInput = SettingsStore.shared.audioInput
        }
    }
}

private struct SoundPresetRow: View {
    let event: SoundEvent
    @State private var preset: SoundPreset

    init(event: SoundEvent) {
        self.event = event
        _preset = State(initialValue: SettingsStore.shared.soundPreset(for: event))
    }

    var body: some View {
        SettingRow(title: event.title, subtitle: event.subtitle) {
            HStack(spacing: 8) {
                Picker("", selection: $preset) {
                    ForEach(SoundPreset.allCases, id: \.self) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .settingPicker()
                .onChange(of: preset) { _, new in
                    SettingsStore.shared.setSoundPreset(new, for: event)
                }

                RowIconButton(title: tr("Preview sound", "Escuchar sonido"), symbol: "play.fill") {
                    NuviSound.preview(preset)
                }
            }
        }
    }
}

// MARK: - Modes

private struct ModesPanel: View {
    @ObservedObject private var store = ModesStore.shared
    @ObservedObject private var shortcuts = ShortcutsStore.shared
    @ObservedObject private var loc = LocalizationStore.shared
    @StateObject private var appStore = RunningAppsStore()

    var body: some View {
        PanelScaffold(title: tr("Modes", "Modos")) {
            Text(
                tr(
                    "Context profiles applied after transcription. Pick the active one here or in the menu bar, cycle it anywhere with \(shortcuts.cycleMode.displayString), or bind a mode to an app so it activates automatically.",
                    "Perfiles de contexto aplicados después de transcribir. Elige el activo aquí o en la barra de menú, cámbialo desde cualquier lugar con \(shortcuts.cycleMode.displayString), o asocia un modo a una app para que se active automáticamente."
                )
            )
            .font(.system(size: 13))
            .foregroundStyle(.secondary)

            SectionHeader(text: tr("Active mode", "Modo activo"))
            Card {
                SettingRow(title: tr("Active", "Activo"), subtitle: store.activeMode.summary(in: loc.language)) {
                    Picker("", selection: $store.activeModeID) {
                        ForEach(store.modes) { Text($0.name).tag($0.id) }
                    }
                    .settingPicker()
                }
            }

            SectionHeader(text: tr("All modes", "Todos los modos"))
            ForEach($store.modes) { $mode in
                ModeEditor(
                    mode: $mode,
                    apps: appStore.apps,
                    canDelete: store.modes.count > 1,
                    onDelete: { store.delete(mode) })
            }

            Menu {
                Button(tr("Empty mode", "Modo vacío")) { store.add() }
                Divider()
                ForEach(Mode.starters(in: loc.language).dropFirst()) { starter in
                    Button("\(starter.name): \(starter.summary(in: loc.language))") { store.add(starter) }
                }
                Divider()
                ForEach(Mode.smartTemplates(in: loc.language)) { template in
                    Button("\(template.name): \(template.summary(in: loc.language))") { store.add(template) }
                }
            } label: {
                Label(tr("Add mode", "Agregar modo"), systemImage: "plus")
            }
            .fixedSize()
        }
        .onAppear { appStore.refresh() }
    }
}

private struct ModeEditor: View {
    @Binding var mode: Mode
    let apps: [AppInfo]
    let canDelete: Bool
    let onDelete: () -> Void
    @ObservedObject private var loc = LocalizationStore.shared

    var body: some View {
        Card {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField(tr("Mode name", "Nombre del modo"), text: $mode.name).textFieldStyle(.roundedBorder)
                    if canDelete {
                        RowIconButton(title: tr("Delete", "Eliminar"), symbol: "trash", role: .destructive, action: onDelete)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 11)

                RowDivider()
                SettingRow(title: tr("Formatting", "Formato")) {
                    Picker("", selection: $mode.formatting) {
                        ForEach(TextFormatting.allCases, id: \.self) { Text($0.label(in: loc.language)).tag($0) }
                    }
                    .settingPicker()
                }

                RowDivider()
                SettingRow(
                    title: tr("Remove the final period", "Quitar el punto final"),
                    subtitle: tr("As people write in a chat", "Como se escribe en un chat")
                ) {
                    Toggle("", isOn: $mode.dropsFinalPeriod).labelsHidden()
                }

                RowDivider()
                SettingRow(
                    title: tr("Remove filler words", "Quitar muletillas"),
                    subtitle: tr("Strips spoken pauses like um, uh, eh, and mmm", "Elimina pausas habladas como eh, em, mmm y um")
                ) {
                    Toggle("", isOn: $mode.removesFillerWords).labelsHidden()
                }

                RowDivider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(tr("On-device AI rewrite (optional)", "Reescritura con IA local (opcional)"))
                            .font(.system(size: 13))
                        Spacer()
                        Text(
                            OnDeviceTextPolisher.isAvailable
                                ? tr("Apple Intelligence ready", "Apple Intelligence listo")
                                : tr("Unavailable on this Mac", "No disponible en esta Mac")
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(OnDeviceTextPolisher.isAvailable ? NuviPalette.lavender : .secondary)
                    }
                    TextField(
                        tr("e.g. Rewrite as a concise professional email", "ej. Reescribe como un correo profesional conciso"),
                        text: $mode.aiPrompt
                    )
                    .textFieldStyle(.roundedBorder)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)

                RowDivider()
                SettingRow(title: tr("Use vocabulary", "Usar vocabulario")) {
                    Toggle("", isOn: $mode.useVocabulary).labelsHidden()
                }

                RowDivider()
                HStack(spacing: 8) {
                    TextField(tr("Prefix", "Prefijo"), text: $mode.prefix).textFieldStyle(.roundedBorder)
                    TextField(tr("Suffix", "Sufijo"), text: $mode.suffix).textFieldStyle(.roundedBorder)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)

                RowDivider()
                SettingRow(
                    title: tr("Auto-activate for app", "Auto-activar por app"),
                    subtitle: tr("Selected automatically when this app is frontmost", "Se selecciona automáticamente cuando esta app está al frente")
                ) {
                    Picker(
                        "",
                        selection: Binding(
                            get: { mode.autoActivateBundleID ?? "" },
                            set: { mode.autoActivateBundleID = $0.isEmpty ? nil : $0 }
                        )
                    ) {
                        Text(tr("None", "Ninguna")).tag("")
                        ForEach(apps, id: \.bundleID) { Text($0.name).tag($0.bundleID) }
                        // The bound app may not be running; without its tag the menu would be blank.
                        if let id = mode.autoActivateBundleID, !apps.contains(where: { $0.bundleID == id }) {
                            Text(AppInfo.installedName(bundleID: id)).tag(id)
                        }
                    }
                    .settingPicker()
                }
            }
        }
    }
}

private struct AppInfo: Hashable {
    let name: String
    let bundleID: String

    static func installedName(bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path)
    }
}

@MainActor
private final class RunningAppsStore: ObservableObject {
    @Published private(set) var apps: [AppInfo] = []

    func refresh() {
        apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .map { AppInfo(name: $0.localizedName ?? $0.bundleIdentifier!, bundleID: $0.bundleIdentifier!) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

// MARK: - History

private struct HistoryPanel: View {
    @ObservedObject private var store = HistoryStore.shared
    @ObservedObject private var loc = LocalizationStore.shared
    @State private var query = ""
    @State private var retention = SettingsStore.shared.historyRetention
    @State private var periodToConfirm: HistoryRetention?

    private var filtered: [HistoryEntry] {
        guard !query.isEmpty else { return store.entries }
        return store.entries.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        PanelScaffold(title: tr("History", "Historial")) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tr("Search history", "Buscar en el historial"), text: $query).textFieldStyle(.plain)
                Spacer()
                Button(tr("Clear all", "Borrar todo"), role: .destructive) { store.clear() }
                    .disabled(store.entries.isEmpty && store.lastPersistenceError == nil)
            }
            .padding(10)
            .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))

            Card {
                SettingRow(title: tr("Delete everything automatically", "Borrar todo automáticamente"), subtitle: retentionDetail) {
                    Picker("", selection: Binding(get: { retention }, set: choose)) {
                        ForEach(HistoryRetention.allCases, id: \.self) { Text(Self.label($0)).tag($0) }
                    }
                    .settingPicker()
                }
            }
            .alert(
                tr("Delete the history now?", "¿Borrar el historial ahora?"),
                isPresented: Binding(get: { periodToConfirm != nil }, set: { if !$0 { periodToConfirm = nil } }),
                presenting: periodToConfirm
            ) { period in
                Button(tr("Delete all", "Borrar todo"), role: .destructive) { apply(period) }
                Button(tr("Cancel", "Cancelar"), role: .cancel) {}
            } message: { _ in
                Text(
                    tr(
                        "There is text older than that period, so the whole history will be deleted now. This cannot be undone.",
                        "Hay texto más antiguo que ese plazo, así que se borrará ahora todo el historial. No se puede deshacer."))
            }

            if let error = store.lastPersistenceError {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        tr("History could not be saved or fully removed", "No se pudo guardar o eliminar completamente el historial"),
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.callout.weight(.semibold))
                    Text(error).font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text(tr("Use Clear all to retry removing stored history.", "Usa Borrar todo para volver a intentar eliminar el historial guardado."))
                        .font(.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))
            }

            if filtered.isEmpty {
                ContentUnavailableView(tr("No transcriptions yet", "Aún no hay transcripciones"), systemImage: "clock")
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                VStack(spacing: 8) {
                    ForEach(filtered) { entry in entryRow(entry) }
                }
            }
        }
    }

    private static func label(_ retention: HistoryRetention) -> String {
        switch retention {
        case .never: return tr("Never", "Nunca")
        case .hour: return tr("Every hour", "Cada hora")
        case .day: return tr("Every 24 hours", "Cada 24 horas")
        case .week: return tr("Every 7 days", "Cada 7 días")
        case .month: return tr("Every 30 days", "Cada 30 días")
        }
    }

    private var retentionDetail: String {
        if retention == .never {
            return tr("The text stays until you delete it", "El texto se queda hasta que lo borres")
        }
        guard let date = store.nextDeletion else {
            return tr("The time starts with your next dictation", "El tiempo empieza con tu próximo dictado")
        }
        let when = date.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: loc.language.rawValue)))
        return tr("All of it will be deleted on \(when)", "Se borrará completo el \(when)")
    }

    private func choose(_ period: HistoryRetention) {
        if store.wouldDeleteNow(with: period) { periodToConfirm = period } else { apply(period) }
    }

    private func apply(_ period: HistoryRetention) {
        retention = period
        SettingsStore.shared.historyRetention = period
        store.applyRetention()
    }

    private func entryRow(_ entry: HistoryEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.text).font(.system(size: 13)).lineLimit(3)
            HStack {
                Text(entry.date, format: .relative(presentation: .named))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                RowIconButton(title: tr("Copy", "Copiar"), symbol: "doc.on.doc") { copy(entry.text) }
                RowIconButton(title: tr("Delete", "Eliminar"), symbol: "trash", role: .destructive) { store.delete(entry) }
            }
        }
        .padding(12)
        .background(NuviTheme.card, in: RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: NuviTheme.cardRadius, style: .continuous).strokeBorder(NuviTheme.cardStroke, lineWidth: 1))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
