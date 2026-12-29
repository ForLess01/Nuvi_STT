import SwiftUI
import XCTest
import AVFoundation
import Combine
@testable import Nuvi

@MainActor
final class DictationControllerTests: XCTestCase {
    func testCanRetryAfterPrepareError() async throws {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.prepareError = FakeError.prepareFailed
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector())

        controller.start()
        await waitUntil {
            if case .error = controller.state { return true }; return false
        }

        engine.prepareError = nil
        controller.start()
        await waitUntil { controller.state == .listening }

        XCTAssertEqual(controller.state, .listening)
        controller.cancel()
    }

    func testStartSnapshotsAudioDuckingBeforePermissionAwaits() async {
        let audio = FakeAudioCapture()
        audio.holdPermission = true
        let engine = FakeEngine()
        var requestedDucking = true
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            duckAudioDuringDictation: { requestedDucking }
        )

        controller.start()
        await waitUntil { audio.permissionRequestCount == 1 }
        requestedDucking = false
        audio.releasePermission()
        await waitUntil { controller.state == .listening }

        XCTAssertEqual(audio.configurations, [AudioCaptureConfiguration(duckOtherAudio: true)])
        controller.cancel()
    }

    func testAudioCaptureConvenienceStartDefaultsToNonDuckingConfiguration() throws {
        let audio = FakeAudioCapture()
        _ = try audio.start()

        XCTAssertEqual(audio.configurations, [AudioCaptureConfiguration(duckOtherAudio: false)])
        audio.stop()
    }

    func testMicrophoneInUseShowsSpecificError() async throws {
        let audio = FakeAudioCapture()
        audio.startError = AudioCaptureError.microphoneInUse
        let engine = FakeEngine()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector())

        controller.start()
        await waitUntil { controller.state == .error(NuviError.micInUse.display) }

        // The surfaced message carries the stable code so failures are never silent
        // and are reportable: "Microphone is being used by another app (NUVI-A02)".
        XCTAssertEqual(controller.state, .error(NuviError.micInUse.display))
        XCTAssertTrue(NuviError.micInUse.display.contains("NUVI-A02"))
    }

    /// Denied permission and nothing playing both arrive as pure silence.
    func testSilentSystemSoundExplainsWhatToCheck() async throws {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.final("")]
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            audioInput: { .systemAudio })

        controller.start()
        XCTAssertNotNil(controller.playbackName)
        await waitUntil { controller.state == .notice(NuviError.systemAudioSilent.display) }
        XCTAssertEqual(controller.state, .notice(NuviError.systemAudioSilent.display))
        XCTAssertTrue(NuviError.systemAudioSilent.display.contains("NUVI-A07"))
    }

    /// The pill, the permission and the capture must agree on what is being heard.
    func testInputChangedWhileStartingBelongsToTheNextDictation() async throws {
        let audio = FakeAudioCapture()
        audio.holdPermission = true
        var selected = AudioInputSelection.systemAudio
        let controller = DictationController(
            audio: audio,
            engine: FakeEngine(),
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            audioInput: { selected })
        controller.start()
        await waitUntil { audio.permissionRequestCount == 1 }
        selected = .device(uid: "usb-mic")
        audio.releasePermission()
        await waitUntil { audio.configurations.count == 1 }
        XCTAssertEqual(audio.permissionInputs, [.systemAudio])
        XCTAssertEqual(audio.configurations.map(\.input), [.systemAudio])
        XCTAssertNotNil(controller.playbackName)
        controller.cancel()
    }

    private func makeTimedController(
        _ timer: ListeningTimer, scheduler: ManualCompletionFeedbackScheduler,
        input: AudioInputSelection = .automatic
    ) -> DictationController {
        DictationController(
            audio: FakeAudioCapture(), engine: FakeEngine(), history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: FakeTextInjector(),
            audioInput: { input }, listeningTimer: { timer },
            engineConfigurationID: nil, completionScheduler: scheduler)
    }

    func testTheTimeLimitEndsTheDictationAndDeliversIt() async {
        let scheduler = ManualCompletionFeedbackScheduler()
        let controller = makeTimedController(.oneMinute, scheduler: scheduler)
        controller.start()
        await waitUntil { controller.state == .listening }
        XCTAssertEqual(scheduler.scheduledDelays, [60])
        XCTAssertEqual(controller.clock?.limit, 60)
        scheduler.firePending()
        XCTAssertEqual(controller.state, .transcribing, "It stops as if the user had stopped it")
        controller.cancel()
    }

    /// An engine that cannot keep more audio ends the dictation instead of losing it.
    func testTheEngineLimitEndsTheDictationUnlessTheTimerIsShorter() async {
        for (timer, delay) in [(ListeningTimer.off, 90.0), (.oneMinute, 60)] {
            let scheduler = ManualCompletionFeedbackScheduler()
            let engine = FakeEngine()
            engine.longestDictation = 90
            let controller = DictationController(
                audio: FakeAudioCapture(), engine: engine, history: HistoryStore(), vocabulary: VocabularyStore(),
                modes: ModesStore(), textInjector: FakeTextInjector(), listeningTimer: { timer },
                engineConfigurationID: nil, completionScheduler: scheduler
            )
            controller.start()
            await waitUntil { controller.state == .listening }
            XCTAssertEqual(scheduler.scheduledDelays, [delay])
            XCTAssertEqual(controller.clock?.limit, timer.limit, "The pill only shows what the user chose")
            scheduler.firePending()
            XCTAssertEqual(controller.state, .transcribing)
            controller.cancel()
        }
    }

    func testStoppingEarlyDropsTheTimeLimit() async {
        let scheduler = ManualCompletionFeedbackScheduler()
        let controller = makeTimedController(.oneMinute, scheduler: scheduler)
        controller.start()
        await waitUntil { controller.state == .listening }
        controller.stop()
        XCTAssertTrue(scheduler.allScheduledWorkWasCancelled)
        controller.cancel()
    }

    func testTheTimerCanShowTimeWithoutLimitOrBeOff() async {
        for (timer, shows) in [(ListeningTimer.elapsed, true), (.off, false)] {
            let scheduler = ManualCompletionFeedbackScheduler()
            let controller = makeTimedController(timer, scheduler: scheduler, input: .app(bundleID: "com.spotify.client"))
            controller.start()
            await waitUntil { controller.state == .listening }
            XCTAssertEqual(controller.clock != nil, shows)
            XCTAssertNil(controller.clock?.limit)
            XCTAssertTrue(scheduler.scheduledDelays.isEmpty)
            XCTAssertEqual(controller.playingApp, "com.spotify.client")
            controller.cancel()
        }
    }

    /// Music never goes quiet, so an app is heard only as long as the model needs.
    func testStoppingWhileAnAppPlaysWaitsLess() async {
        let audio = FakeAudioCapture()
        let controller = await makeListeningController(audio, input: .app(bundleID: "com.apple.finder"))
        audio.onLevel?(0.4)
        await waitUntil { controller.level == 0.4 }
        controller.stop()
        let requested = Date()
        while !audio.controlEvents.contains("stop"), Date().timeIntervalSince(requested) < 2 {
            audio.onLevel?(0.4)
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(Date().timeIntervalSince(requested), 0.25)
        XCTAssertLessThan(Date().timeIntervalSince(requested), 0.48)
        controller.cancel()
    }

    private func makeListeningController(
        _ audio: FakeAudioCapture, input: AudioInputSelection = .automatic
    ) async -> DictationController {
        let controller = DictationController(
            audio: audio, engine: FakeEngine(), history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(),
            textInjector: FakeTextInjector(), audioInput: { input }, listeningTimer: { .off })
        controller.start()
        await waitUntil { controller.state == .listening }
        return controller
    }

    /// People press stop while they finish the last word.
    func testStoppingWhileSomeoneSpeaksWaitsForTheLastWord() async {
        let audio = FakeAudioCapture()
        let controller = await makeListeningController(audio)
        audio.onLevel?(0.4)
        await waitUntil { controller.level == 0.4 }
        controller.stop()
        XCTAssertEqual(controller.state, .transcribing, "The pill answers at once")
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(audio.controlEvents.contains("stop"), "Still hearing the end of the word")
        let requested = Date()
        while !audio.controlEvents.contains("stop"), Date().timeIntervalSince(requested) < 2 {
            audio.onLevel?(0.4) // music never goes quiet
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(audio.controlEvents.contains("stop"))
        XCTAssertLessThan(Date().timeIntervalSince(requested), 1)
        controller.cancel()
    }

    /// The end of a word fades below any level that fits every voice and room.
    func testStoppingWhileTheVoiceFadesWaitsForTheLastWord() async {
        let audio = FakeAudioCapture()
        let controller = await makeListeningController(audio)
        for level in Array(repeating: Float(0.004), count: 40) + [0.4] { audio.onLevel?(level) }
        await waitUntil { controller.level == 0.4 }
        for _ in 0..<25 { audio.onLevel?(0.03); try? await Task.sleep(for: .milliseconds(10)) }
        controller.stop()
        for _ in 0..<15 { audio.onLevel?(0.03); try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(audio.controlEvents.contains("stop"), "Still hearing the end of the word")
        await waitUntil { audio.controlEvents.contains("stop") }
        XCTAssertTrue(audio.controlEvents.contains("stop"))
        controller.cancel()
    }

    func testStoppingInARoomWithSteadyNoiseDoesNotWait() async {
        let audio = FakeAudioCapture()
        let controller = await makeListeningController(audio)
        for _ in 0..<60 { audio.onLevel?(0.02) }
        await waitUntil { controller.level == 0.02 }
        controller.stop()
        let requested = Date()
        await waitUntil { audio.controlEvents.contains("stop") }
        XCTAssertLessThan(Date().timeIntervalSince(requested), 0.25)
        controller.cancel()
    }

    func testAutoStopDoesNotTakeASoftVoiceForSilence() async {
        let audio = FakeAudioCapture()
        let controller = DictationController(
            audio: audio, engine: FakeEngine(), history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(),
            textInjector: FakeTextInjector(), silenceDetectionEnabled: { true },
            silenceDurationThreshold: { 0.5 }, listeningTimer: { .off })
        controller.start()
        await waitUntil { controller.state == .listening }
        for level in Array(repeating: Float(0.004), count: 40) + [0.4] { audio.onLevel?(level) }
        for _ in 0..<70 { audio.onLevel?(0.05); try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.state, .listening)
        controller.cancel()
    }

    /// A microphone that is unplugged ends the audio: the text is kept, and the user must know.
    func testLosingTheInputDeliversTheTextAndSaysSo() async {
        for (events, inserted) in [([TranscriptionEvent.final("what was heard")], ["what was heard"]), ([.final("")], [])] {
            let audio = FakeAudioCapture()
            let engine = FakeEngine()
            let injector = FakeTextInjector()
            let controller = DictationController(
                audio: audio, engine: engine, history: HistoryStore(),
                vocabulary: VocabularyStore(), modes: ModesStore(),
                textInjector: injector, listeningTimer: { .off })
            controller.start()
            await waitUntil { controller.state == .listening }
            audio.onInterruption?()
            await waitUntil { controller.state == .transcribing }
            XCTAssertEqual(controller.state, .transcribing, "It is not listening any more")
            events.forEach(engine.emit)
            engine.finish()
            await waitUntil { controller.state == .notice(NuviError.captureInterrupted.display) }
            XCTAssertEqual(controller.state, .notice(NuviError.captureInterrupted.display))
            XCTAssertEqual(injector.insertedTexts, inserted)
        }
    }

    /// A dictated password must not stay in the history, whether or not it reached the field.
    func testHistoryKeepsWhatWasDictatedExceptPasswords() async {
        let results: [InjectionResult] = [.inserted, .manualFallback(.eventsNotSent)]
        for (result, isPrivate) in results.flatMap({ [($0, true), ($0, false)] }) {
            let history = HistoryStore(isHistoryEnabled: { true })
            let engine = FakeEngine()
            engine.events = [.final("dictated")]
            let injector = FakeTextInjector(result: result, isPrivate: isPrivate)
            let controller = DictationController(
                audio: FakeAudioCapture(), engine: engine, history: history,
                vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector)
            controller.start()
            await waitUntil { !injector.insertedTexts.isEmpty && controller.state != .listening }
            XCTAssertEqual(history.entries.map(\.text), isPrivate ? [] : ["dictated"], "\(result)")
            controller.cancel()
        }
    }

    func testStoppingInSilenceDoesNotWait() async {
        let audio = FakeAudioCapture()
        let controller = await makeListeningController(audio)
        audio.onLevel?(0.01)
        controller.stop()
        await waitUntil { audio.controlEvents.contains("stop") }
        XCTAssertTrue(audio.controlEvents.contains("stop"))
        controller.cancel()
    }

    /// The icon and the timer appear with the state; a narrower window cuts both sides.
    func testThePillWindowFitsTheIconAndTheTimer() async throws {
        let controller = makeTimedController(
            .elapsed, scheduler: ManualCompletionFeedbackScheduler(), input: .app(bundleID: "com.apple.finder")
        )
        let window = PillWindowController(controller: controller)
        let observer = controller.$state.removeDuplicates().sink { if $0 != .idle { window.show() } }
        defer { observer.cancel(); controller.cancel(); window.pillPanel.orderOut(nil) }
        controller.start()
        await waitUntil { controller.state == .listening }
        try await Task.sleep(for: .milliseconds(200))

        let hosting = try XCTUnwrap(window.pillPanel.contentView?.subviews.first)
        let expected = NSHostingView(rootView: PillView(controller: controller)).fittingSize.width
        XCTAssertEqual(hosting.frame.width, expected, accuracy: 1)
        XCTAssertGreaterThan(window.pillPanel.frame.width, expected + 60, "Room for the mist")
    }

    func testTheClockCountsUpOrDown() {
        let start = Date(timeIntervalSince1970: 0)
        func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
        let elapsed = ListeningClock(start: start, limit: nil), limited = ListeningClock(start: start, limit: 120)
        XCTAssertEqual([0, 9, 75, 600].map { elapsed.text(at: at($0)) }, ["0:00", "0:09", "1:15", "10:00"])
        XCTAssertEqual([0.0, 0.96, 1, 119, 121].map { limited.text(at: at($0)) }, ["2:00", "1:59", "1:59", "0:01", "0:00"])
        XCTAssertFalse(limited.isEnding(at: at(100)))
        XCTAssertTrue(limited.isEnding(at: at(111)))
        XCTAssertFalse(elapsed.isEnding(at: at(1)))
    }

    func testEmptyTranscriptShowsCodedNoticeInsteadOfSilence() async throws {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.final("")] // listened, but nothing was said
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector())

        controller.start()
        await waitUntil { controller.state == .notice(NuviError.noSpeechDetected.display) }

        // Previously this path reset to .idle silently. Now it must surface a code.
        XCTAssertEqual(controller.state, .notice(NuviError.noSpeechDetected.display))
        XCTAssertTrue(NuviError.noSpeechDetected.display.contains("NUVI-T05"))
    }

    func testCancelDoesNotDeliverLateText() async throws {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let injector = FakeTextInjector()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: injector)

        controller.start()
        await waitUntil { controller.state == .listening }
        controller.cancel()
        try? await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(injector.insertedTexts, [])
    }

    func testLosingTheTextIsShownAsACodedError() async throws {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.final("hello")]
        let injector = FakeTextInjector(result: .manualFallback(.targetChanged))
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: injector
        )

        controller.start()
        let expected = NuviError.insertion(.targetChanged).display
        await waitUntil { controller.state == .error(expected) }

        XCTAssertEqual(controller.state, .error(expected))
        XCTAssertTrue(expected.contains("NUVI-O04"))
    }

    /// The pill takes its ideal size, where a text is a single line unless its width is given.
    func testALongMessageTakesTwoLinesInThePill() async {
        func pillSize(_ failure: Error) async -> NSSize {
            let audio = FakeAudioCapture()
            audio.startError = failure
            let controller = DictationController(
                audio: audio, engine: FakeEngine(), history: HistoryStore(), vocabulary: VocabularyStore(),
                modes: ModesStore(), textInjector: FakeTextInjector(), deliveryMode: { .standard }
            )
            controller.start()
            await waitUntil { if case .error = controller.state { return true } else { return false } }
            let label = NSHostingView(rootView: PillView(controller: controller).label)
            return label.fittingSize
        }
        let short = await pillSize(NuviError("NUVI-X01", "Short"))
        let long = await pillSize(NuviError("NUVI-X01", String(repeating: "message ", count: 9)))
        XCTAssertLessThan(short.width, 150)
        XCTAssertEqual(long.width, PillDisplayText.maxWidth, accuracy: 1)
        XCTAssertEqual(long.height, short.height * 2, accuracy: 3)
    }

    func testReconfigurationPreparesNewEngineWithSameLocale() async throws {
        let audio = FakeAudioCapture()
        let first = FakeEngine(identifier: "first")
        let second = FakeEngine(identifier: "second")
        let controller = DictationController(
            audio: audio,
            engine: first,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: "speech-analyzer:model-a"
        )

        controller.start()
        await waitUntil { controller.state == .listening }
        controller.cancel()
        await Task.yield()

        controller.reconfigure(engine: second, configurationID: "whisperkit:model-b")
        controller.start()
        await waitUntil { controller.state == .listening }

        XCTAssertEqual(first.preparedLocales.count, 1)
        XCTAssertEqual(second.preparedLocales.count, 1)
        controller.cancel()
    }

    func testReconfigurationDuringSessionAppliesAfterCancellation() async throws {
        let audio = FakeAudioCapture()
        let first = FakeEngine(identifier: "first")
        let second = FakeEngine(identifier: "second")
        let controller = DictationController(
            audio: audio,
            engine: first,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: "first:model-a"
        )

        controller.start()
        await waitUntil { controller.state == .listening }
        controller.reconfigure(engine: second, configurationID: "second:model-b")
        controller.cancel()
        await Task.yield()
        controller.start()
        await waitUntil { controller.state == .listening }

        XCTAssertEqual(first.preparedLocales.count, 1)
        XCTAssertEqual(second.preparedLocales.count, 1)
        controller.cancel()
    }

    func testReturningToActiveConfigurationClearsPendingEngine() async throws {
        let audio = FakeAudioCapture()
        let first = FakeEngine(identifier: "first")
        let pending = FakeEngine(identifier: "pending")
        let controller = DictationController(
            audio: audio,
            engine: first,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: "first:model-a"
        )

        controller.start()
        await waitUntil { controller.state == .listening }
        controller.reconfigure(engine: pending, configurationID: "second:model-b")
        controller.reconfigure(engine: first, configurationID: "first:model-a")
        controller.cancel()
        await Task.yield()
        controller.start()
        await waitUntil { controller.state == .listening }

        XCTAssertEqual(first.preparedLocales.count, 1)
        XCTAssertEqual(pending.preparedLocales.count, 0)
        controller.cancel()
    }

    func testImmediateCancelRestartKeepsNewSessionAndDefersReconfiguration() async throws {
        let audio = FakeAudioCapture()
        let first = FakeEngine(identifier: "first")
        let replacement = FakeEngine(identifier: "replacement")
        let controller = DictationController(
            audio: audio,
            engine: first,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: "first:model-a"
        )

        controller.start()
        await waitUntil { controller.state == .listening }
        controller.cancel()
        controller.start() // Intentionally no yield: session A cleanup may still be running.
        controller.reconfigure(engine: replacement, configurationID: "replacement:model-b")
        await waitUntil { controller.state == .listening }
        try? await Task.sleep(nanoseconds: 30_000_000)

        XCTAssertEqual(controller.state, .listening)
        XCTAssertEqual(replacement.preparedLocales.count, 0)

        controller.cancel()
        controller.start()
        await waitUntil { controller.state == .listening }
        XCTAssertEqual(replacement.preparedLocales.count, 1)
        controller.cancel()
    }

    func testInsertedStateTransitionsToIdleWhenCompletionFeedbackExpires() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.final("completed text")]
        let scheduler = ManualCompletionFeedbackScheduler()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(isHistoryEnabled: { true }),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: nil,
            completionScheduler: scheduler
        )

        controller.start()
        await yieldUntil { controller.state == .inserted }

        XCTAssertEqual(controller.state, .inserted)
        XCTAssertEqual(scheduler.scheduledDelays, [0.9])
        scheduler.firePending()
        XCTAssertEqual(controller.state, .idle)
    }

    func testTranslatedOutputIsInsertedAndStoredAsTheRecentTranscription() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.final("texto original")]
        let history = HistoryStore(isHistoryEnabled: { true })
        let injector = FakeTextInjector()
        let translator = FakeTextTranslator(output: "translated output")
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: history,
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: injector,
            textTranslator: translator,
            translationTarget: { .englishUK }
        )

        controller.start()
        await yieldUntil { controller.state == .inserted }

        XCTAssertEqual(translator.requests, [.init(text: "texto original", target: .englishUK)])
        XCTAssertEqual(injector.insertedTexts, ["translated output"])
        XCTAssertEqual(history.entries.map(\.text), ["translated output"])
    }

    func testClipboardDeliveryShowsCopiedCompletionState() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.final("copy me")]
        let scheduler = ManualCompletionFeedbackScheduler()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(isHistoryEnabled: { true }),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(result: .clipboardOnly("Copied to clipboard")),
            engineConfigurationID: nil,
            completionScheduler: scheduler
        )

        controller.start()
        await yieldUntil { controller.state == .copied }

        XCTAssertEqual(controller.state, .copied)
        XCTAssertEqual(scheduler.scheduledDelays, [0.9])
        scheduler.firePending()
        XCTAssertEqual(controller.state, .idle)
    }

    func testTranslationFailureDoesNotInsertOrPersistTheOriginalText() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.final("private original")]
        let history = HistoryStore(isHistoryEnabled: { true })
        let injector = FakeTextInjector()
        let failure = NuviError.translationFailed("language model unavailable")
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: history,
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: injector,
            textTranslator: FailingTextTranslator(error: failure),
            translationTarget: { .portugueseBrazil }
        )

        controller.start()
        await yieldUntil { controller.state == .error(failure.display) }

        XCTAssertEqual(controller.state, .error(failure.display))
        XCTAssertTrue(injector.insertedTexts.isEmpty)
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testLiveModeStreamsPartialRevisionsAndCommitsFinalTextWithoutDuplicateInsertion() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.partial("Hello"), .partial("Hello wor"), .final("Hello world")]
        let standardInjector = FakeTextInjector()
        let liveInjector = FakeLiveTextInjector()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(isHistoryEnabled: { true }),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: standardInjector,
            liveTextInjector: liveInjector,
            deliveryMode: { .live }
        )

        controller.start()
        await yieldUntil { controller.state == .inserted }

        XCTAssertEqual(liveInjector.updates, ["Hello", "Hello wor", "Hello world"])
        XCTAssertEqual(liveInjector.finishedTexts, ["Hello world"])
        XCTAssertTrue(standardInjector.insertedTexts.isEmpty)
        XCTAssertEqual(engine.reportingPartialsRequests, [true])
    }

    func testStandardFinalReplacesDisjointUncommittedHypotheses() async {
        let engine = FakeEngine()
        engine.events = [.partial("Wrong initial guess"), .partial("Correct hypothesis"), .final("Correct result.")]
        let injector = FakeTextInjector()
        let controller = DictationController(
            audio: FakeAudioCapture(), engine: engine, history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector,
            deliveryMode: { .standard }
        )
        controller.start()
        await yieldUntil { controller.state == .inserted }
        XCTAssertEqual(injector.insertedTexts, ["Correct result."])
    }

    func testStandardPreservesSegmentFinalsAndDeduplicatesCumulativeFinals() async {
        let cases: [(TranscriptionResultScope, [TranscriptionEvent])] = [
            (
                .segment,
                [
                    .partial("First phrase"), .final("First phrase."),
                    .partial("Second phrase"), .final("Second phrase.")
                ]
            ),
            (
                .session,
                [
                    .final("First phrase."), .partial("First phrase. Second phrase"),
                    .final("First phrase. Second phrase.")
                ]
            )
        ]
        for (scope, events) in cases {
            let engine = FakeEngine()
            engine.resultScope = scope
            engine.events = events
            let injector = FakeTextInjector()
            let controller = DictationController(
                audio: FakeAudioCapture(), engine: engine, history: HistoryStore(),
                vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector,
                deliveryMode: { .standard }
            )
            controller.start()
            await yieldUntil { controller.state == .inserted }
            XCTAssertEqual(injector.insertedTexts, ["First phrase. Second phrase."])
            XCTAssertEqual(engine.reportingPartialsRequests, [false])
        }
    }

    func testSegmentFinalsKeepEveryWordThatRepeatsAcrossTheirBoundary() async {
        let cases: [(segments: [String], expected: String)] = [
            (["No", " Nosotros vamos"], "No Nosotros vamos"),
            (["No.", " No."], "No. No."),
            (["Compra pan.", " Pan integral, no blanco."], "Compra pan. Pan integral, no blanco."),
            (["El código es 5 5", " 5 5 3 2"], "El código es 5 5 5 5 3 2")
        ]
        for mode: DictationDeliveryMode in [.standard, .live] {
            for (segments, expected) in cases {
                let output = await deliveredText(
                    for: segments.flatMap { [.partial($0), .final($0)] },
                    mode: mode
                )
                XCTAssertEqual(output, expected, "mode=\(mode)")
            }
        }
    }

    func testSegmentPartialRevisionReplacesOnlyItsOwnSegment() async {
        let output = await deliveredText(
            for: [.final("First sentence."), .partial(" beach"), .partial(" peach"), .final(" peach")],
            mode: .live
        )
        XCTAssertEqual(output, "First sentence. peach")
    }

    func testSessionFinalReplacesHypothesesEvenWhenItsOpeningWordsWereCorrected() async {
        let output = await deliveredText(
            for: [
                .partial("Hola a todos los presentes"), .partial("el informe está listo"),
                .final("Buenas a todos. El informe está listo.")
            ],
            scope: .session,
            mode: .live
        )
        XCTAssertEqual(output, "Buenas a todos. El informe está listo.")
    }

    func testSegmentAssemblerIgnoresContractionsAndEmptyResults() {
        var assembler = LiveTranscriptAssembler(scope: .segment)

        XCTAssertEqual(assembler.consume(.final("First sentence.")), "First sentence.")
        XCTAssertEqual(assembler.consume(.partial(" Second one")), "First sentence. Second one")
        XCTAssertNil(assembler.consume(.partial(" Second")))
        XCTAssertNil(assembler.consume(.final("  ")))
        XCTAssertEqual(assembler.consume(.final(" Second.")), "First sentence. Second.")
    }

    func testSessionPartialNeverSplitsAWordAfterAProtectedPrefix() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        _ = assembler.consume(.partial("No"))
        _ = assembler.consume(.partial("quiero"))
        XCTAssertEqual(assembler.committed, "No")
        XCTAssertEqual(assembler.consume(.partial("Nosotros vamos")), "No quiero Nosotros vamos")
    }

    private func deliveredText(
        for events: [TranscriptionEvent],
        scope: TranscriptionResultScope = .segment,
        mode: DictationDeliveryMode
    ) async -> String? {
        let engine = FakeEngine()
        engine.resultScope = scope
        engine.events = events
        let injector = FakeTextInjector()
        let liveInjector = FakeLiveTextInjector()
        let controller = DictationController(
            audio: FakeAudioCapture(), engine: engine, history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector,
            liveTextInjector: liveInjector, deliveryMode: { mode }
        )
        controller.start()
        await yieldUntil { controller.state == .inserted }
        return mode == .live ? liveInjector.finishedTexts.last : injector.insertedTexts.last
    }

    func testLiveModePreservesCommittedTextWhenEngineRestartsAfterPause() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [
            .partial("Primera frase"),
            .final("Primera frase."),
            .partial("Segunda frase"),
            .partial("Segunda frase continúa"),
            .final("Segunda frase continúa.")
        ]
        let liveInjector = FakeLiveTextInjector()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            liveTextInjector: liveInjector,
            deliveryMode: { .live }
        )

        controller.start()
        await yieldUntil { controller.state == .inserted }

        XCTAssertEqual(
            liveInjector.updates,
            [
                "Primera frase",
                "Primera frase.",
                "Primera frase. Segunda frase",
                "Primera frase. Segunda frase continúa",
                "Primera frase. Segunda frase continúa."
            ]
        )
        XCTAssertEqual(
            liveInjector.finishedTexts,
            ["Primera frase. Segunda frase continúa."]
        )
    }

    func testLiveAssemblerIgnoresSilenceAndProtectsDisjointPartialRestart() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(assembler.consume(.partial("Keep this text")), "Keep this text")
        XCTAssertNil(assembler.consume(.partial("   ")))
        XCTAssertEqual(
            assembler.consume(.partial("new phrase after pause")),
            "Keep this text new phrase after pause"
        )
        XCTAssertEqual(
            assembler.consume(.partial("new phrase after pause continues")),
            "Keep this text new phrase after pause continues"
        )
    }

    func testLiveAssemblerDoesNotDeleteOnTemporaryPartialContraction() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(assembler.consume(.partial("A complete provisional phrase")), "A complete provisional phrase")
        XCTAssertNil(assembler.consume(.partial("A complete")))
        XCTAssertEqual(assembler.text, "A complete provisional phrase")
        XCTAssertEqual(
            assembler.consume(.final("A complete corrected phrase")),
            "A complete corrected phrase"
        )
    }

    func testLiveAssemblerMergesOverlappingRestartWithoutRepeatingBoundaryWords() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(assembler.consume(.partial("one two three")), "one two three")
        XCTAssertEqual(assembler.consume(.partial("three four five")), "one two three four five")
    }

    func testLiveAssemblerAcceptsCumulativeResultsAfterACommittedSegment() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(assembler.consume(.final("First sentence.")), "First sentence.")
        XCTAssertEqual(
            assembler.consume(.partial("First sentence. Second sentence")),
            "First sentence. Second sentence"
        )
    }

    func testLiveAssemblerUsesDisjointFinalAsAuthoritativeCorrection() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(assembler.consume(.partial("beach")), "beach")
        XCTAssertEqual(assembler.consume(.final("peach")), "peach")
        XCTAssertEqual(assembler.text, "peach")
    }

    func testLiveAssemblerReplacesAssembledPartialsWithFullSessionFinal() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(assembler.consume(.partial("First phrase")), "First phrase")
        XCTAssertEqual(
            assembler.consume(.partial("Second phrase after pause")),
            "First phrase Second phrase after pause"
        )
        XCTAssertEqual(
            assembler.consume(.final("First phrase. Second phrase after pause.")),
            "First phrase. Second phrase after pause."
        )
    }

    func testLiveAssemblerRecognizesPunctuatedParakeetFinalAfterAProvisionalRestart() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(
            assembler.consume(.partial("And so my fellow Americans ask not")),
            "And so my fellow Americans ask not"
        )
        XCTAssertEqual(
            assembler.consume(.partial("what your country can do for you")),
            "And so my fellow Americans ask not what your country can do for you"
        )
        XCTAssertEqual(
            assembler.consume(
                .final(
                    "And so, my fellow Americans, ask not what your country can do for you."
                )),
            "And so, my fellow Americans, ask not what your country can do for you."
        )
    }

    func testLiveAssemblerDoesNotEraseTailWhenCumulativePartialContractsToCommittedPrefix() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(assembler.consume(.final("First sentence.")), "First sentence.")
        XCTAssertEqual(
            assembler.consume(.partial("First sentence. Second sentence")),
            "First sentence. Second sentence"
        )
        XCTAssertNil(assembler.consume(.partial("First sentence.")))
        XCTAssertEqual(assembler.text, "First sentence. Second sentence")
    }

    func testLiveModeReplacesProvisionalSourceWithTranslatedFinalOutput() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.partial("prueba"), .final("prueba automática")]
        let liveInjector = FakeLiveTextInjector()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(isHistoryEnabled: { true }),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            liveTextInjector: liveInjector,
            textTranslator: FakeTextTranslator(output: "automatic test"),
            translationTarget: { .englishUS },
            deliveryMode: { .live }
        )

        controller.start()
        await yieldUntil { controller.state == .inserted }

        XCTAssertEqual(liveInjector.updates, ["prueba", "prueba automática"])
        XCTAssertEqual(liveInjector.finishedTexts, ["automatic test"])
    }

    func testCancellingLiveModeRemovesItsProvisionalText() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let liveInjector = FakeLiveTextInjector()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            liveTextInjector: liveInjector,
            deliveryMode: { .live }
        )

        controller.start()
        await waitUntil { controller.state == .listening }
        XCTAssertTrue(controller.isLiveSession)
        engine.emit(.partial("temporary words"))
        await waitUntil { controller.transcript == "temporary words" }
        controller.cancel()

        XCTAssertEqual(liveInjector.cancelCount, 1)
        XCTAssertFalse(controller.isLiveSession)
    }

    func testLiveModeDoesNotStartWithoutAnEditableTarget() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let liveInjector = FakeLiveTextInjector(beginResult: false)
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            liveTextInjector: liveInjector,
            deliveryMode: { .live }
        )

        controller.start()
        await Task.yield()

        guard case .notice(let message) = controller.state else {
            return XCTFail("Expected a notice when Live has no editable target")
        }
        XCTAssertTrue(message.contains("NUVI-O03"))
        XCTAssertEqual(liveInjector.beginCount, 1)
        XCTAssertEqual(audio.permissionRequestCount, 0)
        XCTAssertEqual(audio.startCount, 0)
        XCTAssertTrue(engine.preparedLocales.isEmpty)
        XCTAssertFalse(controller.isLiveSession)
    }

    func testEveryFailedLiveStartIsAnnounced() {
        let controller = DictationController(
            audio: FakeAudioCapture(),
            engine: FakeEngine(),
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            liveTextInjector: FakeLiveTextInjector(beginResult: false),
            deliveryMode: { .live }
        )
        var notices = 0
        // The same filter the app uses to show the pill.
        let observer = controller.$state.removeDuplicates().sink {
            if case .notice = $0 { notices += 1 }
        }
        controller.start()
        controller.start()
        XCTAssertEqual(notices, 2)
        observer.cancel()
    }

    func testLiveTargetLossStopsInsteadOfFallingBackToAnotherField() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.partial("Hello"), .final("Hello world")]
        let standardInjector = FakeTextInjector()
        let liveInjector = FakeLiveTextInjector(updateResult: false)
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: standardInjector,
            liveTextInjector: liveInjector,
            deliveryMode: { .live }
        )

        controller.start()
        await yieldUntil {
            if case .error(let message) = controller.state {
                return message.contains("NUVI-O03")
            }
            return false
        }

        XCTAssertEqual(liveInjector.cancelCount, 1)
        XCTAssertTrue(standardInjector.insertedTexts.isEmpty)
        XCTAssertTrue(liveInjector.finishedTexts.isEmpty)
        XCTAssertFalse(controller.isLiveSession)
    }

    func testLiveModeRetriesAccessibilityWakeBeforeStartingCapture() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.partial("Hola"), .final("Hola mundo")]
        let liveInjector = FakeLiveTextInjector(
            beginResult: false,
            canRetryTargetResolution: true,
            retryBeginResult: true
        )
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            liveTextInjector: liveInjector,
            deliveryMode: { .live }
        )

        controller.start(isPushToTalk: true)
        await yieldUntil { controller.state == .inserted }

        XCTAssertEqual(liveInjector.beginCount, 1)
        XCTAssertEqual(liveInjector.retryBeginCount, 1)
        XCTAssertEqual(audio.startCount, 1)
        XCTAssertEqual(liveInjector.finishedTexts, ["Hola mundo"])
    }

    func testLiveModeAbortsWithoutCaptureWhenAccessibilityRetryFails() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let liveInjector = FakeLiveTextInjector(
            beginResult: false,
            canRetryTargetResolution: true,
            retryBeginResult: false
        )
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            liveTextInjector: liveInjector,
            deliveryMode: { .live }
        )

        controller.start(isPushToTalk: true)
        await waitUntil {
            if case .notice(let message) = controller.state {
                return message.contains("NUVI-O03")
            }
            return false
        }

        XCTAssertEqual(liveInjector.retryBeginCount, 1)
        XCTAssertEqual(audio.permissionRequestCount, 0)
        XCTAssertEqual(audio.startCount, 0)
        XCTAssertFalse(controller.isLiveSession)
    }

    func testPushToTalkDoesNotAutoStopOnSilenceEvenWhenSilenceDetectionIsEnabled() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = []
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            silenceDetectionEnabled: { true },
            silenceDurationThreshold: { 0.05 }
        )
        defer { controller.cancel() }

        controller.start(isPushToTalk: true)
        await yieldUntil { controller.state == .listening }

        audio.onLevel?(0.25)
        await Task.yield()
        audio.onLevel?(0.01)
        try? await Task.sleep(nanoseconds: 150_000_000)

        XCTAssertEqual(audio.stopCount, 0, "Silence auto-stop must never cut an active Push-to-Talk hold")
        XCTAssertEqual(controller.state, .listening)
    }

    func testLiveAssemblerMergesRollingWindowOverlapAcrossClippedTailWord() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(
            assembler.consume(.partial("one two three four fiv")),
            "one two three four fiv"
        )
        XCTAssertEqual(
            assembler.consume(.partial("three four five six")),
            "one two three four five six"
        )
    }

    func testLiveAssemblerTreatsEarlyPunctuationPolishAsRevisionNotDuplicate() {
        var assembler = LiveTranscriptAssembler(scope: .session)

        XCTAssertEqual(
            assembler.consume(.partial("uno dos tres cuatro")),
            "uno dos tres cuatro"
        )
        XCTAssertEqual(
            assembler.consume(.partial("Uno, dos, tres. cuatro")),
            "Uno, dos, tres. cuatro"
        )
    }

    func testInsertRecentInsertsDirectlyWithoutLeavingClipboardDirtyOrDuplicatingHistory() async {
        let history = HistoryStore(isHistoryEnabled: { true })
        history.add("saved sentence")
        let injector = FakeTextInjector(result: .inserted)
        let scheduler = ManualCompletionFeedbackScheduler()
        var fallbackCopies: [String] = []
        let controller = DictationController(
            audio: FakeAudioCapture(),
            engine: FakeEngine(),
            history: history,
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: injector,
            copyToClipboard: { text in
                fallbackCopies.append(text)
                return true
            },
            engineConfigurationID: nil,
            completionScheduler: scheduler
        )

        await controller.insertRecent("saved sentence")

        XCTAssertEqual(injector.insertedTexts, ["saved sentence"])
        XCTAssertEqual(injector.restoreClipboardFlags, [true])
        XCTAssertTrue(fallbackCopies.isEmpty)
        XCTAssertEqual(history.entries.count, 1, "Re-inserting a recent item must not duplicate history")
        XCTAssertEqual(controller.state, .inserted)
        scheduler.firePending()
        XCTAssertEqual(controller.state, .idle)
    }

    func testInsertRecentCopiesToClipboardWhenNoTextFieldIsSelected() async {
        let injector = FakeTextInjector(result: .clipboardOnly("No field"))
        let scheduler = ManualCompletionFeedbackScheduler()
        var fallbackCopies: [String] = []
        let controller = DictationController(
            audio: FakeAudioCapture(),
            engine: FakeEngine(),
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: injector,
            copyToClipboard: { text in
                fallbackCopies.append(text)
                return true
            },
            engineConfigurationID: nil,
            completionScheduler: scheduler
        )

        await controller.insertRecent("no target text")

        XCTAssertEqual(injector.insertedTexts, ["no target text"])
        XCTAssertEqual(controller.state, .copied)
        scheduler.firePending()
        XCTAssertEqual(controller.state, .idle)

        // If direct insertion returns a manual fallback (e.g. events could not be sent),
        // it still copies cleanly to the clipboard instead of dropping the text.
        let fallbackInjector = FakeTextInjector(result: .manualFallback(.eventsNotSent))
        let fallbackController = DictationController(
            audio: FakeAudioCapture(),
            engine: FakeEngine(),
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: fallbackInjector,
            copyToClipboard: { text in
                fallbackCopies.append(text)
                return true
            },
            engineConfigurationID: nil,
            completionScheduler: scheduler
        )

        await fallbackController.insertRecent("fallback text")

        XCTAssertEqual(fallbackCopies, ["fallback text"])
        XCTAssertEqual(fallbackController.state, .copied)
    }

    func testStartingNewDictationCancelsOldCompletionFeedback() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.final("completed text")]
        let scheduler = ManualCompletionFeedbackScheduler()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(isHistoryEnabled: { true }),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: nil,
            completionScheduler: scheduler
        )

        controller.start()
        await yieldUntil { controller.state == .inserted }

        engine.events = []
        controller.start()
        await yieldUntil { controller.state == .listening }
        scheduler.fireAllIncludingCancelled()

        XCTAssertTrue(scheduler.allScheduledWorkWasCancelled)
        XCTAssertEqual(controller.state, .listening)
        controller.cancel()
    }

    func testStaleCompletionCallbackCannotHideNewNoticeOrError() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = [.final("completed text")]
        let scheduler = ManualCompletionFeedbackScheduler()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(isHistoryEnabled: { true }),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: nil,
            completionScheduler: scheduler
        )

        controller.start()
        await yieldUntil { controller.state == .inserted }

        engine.events = [.final("")]
        controller.start()
        await yieldUntil { controller.state == .notice(NuviError.noSpeechDetected.display) }
        scheduler.fireAllIncludingCancelled()
        XCTAssertEqual(controller.state, .notice(NuviError.noSpeechDetected.display))

        audio.startError = AudioCaptureError.microphoneInUse
        controller.start()
        await yieldUntil { controller.state == .error(NuviError.micInUse.display) }
        scheduler.fireAllIncludingCancelled()
        XCTAssertEqual(controller.state, .error(NuviError.micInUse.display))
    }

    func testSilenceDetectionAutoStopsSessionAfterSpeechFollowedBySilence() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        engine.events = []
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            silenceDetectionEnabled: { true },
            silenceDurationThreshold: { 0.1 }
        )

        controller.start()
        await yieldUntil { controller.state == .listening }

        // Speech starts
        audio.onLevel?(0.25)
        await Task.yield()

        // Silence follows
        audio.onLevel?(0.01)

        // Wait for auto-stop to trigger performStop()
        await waitUntil { audio.stopCount == 1 && controller.state == .transcribing }

        XCTAssertEqual(audio.stopCount, 1)
        XCTAssertEqual(controller.state, .transcribing)

        // Deliver final text from engine to finish
        engine.emit(.final("dictated text"))
        engine.finish()

        await waitUntil { controller.state == .inserted }
        XCTAssertEqual(controller.state, .inserted)
    }

    func testEmptyOrUnchangedPartialsDoNotArmOrResetSilenceAutoStop() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            silenceDetectionEnabled: { true },
            silenceDurationThreshold: { 0.1 }
        )
        defer { controller.cancel() }

        controller.start()
        await yieldUntil { controller.state == .listening }

        // Empty partial during initial silence must NOT mark the user as having spoken.
        engine.emit(.partial("   "))
        for _ in 0..<20 { await Task.yield() }
        audio.onLevel?(0.01)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(
            hasArmedSilenceTimer(controller),
            "Whitespace/empty partial must not falsely arm silence auto-stop before speech"
        )

        // Real speech arrives, then silence arms the countdown.
        engine.emit(.partial("hola"))
        await waitUntil { controller.transcript == "hola" }
        audio.onLevel?(0.01)
        await waitUntil { self.hasArmedSilenceTimer(controller) }

        // A duplicate unchanged partial or empty partial while silent must NOT cancel the armed timer.
        engine.emit(.partial("hola"))
        engine.emit(.partial(""))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(
            hasArmedSilenceTimer(controller),
            "Unchanged or empty partials must not cancel an active silence countdown"
        )
    }

    func testPreparationIsVisibleImmediatelyWhilePermissionIsPending() async {
        let audio = FakeAudioCapture()
        audio.holdPermission = true
        let controller = DictationController(
            audio: audio, engine: FakeEngine(), history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: FakeTextInjector()
        )
        controller.start()
        XCTAssertEqual(controller.state, .preparing, "Preparation must be visible before asynchronous work")
        XCTAssertNotEqual(controller.state, .listening, "Pending permission is not recording")
        await waitUntil { audio.permissionRequestCount == 1 }
        controller.cancel()
        XCTAssertEqual(controller.state, .idle)
        audio.releasePermission()
        await yieldUntil { audio.permissionRequestCount == 1 }
        XCTAssertEqual(audio.startCount, 0, "Cancelled preparation must never start capture")
    }

    func testReleaseDuringEnginePreparationPreservesVisiblePreparationAndFinalizesOnce() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let gate = PreparationGate()
        engine.preparationGate = gate
        let injector = FakeTextInjector()
        let controller = DictationController(
            audio: audio, engine: engine, history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector
        )
        defer { gate.open(); controller.cancel() }
        controller.start()
        await fulfillment(of: [gate.entered], timeout: 3)
        XCTAssertEqual(controller.state, .preparing, "Blocked engine preparation must remain visible")
        XCTAssertNotEqual(controller.state, .listening)
        XCTAssertEqual(audio.startCount, 0)
        controller.stop()
        gate.open()
        await waitUntil { audio.stopCount == 1 && controller.state == .transcribing }
        engine.emit(.final("released during preparation"))
        engine.finish()
        await waitUntil { controller.state == .inserted }
        XCTAssertEqual(injector.insertedTexts, ["released during preparation"])
        XCTAssertEqual(audio.stopCount, 1)
    }

    func testSlowNativeStartAllowsCancelAndQueuesReplacementAfterTeardown() async {
        let audio = FakeAudioCapture()
        let gate = NativeControlGate()
        audio.startGate = gate
        let controller = DictationController(
            audio: audio, engine: FakeEngine(), history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: FakeTextInjector()
        )
        defer { gate.open(); controller.cancel() }
        controller.start()
        await fulfillment(of: [gate.entered], timeout: 3)
        XCTAssertEqual(controller.state, .preparing, "Native startup must retain visible preparation")
        XCTAssertFalse(gate.ranOnMain, "Native start must leave the main actor responsive")
        XCTAssertFalse(gate.timedOut, "The user action must run before native startup returns")
        controller.cancel()
        controller.start()
        XCTAssertEqual(audio.startCount, 1, "Replacement must wait for old native teardown")
        XCTAssertEqual(controller.state, .preparing, "Replacement must not inherit cancelled startup")
        XCTAssertEqual(controller.level, 0)
        XCTAssertEqual(controller.spectrum, .zero)
        var listeningStartCounts: [Int] = []
        let states = controller.$state.sink { state in
            if state == .listening { listeningStartCounts.append(audio.startCount) }
        }
        defer { states.cancel() }
        gate.open()
        await waitUntil { audio.startCount == 2 && controller.state == .listening }
        XCTAssertEqual(listeningStartCounts, [2], "Old startup completion must never publish listening")
        XCTAssertEqual(Array(audio.controlEvents.prefix(3)), ["start", "stop", "start"])
    }

    func testReleaseDuringSlowNativeStartupFinalizesOnce() async {
        let audio = FakeAudioCapture()
        let gate = NativeControlGate()
        audio.startGate = gate
        let engine = FakeEngine()
        let injector = FakeTextInjector()
        let controller = DictationController(
            audio: audio, engine: engine, history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector
        )
        defer { gate.open(); controller.cancel() }
        controller.start()
        await fulfillment(of: [gate.entered], timeout: 3)
        XCTAssertFalse(gate.timedOut)
        controller.stop()
        gate.open()
        await waitUntil { audio.stopCount == 1 && controller.state == .transcribing }
        engine.emit(.final("released during startup"))
        engine.finish()
        await waitUntil { controller.state == .inserted }
        XCTAssertEqual(injector.insertedTexts, ["released during startup"])
        XCTAssertEqual(audio.stopCount, 1)
    }

    func testSlowNativeStopAllowsCancelWithoutStartingReplacementEarly() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let controller = DictationController(
            audio: audio, engine: engine, history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: FakeTextInjector()
        )
        controller.start()
        await waitUntil { controller.state == .listening }
        let gate = NativeControlGate()
        audio.stopGate = gate
        defer { gate.open(); controller.cancel() }
        controller.stop()
        await fulfillment(of: [gate.entered], timeout: 3)
        XCTAssertFalse(gate.ranOnMain)
        XCTAssertFalse(gate.timedOut)
        controller.cancel()
        controller.start()
        XCTAssertEqual(audio.startCount, 1)
        gate.open()
        await waitUntil { audio.startCount == 2 && controller.state == .listening }
        XCTAssertEqual(Array(audio.controlEvents.prefix(3)), ["start", "stop", "start"])
    }

    func testOldCaptureFeedbackCannotArmSilenceOrChangeReplacementSpectrum() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let injector = FakeTextInjector()
        let controller = DictationController(
            audio: audio, engine: engine, history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector,
            silenceDetectionEnabled: { true }, silenceDurationThreshold: { 0.1 }
        )
        defer { controller.cancel() }
        controller.start()
        await waitUntil { controller.state == .listening }
        let oldLevel = audio.capturedLevels[0]
        let oldSpectrum = audio.capturedSpectra[0]
        oldLevel?(0.8)
        await waitUntil { controller.level == 0.8 }
        XCTAssertEqual(controller.level, 0.8, "A's speech callback must have been processed")
        oldLevel?(0)
        await waitUntil { self.hasArmedSilenceTimer(controller) }
        XCTAssertEqual(controller.level, 0)
        XCTAssertTrue(hasArmedSilenceTimer(controller), "Observe A's actual timer before cancellation")
        // The timer clamps this fixture's threshold to 0.5s. Only after its
        // handle exists do we establish a deadline beyond its possible firing.
        let pastOldDeadline = ContinuousClock.now.advanced(by: .milliseconds(650))
        controller.cancel()
        controller.start()
        await waitUntil { audio.startCount == 2 && controller.state == .listening }
        XCTAssertFalse(hasArmedSilenceTimer(controller), "B starts without A's timer")
        oldSpectrum?(AudioSpectrum(level: 0.8, bass: 1, mid: 1, treble: 1))
        oldLevel?(0)
        // Cancellation already terminates A's iterator: prove that these
        // attempted late events are dropped, not that its error handler runs.
        switch engine.oldContinuations[0].yield(.final("stale capture text")) {
        case .terminated: break
        default: XCTFail("Canceled capture iterator must reject late events")
        }
        engine.oldContinuations[0].finish(throwing: FakeError.prepareFailed)
        try? await Task.sleep(until: pastOldDeadline, clock: .continuous)
        XCTAssertEqual(controller.state, .listening)
        XCTAssertFalse(hasArmedSilenceTimer(controller))
        XCTAssertEqual(controller.spectrum, .zero)
        XCTAssertEqual(controller.level, 0)
        XCTAssertEqual(controller.transcript, "")
        XCTAssertEqual(audio.stopCount, 1)

        controller.stop()
        await waitUntil { audio.stopCount == 2 && controller.state == .transcribing }
        engine.emit(.final("replacement capture text"))
        engine.finish()
        await waitUntil { controller.state == .inserted }
        XCTAssertEqual(injector.insertedTexts, ["replacement capture text"])
        XCTAssertEqual(audio.stopCount, 2)
    }

    func testCancelledLiveUpdateCannotCancelReplacementSession() async {
        let engine = FakeEngine()
        let live = SuspendedLiveInjector()
        let controller = DictationController(
            audio: FakeAudioCapture(), engine: engine, history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: FakeTextInjector(),
            liveTextInjector: live, deliveryMode: { .live }
        )
        controller.start()
        await waitUntil { controller.state == .listening }
        engine.emit(.partial("old provisional text"))
        await waitUntil { live.waiter != nil }
        controller.cancel()
        controller.start()
        await waitUntil { controller.state == .listening && live.beginCount == 2 }
        live.release()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(controller.state, .listening)
        XCTAssertEqual(live.cancelCount, 1)
        controller.cancel()
    }

    func testCancelledStandardInsertionCannotFinishReplacementSession() async {
        let engine = FakeEngine()
        let injector = SuspendedInsertion()
        let controller = DictationController(
            audio: FakeAudioCapture(), engine: engine, history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector,
            deliveryMode: { .standard }
        )
        controller.start()
        await waitUntil { controller.state == .listening }
        engine.emit(.final("old final"))
        engine.finish()
        await waitUntil { injector.waiter != nil }
        controller.cancel()
        controller.start()
        await waitUntil { controller.state == .listening }
        injector.release()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(controller.state, .listening)
        controller.cancel()
    }

    private func hasArmedSilenceTimer(_ controller: DictationController) -> Bool {
        // Read the existing private handle without adding production test API.
        guard
            let timer = Mirror(reflecting: controller).children.first(where: {
                $0.label == "silenceStopTask"
            })?.value
        else { return false }
        return !Mirror(reflecting: timer).children.isEmpty
    }

    func testCanceledStartupErrorCannotFailReplacementSession() async {
        let audio = FakeAudioCapture()
        let gate = NativeControlGate()
        audio.startGate = gate
        audio.startError = AudioCaptureError.microphoneInUse
        let controller = DictationController(
            audio: audio, engine: FakeEngine(), history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: FakeTextInjector()
        )
        defer { gate.open(); controller.cancel() }
        controller.start()
        await fulfillment(of: [gate.entered], timeout: 3)
        controller.cancel()
        audio.startError = nil
        controller.start()
        gate.open()
        await waitUntil { audio.startCount == 2 && controller.state == .listening }
        XCTAssertEqual(controller.state, .listening)
    }

    func testCanceledTranslationCannotDeliverIntoReplacementSession() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let translator = SuspendedTextTranslator()
        let history = HistoryStore(isHistoryEnabled: { true })
        let injector = FakeTextInjector()
        let controller = DictationController(
            audio: audio, engine: engine, history: history,
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector,
            textTranslator: translator, translationTarget: { .portugueseBrazil }
        )
        defer { translator.resume(); controller.cancel() }
        controller.start()
        await waitUntil { controller.state == .listening }
        engine.emit(.final("old capture"))
        engine.finish()
        await fulfillment(of: [translator.entered], timeout: 1)
        controller.cancel()
        controller.start()
        await waitUntil { audio.startCount == 2 && controller.state == .listening }
        translator.resume()
        await fulfillment(of: [translator.returned], timeout: 1)
        await Task.yield()
        XCTAssertEqual(controller.state, .listening)
        XCTAssertEqual(controller.transcript, "")
        XCTAssertTrue(injector.insertedTexts.isEmpty)
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testRepeatedPTTCyclesPreserveDuckingAndFinalizeOncePerSession() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine()
        let injector = FakeTextInjector()
        var ducking = true
        let controller = DictationController(
            audio: audio, engine: engine, history: HistoryStore(),
            vocabulary: VocabularyStore(), modes: ModesStore(), textInjector: injector,
            duckAudioDuringDictation: { ducking }
        )
        defer { controller.cancel() }
        for index in 0..<3 {
            ducking = index != 1
            controller.start()
            await waitUntil { controller.state == .listening }
            controller.stop()
            await waitUntil { audio.stopCount == index + 1 }
            engine.emit(.final("cycle \(index)"))
            engine.finish()
            await waitUntil { controller.state == .inserted }
        }
        XCTAssertEqual(audio.configurations.map(\.duckOtherAudio), [true, false, true])
        XCTAssertEqual(injector.insertedTexts, ["cycle 0", "cycle 1", "cycle 2"])
        XCTAssertEqual(audio.stopCount, 3)
    }

    func testPreviewCancelDuringNativeStartSharesSerialOwnershipBoundary() async {
        let audio = FakeAudioCapture()
        let gate = NativeControlGate()
        audio.startGate = gate
        let preview = FerrofluidMicProbe(capture: audio)
        defer { gate.open(); preview.stop() }
        preview.start()
        await fulfillment(of: [gate.entered], timeout: 3)
        XCTAssertFalse(gate.ranOnMain)
        XCTAssertFalse(gate.timedOut)
        preview.toggle()
        preview.start()
        XCTAssertEqual(audio.startCount, 1)
        gate.open()
        await waitUntil { audio.startCount == 2 && preview.active }
        audio.capturedSpectra[0]?(AudioSpectrum(level: 1, bass: 1, mid: 1, treble: 1))
        await Task.yield()
        XCTAssertEqual(preview.spectrum, .zero)
        XCTAssertEqual(Array(audio.controlEvents.prefix(3)), ["start", "stop", "start"])
        XCTAssertTrue(audio.configurations.allSatisfy { !$0.duckOtherAudio })
    }

    func testPrewarmPreparesEngineSilentlySoFirstStartDoesNotPrepareAgain() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine(identifier: "parakeet")
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: "parakeet:parakeet-tdt-0.6b-v3"
        )
        defer { controller.cancel() }

        controller.prewarm(locale: SettingsStore.shared.localeIdentifier)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(audio.permissionRequestCount, 0)
        await waitUntil { engine.preparedLocales.count == 1 }
        // Let prewarm task finish recording preparedConfiguration.
        for _ in 0..<20 { await Task.yield() }

        controller.start()
        await waitUntil { controller.state == .listening }

        XCTAssertEqual(
            engine.preparedLocales.count, 1,
            "First PTT after startup pre-warm must reuse the warmed engine")
    }

    func testStartCoalescesWithInFlightPrewarmWithoutDuplicatePrepare() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine(identifier: "parakeet")
        let gate = PreparationGate()
        engine.preparationGate = gate
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: "parakeet:parakeet-tdt-0.6b-v3"
        )
        defer { gate.open(); controller.cancel() }

        controller.prewarm(locale: SettingsStore.shared.localeIdentifier)
        await fulfillment(of: [gate.entered], timeout: 2)
        XCTAssertEqual(controller.state, .idle)

        controller.start()
        await waitUntil { controller.state == .preparing && audio.permissionRequestCount == 1 }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(
            engine.preparedLocales.count, 1,
            "Starting dictation during pre-warm must coalesce onto the in-flight prepare")

        gate.open()
        await waitUntil { controller.state == .listening }
        XCTAssertEqual(engine.preparedLocales.count, 1)
    }

    func testCancelWhileAwaitingPrewarmCancelsSessionWithoutAbortingBackgroundWarmup() async {
        let audio = FakeAudioCapture()
        let engine = FakeEngine(identifier: "parakeet")
        let gate = PreparationGate()
        engine.preparationGate = gate
        let controller = DictationController(
            audio: audio,
            engine: engine,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: "parakeet:parakeet-tdt-0.6b-v3"
        )
        defer { gate.open(); controller.cancel() }

        controller.prewarm(locale: SettingsStore.shared.localeIdentifier)
        await fulfillment(of: [gate.entered], timeout: 2)

        controller.start()
        await waitUntil { controller.state == .preparing && audio.permissionRequestCount == 1 }
        for _ in 0..<20 { await Task.yield() }

        // User aborts PTT while cold warm-up is still halfway done.
        controller.cancel()
        await waitUntil { controller.state == .idle }
        XCTAssertEqual(audio.startCount, 0)

        // Background warm-up still completes cleanly.
        gate.open()
        for _ in 0..<50 { await Task.yield() }

        // Next PTT immediately reuses the warmed engine without preparing again.
        controller.start()
        await waitUntil { controller.state == .listening }
        XCTAssertEqual(engine.preparedLocales.count, 1)
    }

    func testReconfigureCancelsStalePrewarmAndPreparesNewEngine() async {
        let audio = FakeAudioCapture()
        let first = FakeEngine(identifier: "first")
        let second = FakeEngine(identifier: "second")
        let gate = PreparationGate()
        first.preparationGate = gate
        let controller = DictationController(
            audio: audio,
            engine: first,
            history: HistoryStore(),
            vocabulary: VocabularyStore(),
            modes: ModesStore(),
            textInjector: FakeTextInjector(),
            engineConfigurationID: "first:model-a"
        )
        defer { gate.open(); controller.cancel() }

        controller.prewarm(locale: SettingsStore.shared.localeIdentifier)
        await fulfillment(of: [gate.entered], timeout: 2)

        controller.reconfigure(engine: second, configurationID: "second:model-b")
        gate.open()

        controller.start()
        await waitUntil { controller.state == .listening }
        XCTAssertEqual(second.preparedLocales.count, 1)
    }

    private func yieldUntil(_ predicate: @escaping @MainActor () -> Bool) async {
        for _ in 0..<1_000 where !predicate() {
            await Task.yield()
        }
    }

    private func waitUntil(_ predicate: @escaping @MainActor () -> Bool) async {
        for _ in 0..<100 where !predicate() {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private enum FakeError: Error {
    case prepareFailed
}

private final class FakeAudioCapture: AudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    var onLevel: (@Sendable (Float) -> Void)?
    var onSpectrum: (@Sendable (AudioSpectrum) -> Void)?
    var onInterruption: (@Sendable () -> Void)?
    var permission = true
    private var _startError: Error? = nil
    var startError: Error? {
        get { lock.withLock { _startError } }
        set { lock.withLock { _startError = newValue } }
    }
    var holdPermission = false
    private var _permissionRequestCount: Int = 0
    var permissionRequestCount: Int {
        get { lock.withLock { _permissionRequestCount } }
    }
    private var _startGate: NativeControlGate? = nil
    var startGate: NativeControlGate? {
        get { lock.withLock { _startGate } }
        set { lock.withLock { _startGate = newValue } }
    }
    private var _stopGate: NativeControlGate? = nil
    var stopGate: NativeControlGate? {
        get { lock.withLock { _stopGate } }
        set { lock.withLock { _stopGate = newValue } }
    }
    private var _controlEvents: [String] = []
    var controlEvents: [String] {
        get { lock.withLock { _controlEvents } }
    }
    private var _capturedLevels: [(@Sendable (Float) -> Void)?] = []
    var capturedLevels: [(@Sendable (Float) -> Void)?] {
        get { lock.withLock { _capturedLevels } }
    }
    private var _capturedSpectra: [(@Sendable (AudioSpectrum) -> Void)?] = []
    var capturedSpectra: [(@Sendable (AudioSpectrum) -> Void)?] {
        get { lock.withLock { _capturedSpectra } }
    }
    private var _startCount: Int = 0
    var startCount: Int {
        get { lock.withLock { _startCount } }
    }
    private var _configurations: [AudioCaptureConfiguration] = []
    var configurations: [AudioCaptureConfiguration] {
        get { lock.withLock { _configurations } }
    }
    private var continuation: AsyncStream<AVAudioPCMBuffer>.Continuation?
    private var permissionContinuation: CheckedContinuation<Bool, Never>?

    private var _permissionInputs: [AudioInputSelection] = []
    var permissionInputs: [AudioInputSelection] { lock.withLock { _permissionInputs } }

    func requestPermission(for input: AudioInputSelection) async -> Bool {
        lock.withLock { _permissionInputs.append(input) }
        if holdPermission {
            return await withCheckedContinuation { continuation in
                lock.withLock {
                    permissionContinuation = continuation
                    _permissionRequestCount += 1
                }
            }
        }
        lock.withLock { _permissionRequestCount += 1 }
        return permission
    }

    func releasePermission() {
        holdPermission = false
        let pending = lock.withLock {
            let pending = permissionContinuation
            permissionContinuation = nil
            return pending
        }
        pending?.resume(returning: permission)
    }

    func start(configuration: AudioCaptureConfiguration) throws -> AsyncStream<AVAudioPCMBuffer> {
        let (capturedError, gate) = lock.withLock {
            _startCount += 1
            _controlEvents.append("start")
            _configurations.append(configuration)
            _capturedLevels.append(onLevel)
            _capturedSpectra.append(onSpectrum)
            return (_startError, _startGate)
        }
        gate?.block()
        if let capturedError { throw capturedError }
        let pair = AsyncStream<AVAudioPCMBuffer>.makeStream()
        continuation = pair.continuation
        return pair.stream
    }

    private var _stopCount: Int = 0
    var stopCount: Int {
        get { lock.withLock { _stopCount } }
    }

    func stop() {
        let gate = lock.withLock {
            _stopCount += 1
            _controlEvents.append("stop")
            return _stopGate
        }
        gate?.block()
        continuation?.finish()
        continuation = nil
    }
}

private final class FakeEngine: TranscriptionEngine, @unchecked Sendable {
    let identifier: String
    var resultScope = TranscriptionResultScope.segment
    var longestDictation: TimeInterval?
    var prepareError: Error?
    var preparationGate: PreparationGate?
    var events: [TranscriptionEvent] = []
    var preparedLocales: [String] = []
    var reportingPartialsRequests: [Bool] = []
    private(set) var oldContinuations: [AsyncThrowingStream<TranscriptionEvent, Error>.Continuation] = []
    private var continuation: AsyncThrowingStream<TranscriptionEvent, Error>.Continuation?

    init(identifier: String = "fake") {
        self.identifier = identifier
    }

    func prepare(locale: Locale) async throws {
        preparedLocales.append(locale.identifier)
        if let preparationGate { await preparationGate.wait() }
        if let prepareError { throw prepareError }
    }

    func transcribe(_ audio: AsyncStream<AVAudioPCMBuffer>) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        AsyncThrowingStream { continuation in
            self.continuation = continuation
            oldContinuations.append(continuation)
            for event in events {
                continuation.yield(event)
            }
            if !events.isEmpty {
                continuation.finish()
            }
        }
    }

    func transcribe(
        _ audio: AsyncStream<AVAudioPCMBuffer>,
        reportingPartials: Bool
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        reportingPartialsRequests.append(reportingPartials)
        return transcribe(audio)
    }

    func emit(_ event: TranscriptionEvent) {
        continuation?.yield(event)
    }

    func finish() {
        continuation?.finish()
    }
}

@MainActor
private final class FakeTextInjector: TextInserting {
    private(set) var insertedTexts: [String] = []
    private(set) var restoreClipboardFlags: [Bool] = []
    private let result: InjectionResult
    private let isPrivate: Bool

    init(result: InjectionResult = .inserted, isPrivate: Bool = false) {
        self.result = result
        self.isPrivate = isPrivate
    }

    func insert(_ text: String, restoreClipboard: Bool) -> InsertionReport {
        insertedTexts.append(text)
        restoreClipboardFlags.append(restoreClipboard)
        return InsertionReport(result: result, isPrivate: isPrivate)
    }
}

@MainActor
private final class FakeLiveTextInjector: LiveTextInserting {
    private(set) var updates: [String] = []
    private(set) var finishedTexts: [String] = []
    private(set) var cancelCount = 0
    private(set) var beginCount = 0
    private(set) var retryBeginCount = 0
    private let beginResult: Bool
    let canRetryTargetResolution: Bool
    private let retryBeginResult: Bool
    private let updateResult: Bool

    init(
        beginResult: Bool = true,
        canRetryTargetResolution: Bool = false,
        retryBeginResult: Bool = false,
        updateResult: Bool = true
    ) {
        self.beginResult = beginResult
        self.canRetryTargetResolution = canRetryTargetResolution
        self.retryBeginResult = retryBeginResult
        self.updateResult = updateResult
    }

    func begin() -> Bool {
        beginCount += 1
        return beginResult
    }

    func retryBegin() async -> Bool {
        retryBeginCount += 1
        return retryBeginResult
    }

    func update(_ text: String) -> Bool {
        updates.append(text)
        return updateResult
    }

    func finish(_ text: String, restoreClipboard: Bool) -> InjectionResult {
        finishedTexts.append(text)
        return .inserted
    }

    func cancel() {
        cancelCount += 1
    }
}

@MainActor
private final class FakeTextTranslator: TextTranslating {
    struct Request: Equatable {
        let text: String
        let target: TranslationTarget
    }

    private let output: String
    private(set) var requests: [Request] = []

    init(output: String) {
        self.output = output
    }

    func translate(_ text: String, to target: TranslationTarget) async throws -> String {
        requests.append(Request(text: text, target: target))
        return output
    }
}

@MainActor
private final class SuspendedTextTranslator: TextTranslating {
    let entered = XCTestExpectation(description: "translation suspended")
    let returned = XCTestExpectation(description: "translation returned")
    private var continuation: CheckedContinuation<String, Never>?

    func translate(_ text: String, to target: TranslationTarget) async throws -> String {
        let result = await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered.fulfill()
        }
        returned.fulfill()
        return result
    }

    func resume() {
        continuation?.resume(returning: "late translation")
        continuation = nil
    }
}

@MainActor
private final class FailingTextTranslator: TextTranslating {
    private let error: Error

    init(error: Error) {
        self.error = error
    }

    func translate(_ text: String, to target: TranslationTarget) async throws -> String {
        throw error
    }
}

@MainActor
private final class ManualCompletionFeedbackScheduler: CompletionFeedbackScheduling {
    private final class ScheduledWork {
        let action: @MainActor @Sendable () -> Void
        var isCancelled = false

        init(action: @escaping @MainActor @Sendable () -> Void) {
            self.action = action
        }
    }

    private var work: [ScheduledWork] = []
    private(set) var scheduledDelays: [TimeInterval] = []

    var allScheduledWorkWasCancelled: Bool {
        !work.isEmpty && work.allSatisfy(\.isCancelled)
    }

    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) -> AnyCancellable {
        let scheduled = ScheduledWork(action: action)
        scheduledDelays.append(delay)
        work.append(scheduled)
        return AnyCancellable { scheduled.isCancelled = true }
    }

    func firePending() {
        work.filter { !$0.isCancelled }.forEach { $0.action() }
    }

    func fireAllIncludingCancelled() {
        work.forEach { $0.action() }
    }
}

private final class NativeControlGate: @unchecked Sendable {
    let entered = XCTestExpectation(description: "native operation entered")
    private let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var opened = false
    private var onMain = false
    private var timeout = false

    var ranOnMain: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onMain
    }

    var timedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timeout
    }

    func block() {
        lock.lock()
        guard !opened else {
            lock.unlock()
            return
        }
        onMain = Thread.isMainThread
        lock.unlock()
        entered.fulfill()
        let result = release.wait(timeout: .now() + 2)
        lock.lock()
        timeout = result == .timedOut
        opened = true
        lock.unlock()
    }

    func open() {
        lock.lock()
        opened = true
        lock.unlock()
        release.signal()
    }
}

private final class PreparationGate: @unchecked Sendable {
    let entered = XCTestExpectation(description: "engine preparation suspended")
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false

    func wait() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock {
                if opened { return true }
                self.continuation = continuation
                return false
            }
            entered.fulfill()
            if resume { continuation.resume() }
        }
    }

    func open() {
        let pending = lock.withLock {
            opened = true
            let pending = continuation
            continuation = nil
            return pending
        }
        pending?.resume()
    }
}

@MainActor
private final class SuspendedInsertion: TextInserting {
    var waiter: CheckedContinuation<Void, Never>?
    func insert(_ text: String, restoreClipboard: Bool) async -> InsertionReport {
        await withCheckedContinuation { waiter = $0 }
        return InsertionReport(result: .inserted, isPrivate: false)
    }
    func release() { waiter?.resume(); waiter = nil }
}

@MainActor
private final class SuspendedLiveInjector: LiveTextInserting {
    var waiter: CheckedContinuation<Void, Never>?
    var beginCount = 0
    var cancelCount = 0
    func begin() -> Bool { beginCount += 1; return true }
    func update(_ text: String) async -> Bool {
        await withCheckedContinuation { waiter = $0 }
        return false
    }
    func finish(_ text: String, restoreClipboard: Bool) -> InjectionResult { .inserted }
    func cancel() { cancelCount += 1 }
    func release() { waiter?.resume(); waiter = nil }
}
