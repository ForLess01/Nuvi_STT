import XCTest
import AppKit
@testable import Nuvi

@MainActor
final class ModifierHotkeyTests: XCTestCase {
    private func waitUntil(
        timeout: TimeInterval = 1.0,
        _ predicate: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testModifierHotkeyLifecycle() async {
        var pressed = false
        var released = false

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.02,
            watchdogInterval: 0.02,
            currentModifierFlags: { [] },
            onPress: { pressed = true },
            onRelease: { released = true }
        )

        hotkey.register()
        hotkey.unregister()

        XCTAssertFalse(pressed)
        XCTAssertFalse(released)
    }

    func testSystemDefinedCancelsPendingActivation() async {
        var pressed = false
        var released = false
        let currentFlags: NSEvent.ModifierFlags = [.function]

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.08,
            watchdogInterval: 0.05,
            currentModifierFlags: { currentFlags },
            onPress: { pressed = true },
            onRelease: { released = true }
        )
        hotkey.register()
        defer { hotkey.unregister() }

        // Modifier pressed
        hotkey.handleFlagsChanged(.function)
        // Media key / system-defined event fires while Fn held before activation delay
        hotkey.handleKeyDownOrSystemDefined()

        try? await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertFalse(pressed, "Pending activation should have been cancelled by systemDefined event")
        XCTAssertFalse(released)
        XCTAssertFalse(hotkey.isActive)
    }

    func testSystemDefinedReleasesActivePTT() async {
        var pressed = false
        var released = false
        let currentFlags: NSEvent.ModifierFlags = [.function]

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.03,
            watchdogInterval: 0.05,
            currentModifierFlags: { currentFlags },
            onPress: { pressed = true },
            onRelease: { released = true }
        )
        hotkey.register()
        defer { hotkey.unregister() }

        hotkey.handleFlagsChanged(.function)
        await waitUntil(timeout: 1.0) { pressed }
        XCTAssertTrue(pressed)
        XCTAssertFalse(released)
        XCTAssertTrue(hotkey.isActive)

        // While PTT is actively down, media key / system-defined event fires
        hotkey.handleKeyDownOrSystemDefined()
        await waitUntil(timeout: 1.0) { released }

        XCTAssertTrue(released, "Active PTT should be released when systemDefined event fires")
        XCTAssertFalse(hotkey.isActive)
    }

    /// macOS reports mouse buttons and media keys with the same event type.
    func testOnlyMediaKeysEndPushToTalkNotMouseClicks() async throws {
        for (subtype, ends) in [(Int16(7), false), (8, true)] {
            var pressed = false, released = false
            var handlers: [(NSEvent.EventTypeMask, (NSEvent) -> Void)] = []
            let hotkey = ModifierHotkey(
                mask: .function, activationDelay: 0.01, currentModifierFlags: { [.function] },
                installGlobal: { mask, handler in
                    handlers.append((mask, handler)); return 1
                },
                installLocal: { _, _ in 1 }, removeMonitor: { _ in },
                onPress: { pressed = true }, onRelease: { released = true }
            )
            hotkey.register()
            hotkey.handleFlagsChanged(.function)
            await waitUntil(timeout: 1) { pressed }
            let event = try XCTUnwrap(
                NSEvent.otherEvent(
                    with: .systemDefined, location: .zero, modifierFlags: .function, timestamp: 0,
                    windowNumber: 0, context: nil, subtype: subtype, data1: 0, data2: 0
                ))
            handlers.filter { $0.0 == .systemDefined }.forEach { $0.1(event) }
            XCTAssertEqual(released, ends, "subtype \(subtype)")
            hotkey.unregister()
        }
    }

    /// ⌘-click is a shortcut of its own. `fn` and a click into the field is how a dictation starts.
    func testAClickCancelsAPendingActivationExceptWithFn() async throws {
        for (mask, starts) in [(NSEvent.ModifierFlags.command, false), (.function, true)] {
            var pressed = false
            var handlers: [(NSEvent.EventTypeMask, (NSEvent) -> Void)] = []
            let hotkey = ModifierHotkey(
                mask: mask, activationDelay: 0.03, currentModifierFlags: { mask },
                installGlobal: { mask, handler in
                    handlers.append((mask, handler)); return 1
                },
                installLocal: { _, _ in 1 }, removeMonitor: { _ in }, onPress: { pressed = true }
            )
            hotkey.register()
            hotkey.handleFlagsChanged(mask)
            let click = try XCTUnwrap(
                NSEvent.otherEvent(
                    with: .systemDefined, location: .zero, modifierFlags: mask, timestamp: 0,
                    windowNumber: 0, context: nil, subtype: 7, data1: 0, data2: 0
                ))
            handlers.filter { $0.0 == .systemDefined }.forEach { $0.1(click) }
            try await Task.sleep(nanoseconds: 100_000_000)
            XCTAssertEqual(pressed, starts)
            hotkey.unregister()
        }
    }

    func testKeyDownCancelsPendingActivation() async {
        var pressed = false
        var released = false
        let currentFlags: NSEvent.ModifierFlags = [.function]

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.08,
            watchdogInterval: 0.05,
            currentModifierFlags: { currentFlags },
            onPress: { pressed = true },
            onRelease: { released = true }
        )
        hotkey.register()
        defer { hotkey.unregister() }

        hotkey.handleFlagsChanged(.function)
        // Key pressed before activation delay
        hotkey.handleKeyDownOrSystemDefined()

        try? await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertFalse(pressed, "Pending activation should have been cancelled by keyDown event")
        XCTAssertFalse(released)
        XCTAssertFalse(hotkey.isActive)
    }

    func testKeyDownReleasesActivePTT() async {
        var pressed = false
        var released = false
        let currentFlags: NSEvent.ModifierFlags = [.function]

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.03,
            watchdogInterval: 0.05,
            currentModifierFlags: { currentFlags },
            onPress: { pressed = true },
            onRelease: { released = true }
        )
        hotkey.register()
        defer { hotkey.unregister() }

        hotkey.handleFlagsChanged(.function)
        await waitUntil(timeout: 1.0) { pressed }
        XCTAssertTrue(pressed)
        XCTAssertFalse(released)
        XCTAssertTrue(hotkey.isActive)

        // While PTT is actively down, pressing any key should release it
        hotkey.handleKeyDownOrSystemDefined()
        await waitUntil(timeout: 1.0) { released }

        XCTAssertTrue(released, "Active PTT should be released when keyDown event fires")
        XCTAssertFalse(hotkey.isActive)
    }

    func testWatchdogReleasesWhenModifierFlagDropped() async {
        var pressed = false
        var released = false
        var currentFlags: NSEvent.ModifierFlags = [.function]

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.03,
            watchdogInterval: 0.02,
            currentModifierFlags: { currentFlags },
            onPress: { pressed = true },
            onRelease: { released = true }
        )
        hotkey.register()
        defer { hotkey.unregister() }

        hotkey.handleFlagsChanged(.function)
        await waitUntil(timeout: 1.0) { pressed }
        XCTAssertTrue(pressed)

        // Drop modifier flag without explicit event - watchdog must release
        currentFlags = []
        await waitUntil(timeout: 1.0) { released }
        XCTAssertTrue(released)
        XCTAssertFalse(hotkey.isActive)
    }

    func testDefaultActivationDelayIsSnappierForStandaloneFn() {
        XCTAssertEqual(ModifierHotkey.defaultActivationDelay(for: .function), 0.12, accuracy: 0.0001)
        XCTAssertEqual(ModifierHotkey.defaultActivationDelay(for: .command), 0.24, accuracy: 0.0001)
        XCTAssertEqual(ModifierHotkey.defaultActivationDelay(for: .option), 0.24, accuracy: 0.0001)
        XCTAssertEqual(ModifierHotkey.defaultActivationDelay(for: [.function, .command]), 0.24, accuracy: 0.0001)

        let fnHotkey = ModifierHotkey(mask: .function, onPress: {})
        XCTAssertEqual(fnHotkey.configuredActivationDelay, 0.12, accuracy: 0.0001)

        let cmdHotkey = ModifierHotkey(mask: .command, onPress: {})
        XCTAssertEqual(cmdHotkey.configuredActivationDelay, 0.24, accuracy: 0.0001)
    }

    func testSyntheticKeyDownFromNuviDoesNotCancelOrReleasePushToTalk() async throws {
        SyntheticKeyboardEvent.resetPostedTrackingForTesting()
        var pressed = false
        var released = false
        let currentFlags: NSEvent.ModifierFlags = [.function]

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.03,
            watchdogInterval: 0.05,
            currentModifierFlags: { currentFlags },
            onPress: { pressed = true },
            onRelease: { released = true }
        )
        hotkey.register()
        defer { hotkey.unregister() }

        let syntheticCG = try XCTUnwrap(
            CGEvent(
                keyboardEventSource: SyntheticKeyboardEvent.makeSource(),
                virtualKey: 9, // V
                keyDown: true
            ))
        syntheticCG.flags = .maskCommand
        SyntheticKeyboardEvent.tag(syntheticCG)
        let syntheticEvent = try XCTUnwrap(NSEvent(cgEvent: syntheticCG))

        hotkey.handleFlagsChanged(.function)
        // A synthetic keyDown while pending must not cancel PTT activation.
        hotkey.handleKeyDown(syntheticEvent)
        await waitUntil(timeout: 1.0) { pressed }
        XCTAssertTrue(pressed)
        XCTAssertFalse(released)
        XCTAssertTrue(hotkey.isActive)

        // A synthetic keyDown while active (e.g. Live Cmd+V or backspace) must not stop PTT.
        hotkey.handleKeyDown(syntheticEvent)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(released)
        XCTAssertTrue(hotkey.isActive)

        // A real user keyDown (untagged) still releases active PTT.
        let realCG = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
        let realEvent = try XCTUnwrap(NSEvent(cgEvent: realCG))
        hotkey.handleKeyDown(realEvent)
        await waitUntil(timeout: 1.0) { released }
        XCTAssertTrue(released)
        XCTAssertFalse(hotkey.isActive)
    }

    func testFallbackPostedKeyWindowIgnoresMatchingSyntheticKeyDownOnce() async throws {
        SyntheticKeyboardEvent.resetPostedTrackingForTesting()
        var pressed = false
        var released = false

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.02,
            watchdogInterval: 0.05,
            currentModifierFlags: { [.function] },
            onPress: { pressed = true },
            onRelease: { released = true }
        )
        hotkey.register()
        defer { hotkey.unregister() }

        hotkey.handleFlagsChanged(.function)
        await waitUntil(timeout: 1.0) { pressed }

        SyntheticKeyboardEvent.notePosted(keyCode: 51) // Delete
        let untaggedDelete = try XCTUnwrap(
            NSEvent(cgEvent: try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true)))
        )
        hotkey.handleKeyDown(untaggedDelete)
        XCTAssertFalse(released, "Matching recently posted synthetic keyCode must be ignored")
        XCTAssertTrue(hotkey.isActive)

        // A second untagged keyDown is no longer matched and releases PTT.
        hotkey.handleKeyDown(untaggedDelete)
        XCTAssertTrue(released)
        XCTAssertFalse(hotkey.isActive)
    }

    func testWatchdogIgnoresTransientModifierFlickerDuringSyntheticPosting() async {
        SyntheticKeyboardEvent.resetPostedTrackingForTesting()
        var pressed = false
        var released = false
        var currentFlags: NSEvent.ModifierFlags = [.function]

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.02,
            watchdogInterval: 0.02,
            currentModifierFlags: { currentFlags },
            onPress: { pressed = true },
            onRelease: { released = true }
        )
        hotkey.register()
        defer {
            hotkey.unregister()
            SyntheticKeyboardEvent.resetPostedTrackingForTesting()
        }

        hotkey.handleFlagsChanged(.function)
        await waitUntil(timeout: 1.0) { pressed }

        // Simulate a brief combined-session flag flicker during synthetic Cmd+V.
        SyntheticKeyboardEvent.notePosted(keyCode: 9)
        currentFlags = [.command]
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(released, "Watchdog must ignore modifier flicker while synthetic events are posting")

        // Restore physical Fn before the synthetic window expires: PTT stays active.
        currentFlags = [.function]
        try? await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertFalse(released)
        XCTAssertTrue(hotkey.isActive)
    }

    func testFlagsChangedDuringSyntheticPostingIgnoresTransientMismatchWhilePhysicalKeyHeld() async {
        SyntheticKeyboardEvent.resetPostedTrackingForTesting()
        var pressed = false
        var released = false
        var physicalFlags: NSEvent.ModifierFlags = [.function]

        let hotkey = ModifierHotkey(
            mask: .function,
            activationDelay: 0.02,
            watchdogInterval: 0.05,
            currentModifierFlags: { physicalFlags },
            onPress: { pressed = true },
            onRelease: { released = true }
        )
        hotkey.register()
        defer {
            hotkey.unregister()
            SyntheticKeyboardEvent.resetPostedTrackingForTesting()
        }

        hotkey.handleFlagsChanged(.function)
        await waitUntil(timeout: 1.0) { pressed }

        // WindowServer emits a bogus flagsChanged(.command) during synthetic Cmd+V,
        // while the physical Fn key is still held.
        SyntheticKeyboardEvent.notePosted(keyCode: 9)
        hotkey.handleFlagsChanged(.command)
        XCTAssertFalse(released, "Synthetic flagsChanged must not release PTT while physical Fn is held")
        XCTAssertTrue(hotkey.isActive)

        // When the user physically releases Fn even during the synthetic window, PTT stops immediately.
        physicalFlags = []
        hotkey.handleFlagsChanged([])
        XCTAssertTrue(released, "Physical Fn release must still stop PTT immediately")
        XCTAssertFalse(hotkey.isActive)
    }
}
