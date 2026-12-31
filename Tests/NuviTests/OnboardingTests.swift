import XCTest
@testable import Nuvi

@MainActor
final class OnboardingTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var settings: SettingsStore!
    private var shortcuts: ShortcutsStore!

    override func setUp() async throws {
        suiteName = "NuviTests.Onboarding.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        settings = SettingsStore(defaults: defaults)
        shortcuts = ShortcutsStore(defaults: defaults)
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    func testFreshInstallShowsOnboardingOnceUntilCompleted() {
        XCTAssertTrue(settings.shouldShowOnboardingOnLaunch)
        settings.hasCompletedOnboarding = true
        XCTAssertFalse(settings.shouldShowOnboardingOnLaunch)
    }

    func testExistingInstallSkipsAutomaticOnboardingOnUpgrade() {
        settings.enginePreference = .parakeet
        XCTAssertFalse(settings.shouldShowOnboardingOnLaunch)
        XCTAssertTrue(settings.hasCompletedOnboarding)
    }

    func testOnboardingStepsAdvanceBackAndComplete() {
        var finished = false
        let model = OnboardingModel(
            settings: settings,
            shortcuts: shortcuts,
            checkMic: { true },
            checkAccessibility: { false },
            requestMic: { $0(true) },
            requestAccessibility: {}
        )
        model.onFinish = { finished = true }

        XCTAssertEqual(model.step, .permissions)
        XCTAssertTrue(model.micAuthorized)
        XCTAssertFalse(model.accessibilityTrusted)

        model.advance()
        XCTAssertEqual(model.step, .model)

        model.advance()
        XCTAssertEqual(model.step, .ready)

        model.goBack()
        XCTAssertEqual(model.step, .model)

        model.advance()
        model.advance()
        XCTAssertTrue(finished)
        XCTAssertTrue(settings.hasCompletedOnboarding)
    }

    func testEnableFnPushToTalkConfiguresShortcutsStore() {
        let model = OnboardingModel(
            settings: settings,
            shortcuts: shortcuts,
            checkMic: { true },
            checkAccessibility: { true },
            requestMic: { $0(true) },
            requestAccessibility: {}
        )
        XCTAssertFalse(model.isFnPushToTalkEnabled)
        XCTAssertTrue(model.enableFnPushToTalk())
        XCTAssertTrue(model.isFnPushToTalkEnabled)
        XCTAssertEqual(shortcuts.pushToTalk, KeyCombo(modifierOnly: .function))
    }
}
