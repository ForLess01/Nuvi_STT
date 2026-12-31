import XCTest
@testable import Nuvi

@MainActor
final class VocabularyStoreTests: XCTestCase {
    func testApplyReplacesUnicodeWholeWords() {
        let store = VocabularyStore()
        store.rules = [VocabularyRule(from: "año", to: "year")]

        XCTAssertEqual(store.apply(to: "este año termina"), "este year termina")
        XCTAssertEqual(store.apply(to: "este AÑO termina"), "este year termina")
        XCTAssertEqual(store.apply(to: "caño no cambia"), "caño no cambia")
    }

    func testQuittingRightAfterAnEditKeepsIt() {
        let store = VocabularyStore(), before = store.rules
        defer { store.rules = before; store.flushPendingSave() }
        store.rules = [VocabularyRule(from: "last", to: "edit")]
        store.flushPendingSave()
        XCTAssertEqual(VocabularyStore().rules.map(\.to), ["edit"])
    }

    func testApplyEscapesReplacementTemplate() {
        let store = VocabularyStore()
        store.rules = [VocabularyRule(from: "precio", to: "$10")]

        XCTAssertEqual(store.apply(to: "precio final"), "$10 final")
    }

    func testVoiceSnippetsExpandStandaloneWithoutTrailingPeriodAndInlineInSentences() {
        let suite = "NuviTests.Vocab.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = VocabularyStore(defaults: defaults)
        store.rules = [
            VocabularyRule(from: "mi correo", to: "dev@nuvi.app", isSnippet: true),
            VocabularyRule(from: "mi correo personal", to: "personal@nuvi.app", isSnippet: true),
            VocabularyRule(from: "mi firma", to: "Saludos,\nEquipo Nuvi", isSnippet: true)
        ]

        XCTAssertEqual(store.apply(to: "Mi correo."), "dev@nuvi.app")
        XCTAssertEqual(store.apply(to: "Mi correo personal."), "personal@nuvi.app")
        XCTAssertEqual(store.apply(to: "Envíalo a mi correo por favor."), "Envíalo a dev@nuvi.app por favor.")
        XCTAssertEqual(store.apply(to: "Mi firma."), "Saludos,\nEquipo Nuvi")
    }

    func testLegacyVocabularyRuleJSONDecodesAsNonSnippet() throws {
        let data = """
            {"id":"11111111-1111-1111-1111-111111111111","from":"nubi","to":"Nuvi"}
            """.data(using: .utf8)!
        let rule = try JSONDecoder().decode(VocabularyRule.self, from: data)
        XCTAssertFalse(rule.isSnippet)
        XCTAssertEqual(rule.from, "nubi")
        XCTAssertEqual(rule.to, "Nuvi")
    }
}
