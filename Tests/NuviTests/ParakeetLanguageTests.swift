import FluidAudio
import XCTest
@testable import Nuvi

final class ParakeetLanguageTests: XCTestCase {
    /// A hint other than English makes the decoder replace English words, and people mix them in.
    func testTheLanguageOnlySetsTheAlphabet() {
        for id in ["es-419", "en-US", "pt-BR", "fr-FR", "de-DE", "it-IT"] {
            XCTAssertEqual(ParakeetEngine.alphabet(for: Locale(identifier: id)), .english, id)
        }
        XCTAssertEqual(ParakeetEngine.alphabet(for: Locale(identifier: "ru-RU")), .russian)
        XCTAssertNil(ParakeetEngine.alphabet(for: Locale(identifier: "ja-JP")))
    }
}
