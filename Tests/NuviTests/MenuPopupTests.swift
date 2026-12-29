import AppKit
import SwiftUI
import XCTest
@testable import Nuvi

@MainActor
final class MenuPopupTests: XCTestCase {
    private var suiteName = ""
    private var settings: SettingsStore!
    private var copied: [String] = []
    private var confirmsLive = true
    private var confirmations = 0

    override func setUp() async throws {
        suiteName = "NuviTests.MenuPopup.\(UUID().uuidString)"
        settings = SettingsStore(defaults: UserDefaults(suiteName: suiteName)!)
        copied = []
        confirmsLive = true
        confirmations = 0
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    func testToggleClosesThePopupBeforeDictationStarts() {
        let model = makeModel()
        var events: [String] = []
        model.onClose = { events.append("close") }
        model.onToggleDictation = { events.append("toggle") }

        model.toggleDictation()

        XCTAssertEqual(events, ["close", "toggle"])
    }

    func testOpeningSettingsClosesThePopupFirst() {
        let model = makeModel()
        var events: [String] = []
        model.onClose = { events.append("close") }
        model.onOpenSettings = { events.append("settings") }

        model.openSettings()

        XCTAssertEqual(events, ["close", "settings"])
    }

    func testNewModeOpensItsSettingsSection() {
        let model = makeModel()
        var events: [String] = []
        model.onClose = { events.append("close") }
        model.onOpenSettings = { events.append("settings") }
        model.onOpenModes = { events.append("modes") }

        model.openModes()

        XCTAssertEqual(events, ["close", "modes"])
    }

    func testPickingAModeInThePopupActivatesIt() {
        let model = makeModel()
        XCTAssertGreaterThan(model.modes.modes.count, 1, "There is something to choose from")
        for mode in model.modes.modes.reversed() {
            model.select(mode)
            XCTAssertEqual(model.modes.activeMode, mode)
        }
    }

    func testOnlyRunningStatesCountAsAnActiveSession() {
        for state in [DictationState.preparing, .listening, .transcribing] {
            XCTAssertTrue(MenuPopupModel.isSessionActive(state), "\(state)")
        }
        for state in [DictationState.idle, .inserted, .copied, .notice("n"), .error("e")] {
            XCTAssertFalse(MenuPopupModel.isSessionActive(state), "\(state)")
        }
    }

    func testLiveIsStoredOnlyAfterConfirmation() {
        let model = makeModel()
        var closes = 0
        model.onClose = { closes += 1 }

        confirmsLive = false
        model.deliveryMode = .live
        XCTAssertEqual(settings.dictationDeliveryMode, .standard)
        XCTAssertEqual(confirmations, 1)
        XCTAssertEqual(closes, 1, "The confirmation alert must not open under the popup")

        confirmsLive = true
        model.deliveryMode = .live
        XCTAssertEqual(settings.dictationDeliveryMode, .live)

        model.deliveryMode = .standard
        XCTAssertEqual(settings.dictationDeliveryMode, .standard)
        XCTAssertEqual(confirmations, 2, "Going back to Standard needs no confirmation")
    }

    func testTheLiveSwitchChoosesTheDeliveryMode() {
        settings.hasAcknowledgedLiveMode = true
        let model = makeModel()
        XCTAssertFalse(model.isLive)
        model.isLive = true
        XCTAssertEqual(settings.dictationDeliveryMode, .live)
        model.isLive = false
        XCTAssertEqual(settings.dictationDeliveryMode, .standard)
    }

    func testAcknowledgedLiveKeepsThePopupOpen() {
        settings.hasAcknowledgedLiveMode = true
        let model = makeModel()
        var closes = 0
        model.onClose = { closes += 1 }

        model.deliveryMode = .live

        XCTAssertEqual(settings.dictationDeliveryMode, .live)
        XCTAssertEqual(closes, 0)
    }

    func testQuickSettingsWriteThroughToTheStore() {
        let model = makeModel()

        model.translationTarget = .englishUK
        model.ducksAudio = false
        model.audioInput = .device(uid: "usb-mic")
        XCTAssertEqual(model.listeningTimer, .elapsed)
        model.listeningTimer = .fiveMinutes
        model.showsPill = false
        model.showsMenuBarStatus = false
        model.pillPosition = .bottomCenter

        XCTAssertEqual(settings.translationTarget, .englishUK)
        XCTAssertFalse(settings.duckAudioDuringDictation)
        XCTAssertEqual(settings.audioInput, .device(uid: "usb-mic"))
        XCTAssertEqual(settings.listeningTimer, .fiveMinutes)
        XCTAssertFalse(settings.showPill)
        XCTAssertFalse(settings.showMenuBarStatus)
        XCTAssertEqual(settings.pillPosition, .bottomCenter)
    }

    func testChangesFromTheSettingsWindowRefreshThePopup() {
        let model = makeModel()
        var refreshes = 0
        let subscription = model.objectWillChange.sink { refreshes += 1 }
        defer { subscription.cancel() }

        settings.showPill = false
        settings.translationTarget = .englishUS
        settings.pillPosition = .bottomRight

        XCTAssertEqual(refreshes, 3)
    }

    func testRecentTranscriptionsCopyFullTextAndFollowThePrivacySetting() throws {
        let fullText = String(repeating: "Complete transcription line ", count: 6) + "tail"
        let history = HistoryStore(isHistoryEnabled: { true })
        history.add(fullText)
        let model = makeModel(history: history)

        guard case .entries(let items) = model.recentTranscriptions else {
            return XCTFail("Expected a recent transcription")
        }
        let item = try XCTUnwrap(items.first)
        XCTAssertTrue(item.title.hasSuffix("…"))
        XCTAssertTrue(model.copy(item))
        XCTAssertEqual(copied, [history.entries[0].text])

        settings.saveHistory = false
        XCTAssertEqual(model.recentTranscriptions, .disabled)
    }

    func testSelectingARecentTranscriptionClosesThePopupBeforeDeliveringFullText() throws {
        let fullText = String(repeating: "Saved recent dictation ", count: 5) + "end"
        let history = HistoryStore(isHistoryEnabled: { true })
        history.add(fullText)
        let model = makeModel(history: history)
        var events: [String] = []
        var delivered: [String] = []
        model.onClose = { events.append("close") }
        model.onSelectRecent = { text in
            events.append("deliver")
            delivered.append(text)
        }

        guard case .entries(let items) = model.recentTranscriptions else {
            return XCTFail("Expected a recent transcription")
        }
        model.selectRecent(try XCTUnwrap(items.first))

        XCTAssertEqual(events, ["close", "deliver"])
        XCTAssertEqual(delivered, [history.entries[0].text])
    }

    func testToggleLabelFollowsTheStateInBothLanguages() {
        let english = StatusMenuCopy(language: .english)
        let spanish = StatusMenuCopy(language: .spanish)

        XCTAssertEqual(english.toggleLabel(for: .idle), "Start Dictation")
        XCTAssertEqual(english.toggleLabel(for: .error("x")), "Start Dictation")
        XCTAssertEqual(english.toggleLabel(for: .preparing), "Stop Dictation")
        XCTAssertEqual(english.toggleLabel(for: .transcribing), "Transcribing…")
        XCTAssertEqual(spanish.toggleLabel(for: .idle), "Iniciar dictado")
        XCTAssertEqual(spanish.toggleLabel(for: .listening), "Detener dictado")
        XCTAssertEqual(spanish.noRecentTranscriptions, "No hay transcripciones recientes")
    }

    func testPositionPickerOffersEveryPresetOnce() {
        let steps = PillPositionPicker.steps
        let offered = steps.flatMap { y in steps.compactMap { x in PillPositionPicker.preset(x: x, y: y) } }

        XCTAssertEqual(offered.count, PillPosition.allPresets.count)
        XCTAssertEqual(Set(offered), Set(PillPosition.allPresets))
    }

    func testPopupHangsBelowTheIconAndStaysOnScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1_440, height: 870)
        let size = NSSize(width: 320, height: 400)

        let middle = MenuPopupController.frame(
            for: size, below: NSRect(x: 700, y: 876, width: 24, height: 24), in: screen
        )
        XCTAssertEqual(middle, NSRect(x: 700, y: 470, width: 320, height: 400))

        let right = MenuPopupController.frame(
            for: size, below: NSRect(x: 1_400, y: 876, width: 24, height: 24), in: screen
        )
        XCTAssertEqual(right.maxX, 1_432)

        let secondary = MenuPopupController.frame(
            for: size, below: NSRect(x: -1_439, y: 876, width: 24, height: 24),
            in: screen.offsetBy(dx: -1_440, dy: 0)
        )
        XCTAssertEqual(secondary.minX, -1_432)
    }

    func testPopupNeverActivatesNuviAndHostsItsViewInAContainer() {
        let controller = MenuPopupController(model: makeModel())

        XCTAssertTrue(controller.panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(controller.panel.canBecomeMain)
        XCTAssertFalse(controller.panel.contentView is NSHostingView<MenuPopupView>)
        controller.panel.allowsKey = false
        XCTAssertFalse(controller.panel.canBecomeKey)
    }

    private func makeModel(history: HistoryStore? = nil) -> MenuPopupModel {
        MenuPopupModel(
            settings: settings,
            history: history ?? HistoryStore(isHistoryEnabled: { true }),
            modes: ModesStore(defaults: UserDefaults(suiteName: suiteName)!),
            shortcuts: ShortcutsStore(defaults: UserDefaults(suiteName: suiteName)!),
            confirmLive: { [unowned self] in
                confirmations += 1
                return confirmsLive
            },
            copyText: { [unowned self] text in
                copied.append(text)
                return true
            }
        )
    }
}
