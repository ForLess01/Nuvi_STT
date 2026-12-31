import AppKit

struct StatusMenuCopy: Equatable {
    let language: AppLanguage

    private func text(_ en: String, _ es: String) -> String {
        language == .spanish ? es : en
    }

    var page: String { text("Page", "Página") }
    func pageLabel(_ page: MenuPopupModel.Page) -> String {
        switch page {
        case .dictation: return dictation
        case .settings: return text("Settings", "Ajustes")
        }
    }
    func toggleLabel(for state: DictationState) -> String {
        switch state {
        case .preparing, .listening: return text("Stop Dictation", "Detener dictado")
        case .transcribing: return text("Transcribing…", "Transcribiendo…")
        case .idle, .inserted, .copied, .notice, .error: return text("Start Dictation", "Iniciar dictado")
        }
    }
    var listenTo: String { text("Listen to", "Escuchar") }
    var listenToDetail: String {
        text(
            "A microphone, or what this Mac is playing: a call, a video, a voice note",
            "Un micrófono, o lo que suena en esta Mac: una llamada, un video, una nota de voz"
        )
    }
    func automaticInput(_ name: String?) -> String { named(text("Automatic", "Automático"), name) }
    func defaultInput(_ name: String?) -> String { named(text("System default", "Predeterminado del sistema"), name) }
    private func named(_ title: String, _ name: String?) -> String { name.map { "\(title) (\($0))" } ?? title }
    var inputDevices: String { text("Input devices", "Dispositivos de entrada") }
    var virtualDevices: String { text("Virtual devices", "Dispositivos virtuales") }
    var playingOnThisMac: String { text("Playing on this Mac", "Lo que suena en esta Mac") }
    var systemAudio: String { text("System audio", "Audio del sistema") }
    var disconnectedDevice: String { text("Disconnected device", "Dispositivo desconectado") }
    var listeningTimer: String { text("Timer", "Cronómetro") }
    var listeningTimerDetail: String {
        text(
            "Shows the listening time in the pill, or counts down and ends the dictation",
            "Muestra el tiempo de escucha en la píldora, o cuenta hacia atrás y termina el dictado"
        )
    }
    func timerLabel(_ timer: ListeningTimer) -> String {
        switch timer {
        case .off: return text("Off", "Desactivado")
        case .elapsed: return text("Elapsed time", "Tiempo transcurrido")
        case .thirtySeconds: return text("Stop at 30 s", "Detener a los 30 s")
        case .oneMinute, .twoMinutes, .fiveMinutes, .tenMinutes:
            let minutes = timer.rawValue / 60
            return text("Stop at \(minutes) min", minutes == 1 ? "Detener al minuto" : "Detener a los \(minutes) min")
        }
    }
    var lowerAudio: String { text("Lower other audio while dictating", "Bajar el resto del audio al dictar") }
    var showStatus: String { text("Show status in the menu bar", "Mostrar estado en la barra de menú") }
    var showStatusDetail: String {
        text("Only while the pill is hidden", "Solo cuando la píldora está oculta")
    }
    var showPill: String { text("Show the pill", "Mostrar la píldora") }
    var pillPosition: String { text("Pill position", "Posición de la píldora") }
    var copyTranscription: String { text("Copy transcription", "Copiar transcripción") }
    var insertTranscription: String {
        text(
            "Insert at cursor, or copy if no field is selected",
            "Insertar en el cursor, o copiar si no hay campo seleccionado"
        )
    }
    var copied: String { text("Copied", "Copiado") }
    var dictation: String { text("Dictation", "Dictado") }
    var liveHint: String { text("Types while it listens", "Escribe mientras escucha") }
    var mode: String { text("Mode", "Modo") }
    var newMode: String { text("New mode…", "Modo nuevo…") }
    var newModeDetail: String { text("Create and edit modes in Settings", "Crea y edita modos en Configuración") }
    var recentTranscriptions: String { text("Recent Transcriptions", "Transcripciones recientes") }
    var translation: String { text("Translation (Beta)", "Traducción (Beta)") }
    var translationDetail: String {
        text(
            "Automatic source detection; settled results only",
            "Detección automática del origen; solo resultados definitivos"
        )
    }
    var settings: String { text("Settings…", "Configuración…") }
    var transcribeFile: String { text("Transcribe file…", "Transcribir archivo…") }
    var quit: String { text("Quit Nuvi", "Salir de Nuvi") }
    var historyDisabled: String { text("History is disabled", "El historial está desactivado") }
    var noRecentTranscriptions: String { text("No recent transcriptions", "No hay transcripciones recientes") }
    var enableLiveTitle: String { text("Enable Live Dictation (Beta)?", "¿Activar dictado en vivo (Beta)?") }
    var enableLiveButton: String { text("Enable Live Beta", "Activar Beta en vivo") }
    var cancel: String { text("Cancel", "Cancelar") }

    func deliveryLabel(_ mode: DictationDeliveryMode) -> String {
        switch mode {
        case .standard: return text("Standard", "Estándar")
        case .live: return text("Live (Beta)", "En vivo (Beta)")
        }
    }

    func translationLabel(_ target: TranslationTarget) -> String {
        switch target {
        case .original: return text("Original", "Original")
        case .englishUS: return text("English (US)", "Inglés (EE. UU.)")
        case .englishUK: return text("English (UK)", "Inglés (RU)")
        case .portugueseBrazil: return text("Portuguese (Brazil)", "Portugués (Brasil)")
        case .spanish: return text("Spanish", "Español")
        case .french: return text("French", "Francés")
        case .german: return text("German", "Alemán")
        case .italian: return text("Italian", "Italiano")
        }
    }

    func cycleHint(_ shortcut: String) -> String {
        text("Cycle: \(shortcut)", "Cambiar: \(shortcut)")
    }

    func liveDetail(for engine: EnginePreference, modelID: String = "") -> String {
        switch engine {
        case .parakeet:
            if modelID.contains("v2") {
                return text(
                    "Live is supported; Parakeet v2 is optimized for English only",
                    "En vivo es compatible; Parakeet v2 está optimizado solo para inglés"
                )
            }
            return text(
                "Live uses incremental Parakeet recognition (higher CPU and energy use)",
                "En vivo usa reconocimiento incremental de Parakeet (más CPU y energía)"
            )
        case .whisperKit:
            if modelID.contains("large") || modelID.contains("medium") {
                return text(
                    "Live is supported, but this Whisper model updates more slowly and uses substantial resources",
                    "En vivo es compatible, pero este modelo Whisper actualiza más lento y usa bastantes recursos"
                )
            }
            return text(
                "Live uses rolling Whisper recognition (higher CPU and energy use)",
                "En vivo usa reconocimiento progresivo de Whisper (más CPU y energía)"
            )
        case .auto:
            return text(
                "Live uses SpeechAnalyzer first and keeps streaming if it falls back to Whisper",
                "En vivo usa primero SpeechAnalyzer y mantiene el flujo si cambia a Whisper"
            )
        case .speechAnalyzer:
            return text(
                "Live revises provisional text as you speak",
                "En vivo revisa el texto provisional mientras hablas"
            )
        }
    }

    func liveWarning(for engine: EnginePreference, modelID: String = "") -> String {
        switch engine {
        case .parakeet:
            if modelID.contains("v2") {
                return text(
                    "Live inserts and revises provisional text while you speak. Parakeet v2 works in Live mode but is optimized for English; use Parakeet v3 for supported multilingual dictation. Incremental recognition uses more CPU and energy than Standard mode.",
                    "En vivo inserta y revisa texto provisional mientras hablas. Parakeet v2 funciona en modo En vivo, pero está optimizado para inglés; usa Parakeet v3 para dictado multilingüe compatible. El reconocimiento incremental usa más CPU y energía que el modo Estándar."
                )
            }
            return text(
                "Live inserts and revises provisional text while you speak. Parakeet recognizes overlapping audio windows locally, which uses more CPU and energy than Standard mode.",
                "En vivo inserta y revisa texto provisional mientras hablas. Parakeet reconoce localmente ventanas de audio superpuestas, por lo que usa más CPU y energía que el modo Estándar."
            )
        case .auto:
            return text(
                "Live inserts and revises provisional text while you speak. SpeechAnalyzer adds little recognition overhead. If Auto falls back to WhisperKit, rolling local decoding keeps Live working but uses more CPU and may update more slowly with larger models.",
                "En vivo inserta y revisa texto provisional mientras hablas. SpeechAnalyzer añade poca carga de reconocimiento. Si Auto cambia a WhisperKit, la decodificación local progresiva mantiene En vivo funcionando, pero usa más CPU y puede actualizar más lento con modelos grandes."
            )
        case .speechAnalyzer:
            return text(
                "Live inserts and revises provisional text while you speak. SpeechAnalyzer already recognizes continuously, so the additional resource use is small and mainly comes from frequent text-field updates.",
                "En vivo inserta y revisa texto provisional mientras hablas. SpeechAnalyzer ya reconoce de forma continua, así que el uso adicional de recursos es pequeño y proviene principalmente de las actualizaciones frecuentes del campo de texto."
            )
        case .whisperKit:
            if modelID.contains("large") || modelID.contains("medium") {
                return text(
                    "Live is supported with this Whisper model, but each provisional revision reprocesses the accumulated audio locally. Expect higher CPU, Neural Engine and memory use, plus slower updates than Tiny, Base, Small or Parakeet.",
                    "En vivo es compatible con este modelo Whisper, pero cada revisión provisional vuelve a procesar localmente el audio acumulado. Espera mayor uso de CPU, Neural Engine y memoria, además de actualizaciones más lentas que con Tiny, Base, Small o Parakeet."
                )
            }
            return text(
                "Live inserts and revises provisional text using rolling local Whisper recognition. It works with this model, but uses more CPU and energy than Standard mode.",
                "En vivo inserta y revisa texto provisional mediante reconocimiento local progresivo de Whisper. Funciona con este modelo, pero usa más CPU y energía que el modo Estándar."
            )
        }
    }
}

enum MenuBarStatusPresentation {
    static func label(
        for state: DictationState,
        language: AppLanguage,
        showsStatus: Bool,
        showsPill: Bool,
        isLiveSession: Bool
    ) -> String? {
        // One place at a time: the menu bar only speaks when the pill is hidden.
        guard showsStatus, !showsPill else { return nil }
        let spanish = language == .spanish
        switch state {
        case .preparing:
            return "Nuvi"
        case .listening:
            return isLiveSession ? "LIVE" : (spanish ? "Escuchando…" : "Listening…")
        case .transcribing:
            return isLiveSession ? "LIVE" : (spanish ? "Transcribiendo…" : "Transcribing…")
        case .inserted:
            return spanish ? "Insertado" : "Inserted"
        case .copied:
            return spanish ? "Copiado" : "Copied"
        case .idle, .notice, .error:
            return nil
        }
    }
}

@MainActor
enum LiveModeConfirmation {
    static func requestIfNeeded() -> Bool {
        let settings = SettingsStore.shared
        guard !settings.hasAcknowledgedLiveMode else { return true }

        let copy = StatusMenuCopy(language: LocalizationStore.shared.language)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = copy.enableLiveTitle
        alert.informativeText = copy.liveWarning(
            for: settings.enginePreference,
            modelID: settings.selectedModelID
        )
        alert.addButton(withTitle: copy.enableLiveButton)
        alert.addButton(withTitle: copy.cancel)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        settings.hasAcknowledgedLiveMode = true
        return true
    }
}

enum RecentTranscriptionsMenuModel: Equatable {
    struct Item: Equatable {
        let id: UUID
        let title: String
        let fullText: String
    }

    case disabled
    case empty
    case entries([Item])

    static func make(
        entries: [HistoryEntry],
        isHistoryEnabled: Bool,
        limit: Int = 5
    ) -> RecentTranscriptionsMenuModel {
        guard isHistoryEnabled else { return .disabled }
        let items = entries.prefix(max(0, limit)).map { entry in
            Item(id: entry.id, title: previewTitle(for: entry.text), fullText: entry.text)
        }
        return items.isEmpty ? .empty : .entries(items)
    }

    private static func previewTitle(for text: String, limit: Int = 64) -> String {
        let compact = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard compact.count > limit else { return compact }
        return String(compact.prefix(limit - 1)) + "…"
    }
}

/// The menu-bar presence: the isologo, its optional status text and the popup.
@MainActor
final class StatusItemController: NSObject {
    /// Time for the keyboard focus to return to the target app once the popup
    /// closes. LIVE captures the focused field as soon as dictation starts.
    private static let focusReturnDelay: Duration = .milliseconds(80)

    private let statusItem: NSStatusItem
    private let popup: MenuPopupController
    private let label: MenuBarLabel
    private var dictationState: DictationState = .idle
    private var isLiveSession = false

    var onToggle: (() -> Void)?
    var onSelectRecent: ((String) -> Void)?
    var onOpenFileTranscription: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenModes: (() -> Void)?
    var onQuit: (() -> Void)?

    override init() {
        let model = MenuPopupModel(
            history: .shared,
            modes: .shared,
            shortcuts: .shared,
            copyText: { StatusItemController.copyRecentTranscription($0, to: .general) }
        )
        popup = MenuPopupController(model: model)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        label = MenuBarLabel(item: statusItem)
        super.init()
        model.onToggleDictation = { [weak self] in self?.toggleDictation() }
        model.onSelectRecent = { [weak self] text in self?.selectRecent(text) }
        model.onOpenFileTranscription = { [weak self] in self?.onOpenFileTranscription?() }
        model.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        model.onOpenModes = { [weak self] in self?.onOpenModes?() }
        model.onQuit = { [weak self] in self?.onQuit?() }
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopup(_:))
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        configureButton()
    }

    private func configureButton() {
        label.show(
            MenuBarStatusPresentation.label(
                for: dictationState,
                language: LocalizationStore.shared.language,
                showsStatus: SettingsStore.shared.showMenuBarStatus,
                showsPill: SettingsStore.shared.showPill,
                isLiveSession: isLiveSession
            ))
    }

    func update(state: DictationState, isLiveSession: Bool) {
        let begins = MenuPopupModel.isSessionActive(state) && !MenuPopupModel.isSessionActive(dictationState)
        dictationState = state
        popup.model.update(state: state)
        if begins { popup.sessionDidBegin() }
        self.isLiveSession = isLiveSession
        configureButton()
    }

    func refreshPresentation() {
        configureButton()
    }

    @discardableResult
    static func copyRecentTranscription(_ text: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    @objc private func togglePopup(_ sender: NSStatusBarButton) { popup.toggle(from: sender) }

    private func toggleDictation() {
        guard !popup.model.isSessionActive else {
            onToggle?()
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.focusReturnDelay)
            self?.onToggle?()
        }
    }

    private func selectRecent(_ text: String) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.focusReturnDelay)
            self?.onSelectRecent?(text)
        }
    }
}
