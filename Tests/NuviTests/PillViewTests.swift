import AppKit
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
            XCTAssertEqual(
                PillDisplayText.stateLabel(
                    for: .listening, playbackName: "Spotify", showsAppIcon: true, language: language
                ), text, "The icon follows")
        }
    }

    /// The pill gives messages two lines of 300 pt. The code comes last, so it has to fit too.
    func testEveryFixedMessageFitsThePillInBothLanguages() {
        let settings = SettingsStore.shared
        let previous = settings.interfaceLanguage
        defer { settings.interfaceLanguage = previous }
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let failures: [InsertionFailure] = [
            .fieldNotRecognized, .eventsNotSent, .targetChanged, .notConfirmed, .accessibilityMissing
        ]
        let detail = "The operation couldn’t be completed. (com.apple.CoreML error 0.)"
        var english: [String] = []
        for language in [AppLanguage.english, .spanish] {
            settings.interfaceLanguage = language.rawValue
            let errors =
                failures.map(NuviError.insertion) + [
                    .micPermissionDenied, .micInUse, .noAudioReceived, .systemAudioSilent,
                    .assetUnavailable, .noSpeechDetected, .captureInterrupted, .speechPermissionDenied,
                    .micUnavailable(detail), .nativeDuckingUnavailable(detail), .engineUnavailable(detail),
                    .engineFailed(detail), .modelNotLoaded(detail), .translationFailed(detail)
                ]
            XCTAssertFalse(errors.contains { $0.display.contains(detail) }, "Technical reasons go to the log")
            XCTAssertEqual(Set(errors.map(\.code)).count, errors.count, "One code per cause")
            for text in errors.map(\.display) {
                let height = (text as NSString).boundingRect(
                    with: NSSize(width: 296, height: 1000), options: .usesLineFragmentOrigin,
                    attributes: [.font: font]
                ).height
                XCTAssertLessThanOrEqual(height, 2 * (font.ascender - font.descender + font.leading) + 2, text)
            }
            if language == .english {
                english = errors.map(\.message)
            } else {
                XCTAssertTrue(Set(english).isDisjoint(with: errors.map(\.message)), "Untranslated message")
            }
        }
    }
}
