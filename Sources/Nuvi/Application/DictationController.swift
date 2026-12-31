import Foundation
import AVFoundation
import AppKit
import Combine
import os

/// Use-case orchestrator. Wires microphone → transcription engine → text
/// injection, and publishes the state/level/transcript the UI observes.
///
/// It depends only on abstractions (`AudioCaptureService`, `TranscriptionEngine`),
/// so it can be unit-tested with fakes. It knows nothing about pills or Metal.
public protocol TextInserting: Sendable {
    @MainActor
    func insert(_ text: String, restoreClipboard: Bool) async -> InsertionReport
}

@MainActor
public protocol LiveTextInserting: AnyObject {
    /// Captures the currently focused, non-secure editable target.
    func begin() -> Bool
    /// True when accessibility was just enabled on the frontmost app and an
    /// asynchronous retry may now discover the focused field.
    var canRetryTargetResolution: Bool { get }
    /// Polls briefly after enabling manual accessibility on Electron/Chromium.
    func retryBegin() async -> Bool
    /// Reconciles the previous provisional text with the latest hypothesis.
    func update(_ text: String) async -> Bool
    /// Replaces the provisional hypothesis with the settled output.
    func finish(_ text: String, restoreClipboard: Bool) async -> InjectionResult
    /// Removes provisional text when the session is cancelled or fails.
    func cancel()
}

public extension LiveTextInserting {
    var canRetryTargetResolution: Bool { false }
    func retryBegin() async -> Bool { false }
}

public struct SystemTextInjector: TextInserting {
    public init() {}

    @MainActor
    public func insert(_ text: String, restoreClipboard: Bool) async -> InsertionReport {
        await TextInjector.insert(text, restoreClipboard: restoreClipboard)
    }
}

public protocol TextTranslating {
    @MainActor
    func translate(_ text: String, to target: TranslationTarget) async throws -> String
}

public struct PassthroughTextTranslator: TextTranslating {
    public init() {}

    @MainActor
    public func translate(_ text: String, to target: TranslationTarget) async throws -> String {
        text
    }
}

/// Turns engine-specific results into one monotonic document.
///
/// Segment engines settle consecutive stretches of audio, so their finals are
/// appended verbatim. Session engines re-describe the whole dictation, so their
/// final replaces every hypothesis. Only session partials are compared as text:
/// a rolling window restarts mid-document and has to be merged by overlap.
struct LiveTranscriptAssembler: Equatable {
    let scope: TranscriptionResultScope
    var protectsUnfinalizedSegments = true
    private(set) var committed = ""
    private(set) var provisional = ""

    var text: String {
        switch scope {
        case .segment: return Self.append(provisional, to: committed)
        case .session: return Self.join(committed, provisional)
        }
    }

    mutating func consume(_ event: TranscriptionEvent) -> String? {
        let before = text
        switch event {
        case .partial(let value):
            consumePartial(Self.cleaned(value))
        case .final(let value):
            consumeFinal(Self.cleaned(value))
        }

        let after = text
        return after != before ? after : nil
    }

    private mutating func consumePartial(_ incoming: String) {
        // Empty/whitespace hypotheses are common during silence and flushes.
        // They are not an instruction to erase the current LIVE document.
        guard !incoming.isEmpty else { return }

        if scope == .segment {
            // Volatile partials sometimes briefly contract to an older prefix
            // during silence. Do not let a non-final contraction delete text.
            if protectsUnfinalizedSegments, provisional.hasPrefix(incoming) { return }
            provisional = incoming
            return
        }

        if !committed.isEmpty,
            let remainder = Self.remainder(of: incoming, after: committed)
        {
            // Cumulative engine: it repeated the protected prefix and revised
            // only the tail. An empty tail is a temporary contraction, not a
            // command to delete the current provisional text.
            guard !remainder.isEmpty else { return }
            reconcilePartial(with: remainder)
        } else {
            reconcilePartial(with: incoming)
        }
    }

    private mutating func consumeFinal(_ incoming: String) {
        // An empty final carries no correction; keep the tail already inserted.
        guard !incoming.isEmpty else { return }

        switch scope {
        case .segment: committed = Self.append(incoming, to: committed)
        case .session: committed = incoming
        }
        provisional = ""
    }

    private mutating func reconcilePartial(with incoming: String) {
        if !protectsUnfinalizedSegments {
            provisional = incoming
            return
        }
        guard !provisional.isEmpty else {
            provisional = incoming
            return
        }
        guard provisional != incoming else { return }

        if Self.isRevision(provisional, incoming) {
            // Volatile partials sometimes briefly contract to an older prefix
            // during silence. Do not let a non-final contraction delete text.
            if provisional.hasPrefix(incoming), incoming.count < provisional.count {
                return
            }
            provisional = incoming
            return
        }

        // A disjoint hypothesis means the engine restarted at an utterance
        // boundary. Protect the prior segment instead of replacing it.
        committed = Self.join(committed, provisional)
        provisional = incoming
    }

    private static func isRevision(_ previous: String, _ incoming: String) -> Bool {
        if previous.hasPrefix(incoming) || incoming.hasPrefix(previous) { return true }

        // Punctuation polish near the start of a segment ("uno dos" -> "Uno, dos.")
        // keeps the same leading words even though character index 3 differs.
        let prevWords = previous.split(whereSeparator: \.isWhitespace).map { normalizedWord(String($0)) }
        let nextWords = incoming.split(whereSeparator: \.isWhitespace).map { normalizedWord(String($0)) }
        if prevWords.count >= 2, nextWords.count >= 2,
            prevWords.prefix(2) == nextWords.prefix(2)
        {
            return true
        }

        let lhs = Array(previous.lowercased())
        let rhs = Array(incoming.lowercased())
        let limit = min(lhs.count, rhs.count)
        guard limit > 0 else { return false }
        var common = 0
        while common < limit, lhs[common] == rhs[common] { common += 1 }
        let required = max(3, min(12, limit / 3))
        return common >= required
    }

    private static func remainder(of aggregate: String, after prefix: String) -> String? {
        guard aggregate.hasPrefix(prefix) else { return nil }
        let tail = aggregate.dropFirst(prefix.count)
        // "No" is not a settled prefix of "Nosotros": never split a word.
        if let last = prefix.last, let next = tail.first,
            last.isLetter || last.isNumber, next.isLetter || next.isNumber
        {
            return nil
        }
        return cleaned(String(tail))
    }

    /// Concatenates settled text without dropping any of it.
    private static func append(_ right: String, to left: String) -> String {
        guard !left.isEmpty else { return right }
        guard !right.isEmpty else { return left }
        let punctuation = CharacterSet(charactersIn: ",.!?;:)]}")
        if let first = right.unicodeScalars.first, punctuation.contains(first) {
            return left + right
        }
        return left + " " + right
    }

    /// Merges rolling-window hypotheses, whose boundaries may repeat words.
    private static func join(_ left: String, _ right: String) -> String {
        let left = cleaned(left)
        let right = cleaned(right)
        guard !left.isEmpty else { return right }
        guard !right.isEmpty else { return left }
        if left == right || left.hasSuffix(right) { return left }
        if right.hasPrefix(left) { return right }

        let leftWords = left.split(whereSeparator: \.isWhitespace).map(String.init)
        let rightWords = right.split(whereSeparator: \.isWhitespace).map(String.init)
        let overlapLimit = min(leftWords.count, rightWords.count)
        var overlap = 0
        if overlapLimit > 0 {
            for size in stride(from: overlapLimit, through: 1, by: -1) {
                let lhs = leftWords.suffix(size).map(normalizedWord)
                let rhs = rightWords.prefix(size).map(normalizedWord)
                if lhs == rhs {
                    overlap = size
                    break
                }
            }
        }
        if overlap > 0 {
            return (leftWords + rightWords.dropFirst(overlap)).joined(separator: " ")
        }

        // A rolling window often clips or revises the very last word at the
        // boundary; allow a >=2-word overlap immediately before that clipped tail.
        if leftWords.count >= 3, rightWords.count >= 2 {
            let trimmedLeft = Array(leftWords.dropLast())
            let trimmedLimit = min(trimmedLeft.count, rightWords.count)
            for size in stride(from: trimmedLimit, through: 2, by: -1) {
                let lhs = trimmedLeft.suffix(size).map(normalizedWord)
                let rhs = rightWords.prefix(size).map(normalizedWord)
                if lhs == rhs {
                    return (trimmedLeft + rightWords.dropFirst(size)).joined(separator: " ")
                }
            }
        }

        return append(right, to: left)
    }

    private static func normalizedWord(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: .punctuationCharacters)
    }

    private static func cleaned(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
protocol CompletionFeedbackScheduling: AnyObject {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> AnyCancellable
}

@MainActor
private final class LiveCompletionFeedbackScheduler: CompletionFeedbackScheduling {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> AnyCancellable {
        let nanoseconds = UInt64(max(0, delay) * 1_000_000_000)
        let task = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            action()
        }
        return AnyCancellable { task.cancel() }
    }
}

@MainActor
public final class DictationController: ObservableObject {
    private enum CompletionFeedback {
        static let duration: TimeInterval = 0.9
    }

    @Published public private(set) var state: DictationState = .idle
    @Published public private(set) var level: Float = 0
    @Published public private(set) var spectrum: AudioSpectrum = .zero
    @Published public private(set) var transcript: String = ""
    @Published public private(set) var isLiveSession = false
    /// The app being transcribed, or the system audio, when the session does not use a microphone.
    @Published public private(set) var playbackName: String?
    /// Its bundle identifier, when it is one app.
    @Published public private(set) var playingApp: String?
    /// Time of the current dictation, unless the timer is off.
    @Published public private(set) var clock: ListeningClock?

    private let audio: AudioCapturing
    private let audioControl: SerialAudioCaptureControl
    private var engine: TranscriptionEngine
    private var engineConfigurationID: String
    private var pendingEngine: (engine: TranscriptionEngine, configurationID: String)?
    private let history: HistoryStore
    private let vocabulary: VocabularyStore
    private let modes: ModesStore
    private let textInjector: TextInserting
    private let liveTextInjector: LiveTextInserting
    private let copyToClipboard: @MainActor (String) -> Bool
    private let textPolisher: TextPolishing
    private let textTranslator: TextTranslating
    private let translationTarget: () -> TranslationTarget
    private let deliveryMode: () -> DictationDeliveryMode
    private let silenceDetectionEnabled: () -> Bool
    private let silenceDurationThreshold: () -> TimeInterval
    private let duckAudioDuringDictation: () -> Bool
    private let selectedInput: () -> AudioInputSelection
    private let listeningTimer: () -> ListeningTimer
    private var listeningLimit: AnyCancellable?
    private let completionScheduler: CompletionFeedbackScheduling
    private struct PrewarmOperation {
        let token: UUID
        let key: String
        let task: Task<Void, Error>
    }

    private var session: Task<Void, Never>?
    private var sessionID: UUID?
    private var preparedConfiguration: String?
    private var prewarmOperation: PrewarmOperation?
    private var stopRequested = false
    private var completionCancellation: AnyCancellable?
    private var completionToken: UUID?
    private var liveInsertionStarted = false
    private var isPushToTalkSession = false
    private var hasSpokenInCurrentSession = false
    private var hasHeardSound = false
    private var lastSoundAt: Date?
    private var voiceThreshold = VoiceThreshold()
    private var captureWasInterrupted = false
    private var silenceStopTask: Task<Void, Never>?

    public convenience init(
        audio: AudioCapturing,
        engine: TranscriptionEngine,
        history: HistoryStore,
        vocabulary: VocabularyStore,
        modes: ModesStore,
        textInjector: TextInserting = SystemTextInjector(),
        liveTextInjector: LiveTextInserting? = nil,
        copyToClipboard: @escaping @MainActor (String) -> Bool = { text in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        },
        textPolisher: TextPolishing = PassthroughTextPolisher(),
        textTranslator: TextTranslating = PassthroughTextTranslator(),
        translationTarget: @escaping () -> TranslationTarget = {
            SettingsStore.shared.translationTarget
        },
        deliveryMode: @escaping () -> DictationDeliveryMode = {
            SettingsStore.shared.dictationDeliveryMode
        },
        silenceDetectionEnabled: @escaping () -> Bool = {
            SettingsStore.shared.silenceDetectionEnabled
        },
        silenceDurationThreshold: @escaping () -> TimeInterval = {
            SettingsStore.shared.silenceDurationThreshold
        },
        duckAudioDuringDictation: @escaping () -> Bool = {
            SettingsStore.shared.duckAudioDuringDictation
        },
        audioInput: @escaping () -> AudioInputSelection = {
            SettingsStore.shared.audioInput
        },
        listeningTimer: @escaping () -> ListeningTimer = {
            SettingsStore.shared.listeningTimer
        },
        engineConfigurationID: String? = nil
    ) {
        self.init(
            audio: audio,
            engine: engine,
            history: history,
            vocabulary: vocabulary,
            modes: modes,
            textInjector: textInjector,
            liveTextInjector: liveTextInjector,
            copyToClipboard: copyToClipboard,
            textPolisher: textPolisher,
            textTranslator: textTranslator,
            translationTarget: translationTarget,
            deliveryMode: deliveryMode,
            silenceDetectionEnabled: silenceDetectionEnabled,
            silenceDurationThreshold: silenceDurationThreshold,
            duckAudioDuringDictation: duckAudioDuringDictation,
            audioInput: audioInput,
            listeningTimer: listeningTimer,
            engineConfigurationID: engineConfigurationID,
            completionScheduler: LiveCompletionFeedbackScheduler()
        )
    }

    init(
        audio: AudioCapturing,
        engine: TranscriptionEngine,
        history: HistoryStore,
        vocabulary: VocabularyStore,
        modes: ModesStore,
        textInjector: TextInserting,
        liveTextInjector: LiveTextInserting? = nil,
        copyToClipboard: @escaping @MainActor (String) -> Bool = { text in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        },
        textPolisher: TextPolishing = PassthroughTextPolisher(),
        textTranslator: TextTranslating = PassthroughTextTranslator(),
        translationTarget: @escaping () -> TranslationTarget = {
            SettingsStore.shared.translationTarget
        },
        deliveryMode: @escaping () -> DictationDeliveryMode = {
            SettingsStore.shared.dictationDeliveryMode
        },
        silenceDetectionEnabled: @escaping () -> Bool = {
            SettingsStore.shared.silenceDetectionEnabled
        },
        silenceDurationThreshold: @escaping () -> TimeInterval = {
            SettingsStore.shared.silenceDurationThreshold
        },
        duckAudioDuringDictation: @escaping () -> Bool = {
            SettingsStore.shared.duckAudioDuringDictation
        },
        audioInput: @escaping () -> AudioInputSelection = {
            SettingsStore.shared.audioInput
        },
        listeningTimer: @escaping () -> ListeningTimer = {
            SettingsStore.shared.listeningTimer
        },
        engineConfigurationID: String?,
        completionScheduler: CompletionFeedbackScheduling
    ) {
        self.audio = audio
        self.audioControl = SerialAudioCaptureControl(capture: audio)
        self.engine = engine
        self.engineConfigurationID = engineConfigurationID ?? engine.identifier
        self.history = history
        self.vocabulary = vocabulary
        self.modes = modes
        self.textInjector = textInjector
        self.liveTextInjector = liveTextInjector ?? SystemLiveTextInjector()
        self.copyToClipboard = copyToClipboard
        self.textPolisher = textPolisher
        self.textTranslator = textTranslator
        self.translationTarget = translationTarget
        self.deliveryMode = deliveryMode
        self.silenceDetectionEnabled = silenceDetectionEnabled
        self.silenceDurationThreshold = silenceDurationThreshold
        self.duckAudioDuringDictation = duckAudioDuringDictation
        self.selectedInput = audioInput
        self.listeningTimer = listeningTimer
        self.completionScheduler = completionScheduler

    }

    /// Applies an engine/model change immediately when idle, or safely defers it
    /// until the active recording finishes. The next session prepares the new
    /// adapter even when the locale did not change.
    public func reconfigure(engine: TranscriptionEngine, configurationID: String) {
        if session != nil {
            if configurationID == engineConfigurationID {
                // The user returned to the active configuration before the
                // recording ended; discard any previously queued replacement.
                pendingEngine = nil
            } else if pendingEngine?.configurationID != configurationID {
                pendingEngine = (engine, configurationID)
            }
        } else if configurationID != engineConfigurationID {
            apply(engine: engine, configurationID: configurationID)
        }
    }

    private func apply(engine: TranscriptionEngine, configurationID: String) {
        cancelPrewarm()
        self.engine = engine
        engineConfigurationID = configurationID
        preparedConfiguration = nil
    }

    /// Proactively warms the active engine in the background so the first
    /// Push-to-Talk press opens the microphone immediately without waiting for
    /// CoreML model compilation. Coalesces with `start()` if dictation begins
    /// while warm-up is still in flight.
    public func prewarm(locale: String? = nil) {
        guard session == nil else { return }
        let resolvedLocale = locale ?? SettingsStore.shared.localeIdentifier
        let key = "\(engineConfigurationID)|\(resolvedLocale)"
        guard preparedConfiguration != key else { return }
        if prewarmOperation?.key == key { return }

        cancelPrewarm()
        let token = UUID()
        let targetEngine = engine
        let task = Task { @MainActor [weak self] in
            let timing = AudioPhaseTiming("engine_prewarm", owner: key)
            defer {
                timing.finish()
                if let self, self.prewarmOperation?.token == token {
                    self.prewarmOperation = nil
                }
            }
            NuviLog.write("Nuvi/session: pre-warming engine=\(targetEngine.identifier), locale=\(resolvedLocale)")
            try await targetEngine.prepare(locale: Locale(identifier: resolvedLocale))
            try Task.checkCancellation()
            guard let self else { return }
            if "\(self.engineConfigurationID)|\(resolvedLocale)" == key {
                self.preparedConfiguration = key
            }
        }
        prewarmOperation = PrewarmOperation(token: token, key: key, task: task)
    }

    internal func cancelPrewarm() {
        prewarmOperation?.task.cancel()
        prewarmOperation = nil
    }

    private func applyPendingEngineIfNeeded() {
        guard let pendingEngine else { return }
        self.pendingEngine = nil
        apply(engine: pendingEngine.engine, configurationID: pendingEngine.configurationID)
    }

    /// Inserts a saved transcription directly into the currently focused field
    /// without leaving it on the clipboard, or copies it to the clipboard when
    /// no text field is selected.
    public func insertRecent(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard session == nil else {
            _ = copyToClipboard(text)
            NuviSound.copied()
            return
        }
        let report = await textInjector.insert(text, restoreClipboard: true)
        guard session == nil else { return }
        switch report.result {
        case .inserted:
            NuviSound.pasted()
            showTransientDeliveryFeedback(.inserted)
        case .clipboardOnly(let reason):
            NuviLog.write("Nuvi/recent: \(reason)")
            NuviSound.copied()
            showTransientDeliveryFeedback(.copied)
        case .manualFallback:
            _ = copyToClipboard(text)
            NuviSound.copied()
            showTransientDeliveryFeedback(.copied)
        }
    }

    private func showTransientDeliveryFeedback(_ completionState: DictationState) {
        cancelCompletionFeedback()
        state = completionState
        let token = UUID()
        completionToken = token
        completionCancellation = completionScheduler.schedule(
            after: CompletionFeedback.duration
        ) { [weak self] in
            guard let self,
                self.completionToken == token,
                self.session == nil,
                self.state == completionState
            else { return }
            self.completionCancellation = nil
            self.completionToken = nil
            self.state = .idle
        }
    }

    /// Hotkey / menu entry point: start when idle, stop when listening.
    public func toggle() {
        switch state {
        case .idle, .inserted, .copied, .notice, .error: start()
        case .preparing, .listening: stop()
        case .transcribing: break
        }
    }

    public func start(isPushToTalk: Bool = false) {
        // Session ownership, not presentation state, prevents duplicate starts.
        guard session == nil else { return }
        cancelCompletionFeedback()
        cancelSilenceTimer()
        hasSpokenInCurrentSession = false
        hasHeardSound = false
        lastSoundAt = nil
        voiceThreshold = VoiceThreshold()
        captureWasInterrupted = false
        NuviLog.write("Nuvi/session: start requested")
        stopRequested = false
        transcript = ""
        isLiveSession = false
        isPushToTalkSession = isPushToTalk
        // Capture this synchronously before any permission, model preparation,
        // or other suspension point. A setting change during startup belongs to
        // the next dictation, never to this one.
        let captureConfiguration = AudioCaptureConfiguration(
            duckOtherAudio: duckAudioDuringDictation(),
            input: selectedInput()
        )
        playbackName = captureConfiguration.input.playbackName
        playingApp = captureConfiguration.input.appID

        let isLive = deliveryMode() == .live
        var needsLiveTargetRetry = false
        if isLive {
            if liveTextInjector.begin() {
                liveInsertionStarted = true
                isLiveSession = true
                NuviLog.write("Nuvi/live: editable target captured, engine=\(engine.identifier)")
            } else if liveTextInjector.canRetryTargetResolution {
                needsLiveTargetRetry = true
                isLiveSession = true
                NuviLog.write("Nuvi/live: waiting for accessibility tree on frontmost app")
            } else {
                let error = NuviError.liveTargetUnavailable(
                    tr(
                        "Click a text field before starting Live",
                        "Haz clic en un campo de texto antes de iniciar Live"
                    )
                )
                NuviLog.write("Nuvi/notice \(error.logText)")
                // The last notice stays as the state after the pill hides; repeating it would show nothing.
                isPushToTalkSession = false
                state = .idle
                state = .notice(error.display)
                level = 0
                spectrum = .zero
                return
            }
        }

        let id = UUID()
        sessionID = id
        session = Task {
            await runSession(
                id: id,
                isLive: isLive,
                needsLiveTargetRetry: needsLiveTargetRetry,
                captureConfiguration: captureConfiguration
            )
        }
        level = 0
        spectrum = .zero
        state = .preparing
    }

    /// User finished speaking (or released push-to-talk).
    public func stop() {
        if state == .listening {
            performStop()
        } else if session != nil {
            // Released before the mic was live (PTT tap). Stop as soon as it is.
            stopRequested = true
        }
    }

    private func performStop() {
        guard state == .listening else { return }
        NuviLog.write("Nuvi/session: stop requested")
        cancelSilenceTimer()
        listeningLimit = nil
        state = .transcribing
        guard let id = sessionID else { return }
        guard isStillHearing(since: Date()) else { return endCapture(ownedBy: id) }
        Task { [weak self] in
            let requested = Date()
            while let self, self.ownsSession(id), self.isStillHearing(since: requested) {
                try? await Task.sleep(for: .milliseconds(20))
            }
            NuviLog.write("Nuvi/session: kept listening \(Int(Date().timeIntervalSince(requested) * 1000)) ms")
            self?.endCapture(ownedBy: id)
        }
    }

    /// People stop while they say the last word, and the audio arrives a little later.
    private enum Ending {
        static let quiet: TimeInterval = 0.3
        static let longest: TimeInterval = 0.9
        /// Music never goes quiet, and nobody is finishing a word: this is what the model needs.
        static let longestPlayback: TimeInterval = 0.3
    }

    private func isStillHearing(since requested: Date) -> Bool {
        guard let lastSoundAt else { return false }
        let now = Date()
        return now.timeIntervalSince(lastSoundAt) < Ending.quiet
            && now.timeIntervalSince(requested) < (playbackName == nil ? Ending.longest : Ending.longestPlayback)
    }

    /// The sound comes after the capture, or the microphone would hear it.
    private func endCapture(ownedBy id: UUID) {
        guard ownsSession(id), state == .transcribing else { return }
        NuviSound.stop()
        audioControl.stop(id: id) // stream ends after native teardown
    }

    private func noteSound(level: Float, ownedBy id: UUID) {
        guard ownsSession(id) else { return }
        // Once the user stops, the room is known; what follows is mostly silence.
        if state == .listening { voiceThreshold.add(level) }
        if level >= voiceThreshold.level { lastSoundAt = Date() }
    }

    /// The device is gone. What was heard is still on its way to the engine.
    private func captureInterrupted(ownedBy id: UUID) {
        guard ownsSession(id), state == .listening else { return }
        NuviLog.write("Nuvi/session: audio input lost while listening")
        captureWasInterrupted = true
        cancelSilenceTimer()
        listeningLimit = nil
        state = .transcribing
        endCapture(ownedBy: id)
    }

    /// Discard the session entirely (Esc).
    public func cancel() {
        NuviLog.write("Nuvi/session: cancel requested")
        cancelSilenceTimer()
        let cancelled = session
        let cancelledID = sessionID
        session = nil
        sessionID = nil
        cancelled?.cancel()
        if let cancelledID { audioControl.stop(id: cancelledID) }
        cancelLiveInsertion()
        NuviSound.cancel()
        clearSessionState()
    }

    private func processSilenceDetection(level: Float, ownedBy id: UUID) {
        // Holding Push-to-Talk owns the session lifetime; silence must never cut it short.
        guard ownsSession(id), state == .listening, !isPushToTalkSession, silenceDetectionEnabled() else { return }

        let speechThreshold: Float = 0.10
        // A soft voice is not silence. Breathing and keys near the microphone are.
        let silenceThreshold = max(0.03, voiceThreshold.level)

        if level >= speechThreshold {
            hasSpokenInCurrentSession = true
            cancelSilenceTimer()
            return
        }

        if hasSpokenInCurrentSession {
            if level > silenceThreshold {
                // A whisper or a soft syllable cancels the pending countdown
                cancelSilenceTimer()
            } else if silenceStopTask == nil {
                // Sustained silence starts the countdown to auto-stop
                let duration = max(0.5, silenceDurationThreshold())
                let nanos = UInt64(duration * 1_000_000_000)
                silenceStopTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: nanos)
                    guard !Task.isCancelled, let self, self.ownsSession(id), self.state == .listening else { return }
                    NuviLog.write("Nuvi/session: auto-stopping due to detected silence")
                    self.stop()
                }
            }
        }
    }

    private func startClock(ownedBy id: UUID) {
        let timer = listeningTimer()
        clock = timer == .off ? nil : ListeningClock(start: Date(), limit: timer.limit)
        listeningLimit = [timer.limit, engine.longestDictation].compactMap { $0 }.min().map { limit in
            completionScheduler.schedule(after: limit) { [weak self] in
                guard let self, self.ownsSession(id), self.state == .listening else { return }
                NuviLog.write("Nuvi/session: time limit reached")
                self.stop()
            }
        }
    }

    private func cancelSilenceTimer() {
        silenceStopTask?.cancel()
        silenceStopTask = nil
    }

    // MARK: - Session

    private func runSession(
        id: UUID,
        isLive: Bool,
        needsLiveTargetRetry: Bool,
        captureConfiguration: AudioCaptureConfiguration
    ) async {
        defer { audioControl.stop(id: id) }
        do {
            guard ownsSession(id) else { return }
            if needsLiveTargetRetry {
                let acquired = await liveTextInjector.retryBegin()
                guard ownsSession(id), !Task.isCancelled else {
                    reset(ownedBy: id)
                    return
                }
                guard acquired else {
                    notice(
                        NuviError.liveTargetUnavailable(
                            tr(
                                "Click a text field before starting Live",
                                "Haz clic en un campo de texto antes de iniciar Live"
                            )
                        ),
                        ownedBy: id
                    )
                    return
                }
                liveInsertionStarted = true
                NuviLog.write("Nuvi/live: editable target captured after accessibility wake, engine=\(engine.identifier)")
            }
            let permissionTiming = AudioPhaseTiming("permission", owner: id.uuidString)
            let permissionGranted = await audio.requestPermission(for: captureConfiguration.input)
            permissionTiming.finish()
            guard permissionGranted else {
                fail(.micPermissionDenied, ownedBy: id)
                return
            }
            guard ownsSession(id), !Task.isCancelled else {
                reset(ownedBy: id)
                return
            }

            let locale = SettingsStore.shared.localeIdentifier
            let preparationKey = "\(engineConfigurationID)|\(locale)"
            if preparedConfiguration != preparationKey {
                try await ensureEnginePrepared(forKey: preparationKey, locale: locale, ownedBy: id)
                guard ownsSession(id), !Task.isCancelled else {
                    reset(ownedBy: id)
                    return
                }
                preparedConfiguration = preparationKey
            }

            guard ownsSession(id), !Task.isCancelled else {
                reset(ownedBy: id)
                return
            }
            let buffers = try await audioControl.start(
                id: id,
                configuration: captureConfiguration,
                onLevel: { [weak self] level in
                    Task { @MainActor in
                        self?.noteSound(level: level, ownedBy: id)
                        guard let self, self.ownsSession(id), self.state == .listening else { return }
                        self.level = level
                        self.processSilenceDetection(level: level, ownedBy: id)
                    }
                },
                onSpectrum: { [weak self] spectrum in
                    Task { @MainActor in
                        self?.noteSound(level: spectrum.level, ownedBy: id)
                        guard let self, self.ownsSession(id), self.state == .listening else { return }
                        self.spectrum = spectrum
                        self.level = spectrum.level
                        if spectrum.level > 0 { self.hasHeardSound = true }
                        self.processSilenceDetection(level: spectrum.level, ownedBy: id)
                    }
                },
                onInterruption: { [weak self] in
                    Task { @MainActor in self?.captureInterrupted(ownedBy: id) }
                }
            )
            guard ownsSession(id), !Task.isCancelled else { return }
            startClock(ownedBy: id)
            state = .listening
            NuviLog.write("Nuvi/session: listening")
            NuviSound.start()

            // If the user already released PTT during start-up, stop immediately.
            if stopRequested {
                stopRequested = false
                performStop()
            }

            var liveTranscript = LiveTranscriptAssembler(
                scope: engine.resultScope,
                protectsUnfinalizedSegments: isLive
            )
            for try await event in engine.transcribe(buffers, reportingPartials: isLive) {
                guard ownsSession(id), !Task.isCancelled else { return }
                guard let assembled = liveTranscript.consume(event) else { continue }
                hasSpokenInCurrentSession = true
                cancelSilenceTimer()
                transcript = assembled
                if isLive {
                    try await updateLiveInsertion(with: assembled, ownedBy: id)
                }
            }

            guard ownsSession(id), !Task.isCancelled else {
                reset(ownedBy: id)
                return
            }

            let result = try await deliver(ownedBy: id)
            finish(result, ownedBy: id)
        } catch is CancellationError {
            reset(ownedBy: id)
        } catch {
            let failure = Self.describe(error)
            fail(failure == .noAudioReceived && playbackName != nil ? .systemAudioSilent : failure, ownedBy: id)
        }
    }

    private func ensureEnginePrepared(
        forKey preparationKey: String,
        locale: String,
        ownedBy id: UUID
    ) async throws {
        if let activePrewarm = prewarmOperation {
            if activePrewarm.key == preparationKey {
                NuviLog.write("Nuvi/session: awaiting in-flight pre-warm for engine=\(engine.identifier), locale=\(locale)")
                let timing = AudioPhaseTiming("engine_prepare_coalesced", owner: id.uuidString)
                defer { timing.finish() }
                try await Self.awaitWithoutCancelling(activePrewarm.task)
                return
            }
            cancelPrewarm()
        }
        NuviLog.write("Nuvi/session: preparing engine=\(engine.identifier), locale=\(locale)")
        let timing = AudioPhaseTiming("engine_prepare", owner: id.uuidString)
        defer { timing.finish() }
        try await engine.prepare(locale: Locale(identifier: locale))
    }

    /// Awaits a background warm-up task while honoring cancellation of the
    /// current dictation session without aborting the background warm-up itself,
    /// so the very next Push-to-Talk starts instantly.
    private static func awaitWithoutCancelling(_ task: Task<Void, Error>) async throws {
        struct AwaitState {
            var continuation: CheckedContinuation<Void, Error>?
            var result: Result<Void, Error>?
        }
        let state = OSAllocatedUnfairLock(initialState: AwaitState())
        let complete: @Sendable (Result<Void, Error>) -> Void = { outcome in
            let continuation: CheckedContinuation<Void, Error>? = state.withLock { s in
                guard s.result == nil else { return nil }
                s.result = outcome
                let pending = s.continuation
                s.continuation = nil
                return pending
            }
            continuation?.resume(with: outcome)
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let immediate: Result<Void, Error>? = state.withLock { s in
                    if let existing = s.result { return existing }
                    s.continuation = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(with: immediate)
                    return
                }
                Task {
                    do {
                        try await task.value
                        complete(.success(()))
                    } catch {
                        complete(.failure(error))
                    }
                }
            }
        } onCancel: {
            complete(.failure(CancellationError()))
        }
    }

    private func deliver(ownedBy id: UUID) async throws -> InjectionResult? {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Run through the active mode (vocabulary + formatting + affixes). The
        // frontmost app may auto-activate a bound mode.
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let mode = modes.effectiveMode(frontmostBundleID: frontmost)
        let transformed = mode.transform(trimmed, vocabulary: vocabulary)
        let polished: String
        if mode.aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            polished = transformed
        } else {
            polished = await textPolisher.polish(transformed, instruction: mode.aiPrompt)
            guard ownsSession(id), !Task.isCancelled else { throw CancellationError() }
        }
        let output = try await textTranslator.translate(polished, to: translationTarget())
        guard ownsSession(id), !Task.isCancelled else { throw CancellationError() }

        NuviLog.write("Nuvi/session: delivering text, characters=\(output.count)")
        let restoreClipboard = SettingsStore.shared.restoreClipboard
        let result: InjectionResult
        if liveInsertionStarted {
            history.add(output) // Live never starts in a password field.
            result = await liveTextInjector.finish(output, restoreClipboard: restoreClipboard)
            guard ownsSession(id), !Task.isCancelled else { throw CancellationError() }
            liveInsertionStarted = false
        } else {
            let report = await textInjector.insert(output, restoreClipboard: restoreClipboard)
            result = report.result
            // Also when the insertion failed: the history is where the text can be found again.
            if !report.isPrivate { history.add(output) }
        }
        guard ownsSession(id), !Task.isCancelled else { throw CancellationError() }
        switch result {
        case .inserted:
            NuviSound.pasted()
        case .clipboardOnly(let reason):
            NuviSound.copied()
            NuviLog.write("Nuvi/inject: \(reason)")
        case .manualFallback:
            break // `fail` announces it, with its sound.
        }
        return result
    }

    private func finish(_ result: InjectionResult?, ownedBy id: UUID) {
        guard ownsSession(id) else { return }
        switch result {
        case .some(.clipboardOnly):
            complete(as: .copied, ownedBy: id)
        case .some(.manualFallback(let failure)):
            fail(.insertion(failure), ownedBy: id)
        case .some(.inserted) where captureWasInterrupted, .none where captureWasInterrupted:
            notice(.captureInterrupted, ownedBy: id)
        case .some(.inserted):
            complete(as: .inserted, ownedBy: id)
        case .none:
            // Listened but produced nothing — surface it instead of failing silently.
            notice(playbackName != nil && !hasHeardSound ? .systemAudioSilent : .noSpeechDetected, ownedBy: id)
        }
    }

    private func ownsSession(_ id: UUID) -> Bool {
        sessionID == id
    }

    private func reset(ownedBy id: UUID) {
        guard ownsSession(id) else { return }
        clearSessionState()
    }

    private func clearSessionState() {
        cancelSilenceTimer()
        listeningLimit = nil
        hasSpokenInCurrentSession = false
        cancelLiveInsertion()
        cancelCompletionFeedback()
        state = .idle
        level = 0
        spectrum = .zero
        transcript = ""
        session = nil
        sessionID = nil
        stopRequested = false
        isLiveSession = false
        isPushToTalkSession = false
        applyPendingEngineIfNeeded()
    }

    private func complete(as completionState: DictationState, ownedBy id: UUID) {
        guard ownsSession(id) else { return }
        cancelCompletionFeedback()
        state = completionState
        level = 0
        spectrum = .zero
        transcript = ""
        session = nil
        sessionID = nil
        stopRequested = false
        liveInsertionStarted = false
        isLiveSession = false
        isPushToTalkSession = false
        applyPendingEngineIfNeeded()

        let token = UUID()
        completionToken = token
        completionCancellation = completionScheduler.schedule(
            after: CompletionFeedback.duration
        ) { [weak self] in
            guard let self,
                self.completionToken == token,
                self.session == nil,
                self.state == completionState
            else { return }
            self.completionCancellation = nil
            self.completionToken = nil
            self.state = .idle
        }
    }

    private func cancelCompletionFeedback() {
        completionCancellation?.cancel()
        completionCancellation = nil
        completionToken = nil
    }

    /// Non-fatal feedback (nothing said, nothing playing). Frees the session so
    /// the user can immediately try again, and always leaves a coded log trail.
    private func notice(_ error: NuviError, ownedBy id: UUID) {
        guard ownsSession(id) else { return }
        cancelCompletionFeedback()
        cancelLiveInsertion()
        NuviLog.write("Nuvi/notice \(error.logText)")
        state = .notice(error.display)
        level = 0
        spectrum = .zero
        transcript = ""
        session = nil
        sessionID = nil
        stopRequested = false
        isLiveSession = false
        isPushToTalkSession = false
        applyPendingEngineIfNeeded()
    }

    private func fail(_ error: NuviError, ownedBy id: UUID) {
        guard ownsSession(id) else { return }
        cancelCompletionFeedback()
        cancelLiveInsertion()
        NuviLog.write("Nuvi/error \(error.logText)")
        audioControl.stop(id: id)
        NuviSound.error()
        state = .error(error.display)
        level = 0
        spectrum = .zero
        transcript = ""
        session = nil
        sessionID = nil
        stopRequested = false
        isLiveSession = false
        isPushToTalkSession = false
        applyPendingEngineIfNeeded()
    }

    private func updateLiveInsertion(with text: String, ownedBy id: UUID) async throws {
        guard liveInsertionStarted, !text.isEmpty else { return }
        let updated = await liveTextInjector.update(text)
        guard ownsSession(id), !Task.isCancelled else { throw CancellationError() }
        if !updated {
            // Live is target-bound by design. Continuing after focus changes
            // could insert the next revision into the wrong field, so stop the
            // session instead of silently degrading to standard delivery.
            NuviLog.write("Nuvi/live: editable target lost; stopping live session")
            liveTextInjector.cancel()
            liveInsertionStarted = false
            throw NuviError.liveTargetUnavailable(
                tr(
                    "Live stopped: the text field changed",
                    "Live se detuvo: cambió el campo de texto"
                )
            )
        }
    }

    private func cancelLiveInsertion() {
        guard liveInsertionStarted else { return }
        liveTextInjector.cancel()
        liveInsertionStarted = false
    }

    /// Map any thrown error to a coded `NuviError`. Already-coded errors pass
    /// through untouched, so engine-level codes survive to the UI and the log.
    private static func describe(_ error: Error) -> NuviError {
        if let coded = error as? NuviError { return coded }
        if case AudioCaptureError.microphoneInUse = error { return .micInUse }
        if case let AudioCaptureError.microphoneUnavailable(reason) = error { return .micUnavailable(reason) }
        if case let AudioCaptureError.nativeDuckingUnavailable(reason) = error { return .nativeDuckingUnavailable(reason) }
        if case let TranscriptionError.unsupportedLocale(id) = error { return .unsupportedLocale(id) }
        if case TranscriptionError.assetUnavailable = error { return .assetUnavailable }
        if case let TranscriptionError.engineUnavailable(reason) = error { return .engineUnavailable(reason) }
        if case let TranscriptionError.underlying(reason) = error { return .engineFailed(reason) }
        return .unexpected(String(describing: error))
    }
}
