import XCTest
@testable import Nuvi

@MainActor
final class AppEnvironmentTests: XCTestCase {
    func testPillPresentationBeginsOnlyAfterCaptureIsAdmitted() {
        XCTAssertFalse(AppEnvironment.shouldShowPill(for: .preparing))
        XCTAssertTrue(AppEnvironment.shouldShowPill(for: .listening))
        XCTAssertTrue(AppEnvironment.shouldShowPill(for: .transcribing))
        XCTAssertFalse(AppEnvironment.shouldShowPill(for: .idle))
        XCTAssertTrue(AppEnvironment.shouldEnableCancelHotkey(for: .preparing))
        XCTAssertFalse(AppEnvironment.shouldEnableCancelHotkey(for: .idle))
    }
    func testOlderIdenticalNoticeCannotHideNewNotice() {
        var callbacks: [@MainActor () -> Void] = []
        let lifetime = TransientNoticeLifetime(scheduler: { _, action in callbacks.append(action) })
        var hides = 0
        lifetime.schedule(after: 2, isCurrent: { true }, hide: { hides += 1 })
        lifetime.invalidate()
        lifetime.schedule(after: 2, isCurrent: { true }, hide: { hides += 1 })
        callbacks[0]()
        XCTAssertEqual(hides, 0)
        callbacks[1]()
        XCTAssertEqual(hides, 1)
    }

    func testTranslationHostControllerTracksConfigurationIndependentlyOfPill() async throws {
        let coordinator = TranslationCoordinator(scheduleTimeout: { _, _ in {} })
        let host = TranslationHostController(translation: coordinator)
        defer { host.shutdown() }

        XCTAssertFalse(host.isHosting)

        let request = Task { try await coordinator.translate("Esta oración está escrita en español.", to: .englishUS) }
        for _ in 0..<200 where !host.isHosting { await Task.yield() }
        XCTAssertTrue(host.isHosting, "Dedicated translation host must activate even when pill is never shown")

        await coordinator.perform(prepare: {}, translate: { _ in "Done" }, cancel: {})
        let output = try await request.value
        XCTAssertEqual(output, "Done")
        for _ in 0..<200 where host.isHosting { await Task.yield() }
        XCTAssertFalse(host.isHosting, "Dedicated translation host must order out once translation finishes")
    }
}
