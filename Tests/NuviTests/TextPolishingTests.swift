import AVFoundation
import XCTest
@testable import Nuvi

@MainActor
final class TextPolishingTests: XCTestCase {
    func testStripFillerWordsRemovesHesitationsWithoutBreakingRealWords() {
        XCTAssertEqual(
            Mode.stripFillerWords("Eh, este, quiero decir um hola mmm mundo."),
            "Quiero decir hola mundo."
        )
        XCTAssertEqual(
            Mode.stripFillerWords("Este archivo tiene o sea, un detalle."),
            "Este archivo tiene un detalle."
        )
        XCTAssertEqual(
            Mode.stripFillerWords("Um, you know, let's ship it uh today."),
            "Let's ship it today."
        )
    }

    func testLegacyModeJSONDecodesWithSmartPolishDefaultsOff() throws {
        let legacy = """
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "Chat",
              "formatting": "none",
              "prefix": "",
              "suffix": "",
              "useVocabulary": true
            }
            """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(Mode.self, from: legacy)
        XCTAssertFalse(decoded.dropsFinalPeriod)
        XCTAssertFalse(decoded.removesFillerWords)
        XCTAssertEqual(decoded.aiPrompt, "")
    }

    func testModeSummaryReflectsFillerRemovalAndOnDeviceAI() {
        let mode = Mode(
            name: "Email",
            removesFillerWords: true,
            aiPrompt: "Rewrite concisely"
        )
        XCTAssertTrue(mode.summary(in: .english).localizedCaseInsensitiveContains("no fillers"))
        XCTAssertTrue(mode.summary(in: .english).contains("on-device AI"))
        XCTAssertTrue(mode.summary(in: .spanish).localizedCaseInsensitiveContains("sin muletillas"))
        XCTAssertTrue(mode.summary(in: .spanish).contains("IA local"))
    }

    func testDictationControllerInvokesPolisherOnlyWhenModeHasAIPrompt() async {
        let suite = "NuviTests.Polish.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let modes = ModesStore(defaults: defaults, language: .english)
        modes.add(Mode(name: "Email", removesFillerWords: true, aiPrompt: "Make it formal"))

        let polisher = SpyTextPolisher(output: "Dear team, let's meet tomorrow.")
        let injector = SpySimpleInjector()
        let engine = SingleFinalEngine(text: "Eh, let's meet um tomorrow.")
        let controller = DictationController(
            audio: QuickFakeAudio(),
            engine: engine,
            history: HistoryStore(isHistoryEnabled: { false }),
            vocabulary: VocabularyStore(),
            modes: modes,
            textInjector: injector,
            textPolisher: polisher
        )

        controller.start()
        let deadline = Date().addingTimeInterval(2)
        while controller.state != .inserted && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(polisher.requests.count, 1)
        XCTAssertEqual(polisher.requests.first?.text, "Let's meet tomorrow.")
        XCTAssertEqual(polisher.requests.first?.instruction, "Make it formal")
        XCTAssertEqual(injector.texts, ["Dear team, let's meet tomorrow."])
    }
}

private final class SpyTextPolisher: TextPolishing, @unchecked Sendable {
    struct Request: Equatable {
        let text: String
        let instruction: String
    }

    private let output: String
    private(set) var requests: [Request] = []

    init(output: String) { self.output = output }

    func polish(_ text: String, instruction: String) async -> String {
        requests.append(Request(text: text, instruction: instruction))
        return output
    }
}

private final class SpySimpleInjector: TextInserting, @unchecked Sendable {
    @MainActor private(set) var texts: [String] = []

    @MainActor
    func insert(_ text: String, restoreClipboard: Bool) async -> InsertionReport {
        texts.append(text)
        return InsertionReport(result: .inserted, isPrivate: false)
    }
}

private final class SingleFinalEngine: TranscriptionEngine, @unchecked Sendable {
    let identifier = "spy"
    let resultScope = TranscriptionResultScope.session
    let text: String
    init(text: String) { self.text = text }
    func prepare(locale: Locale) async throws {}
    func transcribe(_ audio: AsyncStream<AVAudioPCMBuffer>) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.final(text))
            continuation.finish()
        }
    }
}

private final class QuickFakeAudio: AudioCapturing, @unchecked Sendable {
    var onLevel: (@Sendable (Float) -> Void)?
    func requestPermission(for input: AudioInputSelection) async -> Bool { true }
    func start(configuration: AudioCaptureConfiguration) throws -> AsyncStream<AVAudioPCMBuffer> {
        AsyncStream { $0.finish() }
    }
    func stop() {}
}
