import AppKit
import CoreGraphics
import os

/// Creates and identifies keyboard events synthesized by Nuvi.
///
/// Using `.privateState` prevents physically held Push-to-Talk modifiers
/// (`Fn`, `⌘`, `⌥`, `⌃`, `⇧`) from leaking into synthetic backspaces, paste
/// shortcuts, or Unicode typing. Tagging events with `eventSourceUserData`
/// (plus a short-lived fallback window) prevents `ModifierHotkey` from
/// mistaking Nuvi's own live text updates for a user keypress that should end
/// Push-to-Talk.
enum SyntheticKeyboardEvent {
    static let userDataTag: Int64 = 0x4E55_5649 // 'NUVI'

    private struct PostedKey {
        let keyCode: UInt16
        let expiresAt: ContinuousClock.Instant
    }

    private struct State {
        var keys: [PostedKey] = []
        var postingUntil: ContinuousClock.Instant?
    }

    private static let clock = ContinuousClock()
    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let fallbackLifetime: Duration = .milliseconds(150)

    /// True while a Nuvi synthetic keystroke was just posted, so the modifier
    /// watchdog never misreads a transient combined-session flag flicker as a
    /// physical Push-to-Talk release.
    static var isRecentlyPosting: Bool {
        let now = clock.now
        return state.withLock { current in
            guard let deadline = current.postingUntil else { return false }
            if deadline <= now {
                current.postingUntil = nil
                return false
            }
            return true
        }
    }

    static func makeSource() -> CGEventSource? {
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0
        return source
    }

    static func tag(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: userDataTag)
    }

    static func notePosted(keyCode: UInt16) {
        let now = clock.now
        let expiresAt = now.advanced(by: fallbackLifetime)
        state.withLock { current in
            current.keys.removeAll { $0.expiresAt <= now }
            current.keys.append(PostedKey(keyCode: keyCode, expiresAt: expiresAt))
            current.postingUntil = expiresAt
        }
    }

    static func isSynthetic(_ event: NSEvent) -> Bool {
        if let cgEvent = event.cgEvent,
            cgEvent.getIntegerValueField(.eventSourceUserData) == userDataTag
        {
            return true
        }
        guard event.type == .keyDown else { return false }
        let keyCode = event.keyCode
        let now = clock.now
        return state.withLock { current in
            current.keys.removeAll { $0.expiresAt <= now }
            guard let index = current.keys.firstIndex(where: { $0.keyCode == keyCode }) else {
                return false
            }
            current.keys.remove(at: index)
            return true
        }
    }

    static func resetPostedTrackingForTesting() {
        state.withLock { current in
            current.keys.removeAll()
            current.postingUntil = nil
        }
    }
}
