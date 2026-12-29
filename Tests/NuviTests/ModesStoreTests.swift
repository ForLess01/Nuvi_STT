import XCTest
@testable import Nuvi

@MainActor
final class ModesStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "NuviTests.modes.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func savedModes() throws -> [Mode] {
        try JSONDecoder().decode([Mode].self, from: XCTUnwrap(defaults.data(forKey: "nuvi.modes")))
    }

    // MARK: Starter modes

    func testANewUserFindsSeveralModesAndTheFirstChangesNothing() throws {
        let store = ModesStore(defaults: defaults, language: .english)
        XCTAssertEqual(store.modes.map(\.name), ["Default", "Message", "Search", "List item", "Uppercase"])
        XCTAssertEqual(store.activeModeID, store.modes[0].id)
        let vocabulary = VocabularyStore()
        let heard = "Hola, Ana. Nos vemos a las 5."
        XCTAssertEqual(
            store.modes.map { mode in
                var mode = mode
                mode.useVocabulary = false
                return mode.transform(heard, vocabulary: vocabulary)
            }, [heard, "Hola, Ana. Nos vemos a las 5", "hola, ana. nos vemos a las 5", "- " + heard, "HOLA, ANA. NOS VEMOS A LAS 5."])

        XCTAssertEqual(try savedModes(), store.modes, "Saved at once, so the next launch finds the same ones")
        XCTAssertEqual(ModesStore(defaults: defaults, language: .english).modes, store.modes)
    }

    func testSomebodyWithOnlyTheUntouchedDefaultModeGetsTheOthersOnce() throws {
        let saved = Mode(name: "Default")
        defaults.set(try JSONEncoder().encode([saved]), forKey: "nuvi.modes")
        defaults.set(saved.id.uuidString, forKey: "nuvi.activeMode")

        let store = ModesStore(defaults: defaults, language: .spanish)
        XCTAssertEqual(store.modes.map(\.name), ["Predeterminado", "Mensaje", "Búsqueda", "Elemento de lista", "Mayúsculas"])
        XCTAssertEqual(store.modes[0].id, saved.id)
        XCTAssertEqual(store.activeModeID, saved.id)

        for mode in store.modes.dropFirst() { store.delete(mode) }
        store.flushPendingSave()
        XCTAssertEqual(ModesStore(defaults: defaults, language: .spanish).modes.map(\.id), [saved.id], "Deleted modes do not come back")
    }

    func testModesOfTheUserStayAsTheyAre() throws {
        let cases = [
            [Mode(name: "Default", prefix: "> ")], [Mode(name: "Mine")],
            [Mode(name: "Default", useVocabulary: false)], [Mode(name: "Default"), Mode(name: "Work")]
        ]
        for modes in cases {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(try JSONEncoder().encode(modes), forKey: "nuvi.modes")
            XCTAssertEqual(ModesStore(defaults: defaults, language: .spanish).modes, modes)
        }
    }

    func testModesThatCannotBeReadAreNotReplaced() {
        let saved = Data("[{\"from\": \"a newer version\"}]".utf8)
        defaults.set(saved, forKey: "nuvi.modes")
        XCTAssertEqual(ModesStore(defaults: defaults, language: .english).modes.map(\.name), ["Default"])
        XCTAssertEqual(defaults.data(forKey: "nuvi.modes"), saved)
    }

    func testModesSavedByAnOlderVersionStillLoad() throws {
        let id = UUID()
        let old = #"[{"name":"Work","formatting":"lowercase","id":"\#(id)","useVocabulary":true,"prefix":"","suffix":"!"}]"#
        defaults.set(Data(old.utf8), forKey: "nuvi.modes")
        let mode = try XCTUnwrap(ModesStore(defaults: defaults, language: .english).modes.first)
        XCTAssertEqual(mode, Mode(id: id, name: "Work", formatting: .lowercase, suffix: "!"))
        XCTAssertFalse(mode.dropsFinalPeriod)
    }

    func testOnlyOneFinalPeriodIsDropped() {
        let mode = Mode(suffix: " ✓", useVocabulary: false, dropsFinalPeriod: true)
        let vocabulary = VocabularyStore()
        let expected = ["Sí.": "Sí ✓", "¿Sí?": "¿Sí? ✓", "Bueno...": "Bueno... ✓", "Uno. Dos.": "Uno. Dos ✓", ".": ". ✓"]
        for (text, result) in expected { XCTAssertEqual(mode.transform(text, vocabulary: vocabulary), result) }
    }

    // MARK: What a mode does, in words

    func testSummarySaysWhatTheModeDoes() {
        func summary(_ mode: Mode, _ language: AppLanguage = .english) -> String { mode.summary(in: language) }
        XCTAssertEqual(summary(Mode()), "As you say it")
        XCTAssertEqual(summary(Mode(), .spanish), "Tal como lo dices")
        XCTAssertEqual(summary(Mode(dropsFinalPeriod: true), .spanish), "Sin punto final")
        XCTAssertEqual(summary(Mode(formatting: .lowercase, dropsFinalPeriod: true), .spanish), "minúsculas, sin punto final")
        XCTAssertEqual(
            summary(Mode(formatting: .uppercase, prefix: "- ", suffix: "\n", useVocabulary: false)),
            "UPPERCASE, starts with “-”, ends with a new line, no vocabulary")
    }

    // MARK: Store

    func testQuittingRightAfterAnEditKeepsIt() {
        let store = ModesStore(defaults: defaults)
        store.modes = [Mode(name: "last edit")]
        store.flushPendingSave()
        XCTAssertEqual(ModesStore(defaults: defaults).modes.map(\.name), ["last edit"])
    }

    func testEffectiveModeUsesBoundModeBeforeActiveMode() {
        let store = ModesStore(defaults: defaults)
        let active = Mode(name: "Default")
        let bound = Mode(name: "Terminal", autoActivateBundleID: "com.apple.Terminal")
        store.modes = [active, bound]
        store.activeModeID = active.id

        XCTAssertEqual(store.effectiveMode(frontmostBundleID: "com.apple.Terminal"), bound)
        XCTAssertEqual(store.effectiveMode(frontmostBundleID: "com.apple.TextEdit"), active)
    }
}
