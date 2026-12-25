import XCTest
@testable import Nuvi

@MainActor
final class ModesStoreTests: XCTestCase {
    func testQuittingRightAfterAnEditKeepsIt() {
        let store = ModesStore(), before = store.modes
        defer { store.modes = before; store.flushPendingSave() }
        store.modes = [Mode(name: "last edit")]
        store.flushPendingSave()
        XCTAssertEqual(ModesStore().modes.map(\.name), ["last edit"])
    }

    func testEffectiveModeUsesBoundModeBeforeActiveMode() {
        let store = ModesStore()
        let active = Mode(name: "Default")
        let bound = Mode(name: "Terminal", autoActivateBundleID: "com.apple.Terminal")
        store.modes = [active, bound]
        store.activeModeID = active.id

        XCTAssertEqual(store.effectiveMode(frontmostBundleID: "com.apple.Terminal"), bound)
        XCTAssertEqual(store.effectiveMode(frontmostBundleID: "com.apple.TextEdit"), active)
    }
}
