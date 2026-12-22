import XCTest
@testable import Nuvi

final class PillViewTests: XCTestCase {
    func testThePillShowsTheStateAndLiveOnlyWhileItListens() {
        for state in [DictationState.listening, .transcribing] {
            XCTAssertEqual(PillDisplayText.resolve(state: state, stateLabel: "state"), "state")
            XCTAssertEqual(PillDisplayText.resolve(state: state, stateLabel: "state", isLiveSession: true), "LIVE")
        }
        for state in [DictationState.preparing, .inserted, .copied] {
            XCTAssertEqual(PillDisplayText.resolve(state: state, stateLabel: "state", isLiveSession: true), "state")
        }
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
    func testListeningToAnAppNamesIt() {
        func label(_ state: DictationState, _ language: AppLanguage) -> String {
            PillDisplayText.stateLabel(for: state, playbackName: "Spotify", language: language)
        }
        XCTAssertEqual(label(.listening, .english), "Listening to Spotify…")
        XCTAssertEqual(label(.listening, .spanish), "Escuchando Spotify…")
        XCTAssertEqual(label(.transcribing, .english), "Transcribing…")
        for (language, text) in [(AppLanguage.english, "Listening to"), (.spanish, "Escuchando")] {
            XCTAssertEqual(PillDisplayText.stateLabel(
                for: .listening, playbackName: "Spotify", showsAppIcon: true, language: language
            ), text, "The icon follows")
        }
    }
}
