import AppKit
import Combine

/// State and actions behind the menu bar popup. Settings are read through to
/// the store, so changes made in the Settings window show up here and back.
@MainActor
final class MenuPopupModel: ObservableObject {
    enum Page: CaseIterable { case dictation, settings }

    @Published var page: Page = .dictation
    @Published private(set) var dictationState: DictationState = .idle

    let history: HistoryStore
    let modes: ModesStore
    let shortcuts: ShortcutsStore
    private let settings: SettingsStore
    private let confirmLive: @MainActor () -> Bool
    private let copyText: (String) -> Bool
    private var cancellables = Set<AnyCancellable>()

    var onClose: (() -> Void)?
    var onToggleDictation: (() -> Void)?
    var onSelectRecent: ((String) -> Void)?
    var onOpenFileTranscription: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onOpenModes: (() -> Void)?
    var onQuit: (() -> Void)?

    init(
        settings: SettingsStore = .shared,
        history: HistoryStore,
        modes: ModesStore,
        shortcuts: ShortcutsStore,
        confirmLive: @escaping @MainActor () -> Bool = { LiveModeConfirmation.requestIfNeeded() },
        copyText: @escaping (String) -> Bool
    ) {
        self.settings = settings
        self.history = history
        self.modes = modes
        self.shortcuts = shortcuts
        self.confirmLive = confirmLive
        self.copyText = copyText

        let names: [Notification.Name] = [
            .nuviOutputPreferencesDidChange, .nuviPresentationPreferencesDidChange,
            .nuviPillPositionDidChange, .nuviTranscriptionConfigurationDidChange
        ]
        for name in names {
            NotificationCenter.default.publisher(for: name, object: settings)
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)
        }
        shortcuts.changes
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    // MARK: Dictation

    static func isSessionActive(_ state: DictationState) -> Bool {
        switch state {
        case .preparing, .listening, .transcribing: return true
        case .idle, .inserted, .copied, .notice, .error: return false
        }
    }

    var isSessionActive: Bool { Self.isSessionActive(dictationState) }

    func update(state: DictationState) {
        guard dictationState != state else { return }
        dictationState = state
    }

    func toggleDictation() {
        onClose?()
        onToggleDictation?()
    }

    func select(_ mode: Mode) { modes.activeModeID = mode.id }

    var recentTranscriptions: RecentTranscriptionsMenuModel {
        .make(entries: history.entries, isHistoryEnabled: settings.saveHistory)
    }

    func copy(_ item: RecentTranscriptionsMenuModel.Item) -> Bool { copyText(item.fullText) }

    func selectRecent(_ item: RecentTranscriptionsMenuModel.Item) {
        onClose?()
        if let onSelectRecent {
            onSelectRecent(item.fullText)
        } else {
            _ = copyText(item.fullText)
        }
    }

    // MARK: Settings

    var deliveryMode: DictationDeliveryMode {
        get { settings.dictationDeliveryMode }
        set {
            if newValue == .live {
                // The first activation asks in an alert the popup would cover.
                if !settings.hasAcknowledgedLiveMode { onClose?() }
                guard confirmLive() else {
                    objectWillChange.send() // put the picker back
                    return
                }
            }
            settings.dictationDeliveryMode = newValue
        }
    }

    var isLive: Bool {
        get { deliveryMode == .live }
        set { deliveryMode = newValue ? .live : .standard }
    }

    var translationTarget: TranslationTarget {
        get { settings.translationTarget }
        set { settings.translationTarget = newValue }
    }

    var listeningTimer: ListeningTimer {
        get { settings.listeningTimer }
        set { settings.listeningTimer = newValue }
    }

    var audioInput: AudioInputSelection {
        get { settings.audioInput }
        set { settings.audioInput = newValue }
    }

    var ducksAudio: Bool {
        get { settings.duckAudioDuringDictation }
        set { settings.duckAudioDuringDictation = newValue }
    }

    var showsPill: Bool {
        get { settings.showPill }
        set { settings.showPill = newValue }
    }

    var showsMenuBarStatus: Bool {
        get { settings.showMenuBarStatus }
        set { settings.showMenuBarStatus = newValue }
    }

    var pillPosition: PillPosition {
        get { settings.pillPosition }
        set { settings.pillPosition = newValue }
    }

    func liveDetail(_ copy: StatusMenuCopy) -> String {
        copy.liveDetail(for: settings.enginePreference, modelID: settings.selectedModelID)
    }

    func openFileTranscription() {
        onClose?()
        onOpenFileTranscription?()
    }

    func openSettings() {
        onClose?()
        onOpenSettings?()
    }

    func openModes() {
        onClose?()
        onOpenModes?()
    }

    func quit() { onQuit?() }
}
