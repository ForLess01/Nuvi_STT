import XCTest
@testable import Nuvi

final class PillViewTests: XCTestCase {
    func testPreparationOverridesStaleTranscriptAndDoesNotClaimLiveRecording() {
        XCTAssertEqual(
            PillDisplayText.resolve(
                state: .preparing, transcript: "stale preview", stateLabel: "Preparing…", isLiveSession: true
            ), "Preparing…"
        )
    }

    func testInsertedStateAlwaysOverridesAStaleTranscript() {
        XCTAssertEqual(
            PillDisplayText.resolve(
                state: .inserted,
                transcript: "This text must never appear beside the check",
                stateLabel: "Inserted"
            ),
            "Inserted"
        )
    }

    func testCopiedStateAlwaysOverridesAStaleTranscript() {
        XCTAssertEqual(
            PillDisplayText.resolve(
                state: .copied,
                transcript: "This text must never appear beside the check",
                stateLabel: "Copied"
            ),
            "Copied"
        )
    }

    func testActiveTranscriptionStillShowsItsPreview() {
        XCTAssertEqual(
            PillDisplayText.resolve(
                state: .listening,
                transcript: "Live preview",
                stateLabel: "Listening…"
            ),
            "Live preview"
        )
    }

    func testLiveListeningAlwaysShowsLiveInsteadOfTranscript() {
        XCTAssertEqual(
            PillDisplayText.resolve(
                state: .listening,
                transcript: "This partial must stay out of the pill",
                stateLabel: "Listening…",
                isLiveSession: true
            ),
            "LIVE"
        )
    }

    func testLiveTranscribingAlwaysShowsLiveInsteadOfTranscript() {
        XCTAssertEqual(
            PillDisplayText.resolve(
                state: .transcribing,
                transcript: "This final must stay out of the pill",
                stateLabel: "Transcribing…",
                isLiveSession: true
            ),
            "LIVE"
        )
    }

    func testStateLabelsAreLocalizedInEnglishAndSpanish() {
        XCTAssertEqual(PillDisplayText.stateLabel(for: .listening, language: .english), "Listening…")
        XCTAssertEqual(PillDisplayText.stateLabel(for: .listening, language: .spanish), "Escuchando…")
        XCTAssertEqual(PillDisplayText.stateLabel(for: .transcribing, language: .english), "Transcribing…")
        XCTAssertEqual(PillDisplayText.stateLabel(for: .transcribing, language: .spanish), "Transcribiendo…")
        XCTAssertEqual(PillDisplayText.stateLabel(for: .preparing, language: .spanish), "Preparando…")
        XCTAssertEqual(PillDisplayText.stateLabel(for: .inserted, language: .spanish), "Insertado")
        XCTAssertEqual(PillDisplayText.stateLabel(for: .copied, language: .spanish), "Copiado")
    }

    /// Otherwise someone could speak to a pill that is not using the microphone.
    func testListeningToAnOutputNamesIt() {
        func label(_ state: DictationState, _ language: AppLanguage) -> String {
            PillDisplayText.stateLabel(for: state, systemAudioName: "MacBook Pro Speakers", language: language)
        }
        XCTAssertEqual(label(.listening, .english), "Listening to MacBook Pro Speakers…")
        XCTAssertEqual(label(.listening, .spanish), "Escuchando MacBook Pro Speakers…")
        XCTAssertEqual(label(.transcribing, .english), "Transcribing…")
    }
}
