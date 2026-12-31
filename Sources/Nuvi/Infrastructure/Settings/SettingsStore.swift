import Foundation

extension Notification.Name {
    static let nuviTranscriptionConfigurationDidChange = Notification.Name("nuvi.transcriptionConfigurationDidChange")
    static let nuviOutputPreferencesDidChange = Notification.Name("nuvi.outputPreferencesDidChange")
    static let nuviPresentationPreferencesDidChange = Notification.Name("nuvi.presentationPreferencesDidChange")
    public static let nuviPillPositionDidChange = Notification.Name("nuvi.pillPositionDidChange")
}

public struct TranscriptionConfiguration: Equatable, Sendable {
    public static let defaultWhisperModelID = "openai_whisper-tiny"
    public static let defaultParakeetModelID = "parakeet-tdt-0.6b-v3"

    public let engine: EnginePreference
    public let modelID: String

    public init(engine: EnginePreference, modelID: String) {
        self.engine = engine
        self.modelID = modelID
    }

    public var identity: String { "\(engine.rawValue):\(modelID)" }

    /// Keeps incompatible model families out of their engine adapters. This is
    /// deliberately enforced below the UI because preferences can survive app
    /// upgrades and can also be edited outside the model library.
    public var normalized: TranscriptionConfiguration {
        let expectedModelID: String
        switch engine {
        case .parakeet:
            expectedModelID = modelID.hasPrefix("parakeet-") ? modelID : Self.defaultParakeetModelID
        case .auto, .speechAnalyzer, .whisperKit:
            expectedModelID = modelID.hasPrefix("openai_whisper-") ? modelID : Self.defaultWhisperModelID
        }
        return TranscriptionConfiguration(engine: engine, modelID: expectedModelID)
    }
}

/// Which transcription engine the app uses. `auto` is the true hybrid: try the
/// native SpeechAnalyzer, fall back to WhisperKit when it can't serve a locale.
public enum EnginePreference: String, CaseIterable, Sendable {
    case auto
    case speechAnalyzer
    case whisperKit
    case parakeet

    public var label: String {
        switch self {
        case .auto: return "Auto (SpeechAnalyzer → WhisperKit)"
        case .speechAnalyzer: return "SpeechAnalyzer (native)"
        case .whisperKit: return "WhisperKit"
        case .parakeet: return "Parakeet (FluidAudio)"
        }
    }
}

/// Minimal persisted settings the runtime reads.
public final class SettingsStore: @unchecked Sendable {
    public static let shared = SettingsStore()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var localeIdentifier: String {
        get { defaults.string(forKey: Keys.locale) ?? "es-ES" }
        set { defaults.set(newValue, forKey: Keys.locale) }
    }

    /// UI language for the Settings window ("en" | "es"). Empty → follow system
    /// on first launch.
    public var interfaceLanguage: String {
        get { defaults.string(forKey: Keys.interfaceLanguage) ?? "" }
        set { defaults.set(newValue, forKey: Keys.interfaceLanguage) }
    }

    public var restoreClipboard: Bool {
        get { defaults.object(forKey: Keys.restoreClipboard) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.restoreClipboard) }
    }

    /// Whether transcriptions are persisted to the on-disk history. Off keeps
    /// dictated text out of `history.json` entirely (privacy).
    public var saveHistory: Bool {
        get { defaults.object(forKey: Keys.saveHistory) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.saveHistory) }
    }

    /// How long the history may exist before all of it is deleted.
    var historyRetention: HistoryRetention {
        get { HistoryRetention(rawValue: defaults.string(forKey: Keys.historyRetention) ?? "") ?? .never }
        set { defaults.set(newValue.rawValue, forKey: Keys.historyRetention) }
    }

    public var soundEffects: Bool {
        get { defaults.object(forKey: Keys.soundEffects) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.soundEffects) }
    }

    /// Smoothly lowers the current output device's volume while dictation is
    /// active and restores it on stop, keeping fast HAL capture latency.
    public var duckAudioDuringDictation: Bool {
        get { defaults.object(forKey: Keys.duckAudioDuringDictation) as? Bool ?? true }
        set {
            guard newValue != duckAudioDuringDictation else { return }
            defaults.set(newValue, forKey: Keys.duckAudioDuringDictation)
            notifyOutputPreferencesChanged()
        }
    }

    /// Keeps the floating transcription pill available by default, while
    /// allowing users who prefer a menu-bar-only workflow to suppress it.
    public var showPill: Bool {
        get { defaults.object(forKey: Keys.showPill) as? Bool ?? true }
        set {
            guard newValue != showPill else { return }
            defaults.set(newValue, forKey: Keys.showPill)
            notifyPresentationPreferencesChanged()
        }
    }

    /// Screen anchor position for the floating dictation pill.
    public var pillPosition: PillPosition {
        get {
            if let raw = defaults.string(forKey: Keys.pillPosition),
                let pos = PillPosition(serializedString: raw)
            {
                return pos
            }
            return .topLeft
        }
        set {
            guard newValue != pillPosition else { return }
            defaults.set(newValue.serializedString, forKey: Keys.pillPosition)
            notifyPillPositionChanged()
        }
    }

    /// When enabled, the status item expands beside the isologo while Nuvi is
    /// active (for example, "Listening…"). Idle always remains icon-only.
    public var showMenuBarStatus: Bool {
        get { defaults.object(forKey: Keys.showMenuBarStatus) as? Bool ?? true }
        set {
            guard newValue != showMenuBarStatus else { return }
            defaults.set(newValue, forKey: Keys.showMenuBarStatus)
            notifyPresentationPreferencesChanged()
        }
    }

    /// Final language delivered to the focused app. Original is deliberately
    /// the privacy-preserving, zero-latency default.
    public var translationTarget: TranslationTarget {
        get {
            TranslationTarget(rawValue: defaults.string(forKey: Keys.translationTarget) ?? "") ?? .original
        }
        set {
            guard newValue != translationTarget else { return }
            defaults.set(newValue.rawValue, forKey: Keys.translationTarget)
            notifyOutputPreferencesChanged()
        }
    }

    /// Standard delivers one settled result. Live writes provisional partials
    /// into the focused editor and reconciles them as recognition stabilizes.
    public var dictationDeliveryMode: DictationDeliveryMode {
        get {
            DictationDeliveryMode(rawValue: defaults.string(forKey: Keys.dictationDeliveryMode) ?? "")
                ?? .standard
        }
        set {
            guard newValue != dictationDeliveryMode else { return }
            defaults.set(newValue.rawValue, forKey: Keys.dictationDeliveryMode)
            notifyOutputPreferencesChanged()
        }
    }

    public var hasAcknowledgedLiveMode: Bool {
        get { defaults.bool(forKey: Keys.hasAcknowledgedLiveMode) }
        set { defaults.set(newValue, forKey: Keys.hasAcknowledgedLiveMode) }
    }

    public var hasCompletedOnboarding: Bool {
        get { defaults.bool(forKey: Keys.hasCompletedOnboarding) }
        set { defaults.set(newValue, forKey: Keys.hasCompletedOnboarding) }
    }

    /// True only on a genuinely fresh install. Existing users who already have
    /// saved engine, model, shortcut, or Live preferences skip automatic
    /// onboarding on upgrade.
    public var shouldShowOnboardingOnLaunch: Bool {
        if hasCompletedOnboarding { return false }
        let hasExistingSetup =
            defaults.object(forKey: Keys.engine) != nil
            || defaults.object(forKey: Keys.selectedModelID) != nil
            || defaults.object(forKey: Keys.hasAcknowledgedLiveMode) != nil
            || defaults.data(forKey: "nuvi.sc.ptt") != nil
        if hasExistingSetup {
            hasCompletedOnboarding = true
            return false
        }
        return true
    }

    public var silenceDetectionEnabled: Bool {
        get { defaults.bool(forKey: Keys.silenceDetectionEnabled) }
        set { defaults.set(newValue, forKey: Keys.silenceDetectionEnabled) }
    }

    public var silenceDurationThreshold: TimeInterval {
        get {
            let val = defaults.double(forKey: Keys.silenceDurationThreshold)
            return val > 0 ? val : 1.5
        }
        set { defaults.set(newValue, forKey: Keys.silenceDurationThreshold) }
    }

    public var listeningTimer: ListeningTimer {
        get { (defaults.object(forKey: Keys.listeningTimer) as? Int).flatMap(ListeningTimer.init) ?? .elapsed }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.listeningTimer)
            notifyOutputPreferencesChanged()
        }
    }

    /// What dictation listens to. Stored apart for compatibility with 2.5.0: the source,
    /// the app when it is only one, and the microphone by CoreAudio device UID ("" is automatic and
    /// "default" follows the system).
    public var audioInput: AudioInputSelection {
        get {
            if defaults.string(forKey: Keys.audioSource) == "systemAudio" {
                return defaults.string(forKey: Keys.audioApp).map { .app(bundleID: $0) } ?? .systemAudio
            }
            switch defaults.string(forKey: Keys.inputDeviceUID) ?? "" {
            case "": return .automatic
            case "default": return .systemDefault
            case let uid: return .device(uid: uid)
            }
        }
        set {
            guard newValue != audioInput else { return }
            defaults.set(newValue.isPlayback ? "systemAudio" : "microphone", forKey: Keys.audioSource)
            switch newValue {
            case .automatic: defaults.set("", forKey: Keys.inputDeviceUID)
            case .systemDefault: defaults.set("default", forKey: Keys.inputDeviceUID)
            case let .device(uid): defaults.set(uid, forKey: Keys.inputDeviceUID)
            case .systemAudio: defaults.removeObject(forKey: Keys.audioApp)
            case let .app(bundleID): defaults.set(bundleID, forKey: Keys.audioApp)
            }
            notifyOutputPreferencesChanged()
        }
    }

    public var enginePreference: EnginePreference {
        // Default to the native engine on macOS 26+ (reliable, no downloads),
        // or Parakeet on macOS 15 where SpeechAnalyzer is unavailable.
        get {
            if let saved = EnginePreference(rawValue: defaults.string(forKey: Keys.engine) ?? "") {
                return saved
            }
            if #available(macOS 26.0, *) { return .speechAnalyzer }
            return .parakeet
        }
        set {
            updateTranscriptionConfiguration(
                TranscriptionConfiguration(engine: newValue, modelID: selectedModelID)
            )
        }
    }

    public var selectedModelID: String {
        get { defaults.string(forKey: Keys.selectedModelID) ?? TranscriptionConfiguration.defaultWhisperModelID }
        set {
            updateTranscriptionConfiguration(
                TranscriptionConfiguration(engine: enginePreference, modelID: newValue)
            )
        }
    }

    public var transcriptionConfiguration: TranscriptionConfiguration {
        TranscriptionConfiguration(engine: enginePreference, modelID: selectedModelID).normalized
    }

    /// Updates model and engine as one logical operation so observers never
    /// construct an adapter for an intermediate configuration.
    public func selectModel(id: String, engine: EnginePreference) {
        updateTranscriptionConfiguration(TranscriptionConfiguration(engine: engine, modelID: id))
    }

    private func updateTranscriptionConfiguration(_ proposed: TranscriptionConfiguration) {
        let before = transcriptionConfiguration
        let normalized = proposed.normalized
        defaults.set(normalized.modelID, forKey: Keys.selectedModelID)
        defaults.set(normalized.engine.rawValue, forKey: Keys.engine)
        if normalized != before { notifyTranscriptionConfigurationChanged() }
    }

    private func notifyTranscriptionConfigurationChanged() {
        NotificationCenter.default.post(name: .nuviTranscriptionConfigurationDidChange, object: self)
    }

    private func notifyOutputPreferencesChanged() {
        NotificationCenter.default.post(name: .nuviOutputPreferencesDidChange, object: self)
    }

    private func notifyPresentationPreferencesChanged() {
        NotificationCenter.default.post(name: .nuviPresentationPreferencesDidChange, object: self)
    }

    private func notifyPillPositionChanged() {
        NotificationCenter.default.post(name: .nuviPillPositionDidChange, object: self)
    }

    public func soundPreset(for event: SoundEvent) -> SoundPreset {
        SoundPreset(rawValue: defaults.string(forKey: Keys.soundPreset(event)) ?? "") ?? event.defaultPreset
    }

    public func setSoundPreset(_ preset: SoundPreset, for event: SoundEvent) {
        defaults.set(preset.rawValue, forKey: Keys.soundPreset(event))
    }

    private enum Keys {
        static let locale = "nuvi.locale"
        static let interfaceLanguage = "nuvi.interfaceLanguage"
        static let restoreClipboard = "nuvi.restoreClipboard"
        static let saveHistory = "nuvi.saveHistory"
        static let historyRetention = "nuvi.historyRetention"
        static let engine = "nuvi.engine"
        static let soundEffects = "nuvi.soundEffects"
        static let showPill = "nuvi.showPill"
        static let pillPosition = "nuvi.pillPosition"
        static let showMenuBarStatus = "nuvi.showMenuBarStatus"
        static let translationTarget = "nuvi.translationTarget"
        static let dictationDeliveryMode = "nuvi.dictationDeliveryMode"
        // Versioned because the original warning incorrectly said Parakeet
        // could not stream. Every user must see the corrected engine-specific
        // resource notice once.
        static let hasAcknowledgedLiveMode = "nuvi.hasAcknowledgedLiveModeV2"
        static let hasCompletedOnboarding = "nuvi.hasCompletedOnboarding"
        static let silenceDetectionEnabled = "nuvi.silenceDetectionEnabled"
        static let silenceDurationThreshold = "nuvi.silenceDurationThreshold"
        static let listeningTimer = "nuvi.listeningTimer"
        static let audioSource = "nuvi.audioSource"
        static let audioApp = "nuvi.audioApp"
        static let inputDeviceUID = "nuvi.inputDeviceUID"
        static let selectedModelID = "nuvi.selectedModelID"
        static let duckAudioDuringDictation = "duckAudioDuringDictation"

        static func soundPreset(_ event: SoundEvent) -> String {
            "nuvi.sound.\(event.rawValue)"
        }
    }
}
