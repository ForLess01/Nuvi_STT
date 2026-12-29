import AppKit
import Carbon.HIToolbox

/// A modifier-only global hotkey (e.g. hold ⌘ to talk), detected via
/// flagsChanged. Carbon's RegisterEventHotKey can't express modifier-only
/// combos, so we watch the modifier flags directly. Requires Accessibility.
///
/// Crucially, it does NOT fire on ⌘C / ⌘V / ⌘Tab etc.: the modifier must be
/// held ALONE (no other key) for a short delay before push-to-talk activates.
/// Pressing any other key while the modifier is down cancels activation.
public final class ModifierHotkey {
    public typealias MonitorInstaller = (NSEvent.EventTypeMask, @escaping (NSEvent) -> Void) -> Any?
    private let installGlobal: MonitorInstaller
    private let installLocal: MonitorInstaller
    private let removeMonitor: (Any) -> Void
    private let mask: NSEvent.ModifierFlags
    private let onPress: () -> Void
    private let onRelease: (() -> Void)?
    private let currentModifierFlags: () -> NSEvent.ModifierFlags
    private let watchdogInterval: TimeInterval

    /// NX_SUBTYPE_AUX_CONTROL_BUTTONS: volume, brightness, playback.
    private static let mediaKeySubtype: Int16 = 8

    private var monitors: [Any] = []
    private var pending: DispatchWorkItem?
    private var isDown = false
    private var watchdogTimer: DispatchSourceTimer?

    /// Default hold delay before a modifier-only shortcut activates.
    ///
    /// Standalone `Fn` is rarely combined with fast typing chords compared to
    /// `⌘`/`⌥`/`⌃`/`⇧`, so a 120 ms hold feels near-instant for Push-to-Talk
    /// while still giving `Fn` + media/arrow keys time to cancel via `keyDown`
    /// or `systemDefined`. Other modifiers retain a 240 ms guard for chords
    /// like `⌘C`/`⌘V`.
    public static func defaultActivationDelay(for mask: NSEvent.ModifierFlags) -> TimeInterval {
        let relevant = mask.intersection(KeyCombo.relevantMask)
        return relevant == .function ? 0.12 : 0.24
    }

    /// How long the modifier must be held alone before PTT starts. Long enough
    /// to let real shortcuts (⌘ + key) cancel it, short enough to feel instant.
    private let activationDelay: TimeInterval

    internal var configuredActivationDelay: TimeInterval { activationDelay }

    public init(
        mask: NSEvent.ModifierFlags,
        activationDelay: TimeInterval? = nil,
        watchdogInterval: TimeInterval = 0.04,
        currentModifierFlags: @escaping () -> NSEvent.ModifierFlags = {
            ModifierHotkey.physicalModifierFlags()
        },
        installGlobal: @escaping MonitorInstaller = { mask, handler in
            NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler)
        },
        installLocal: @escaping MonitorInstaller = { mask, handler in
            NSEvent.addLocalMonitorForEvents(matching: mask) { event in
                handler(event); return event
            }
        },
        removeMonitor: @escaping (Any) -> Void = { NSEvent.removeMonitor($0) },
        onPress: @escaping () -> Void,
        onRelease: (() -> Void)? = nil
    ) {
        self.installGlobal = installGlobal
        self.installLocal = installLocal
        self.removeMonitor = removeMonitor
        let relevantMask = mask.intersection(KeyCombo.relevantMask)
        self.mask = relevantMask
        self.activationDelay = activationDelay ?? Self.defaultActivationDelay(for: relevantMask)
        self.watchdogInterval = watchdogInterval
        self.currentModifierFlags = currentModifierFlags
        self.onPress = onPress
        self.onRelease = onRelease
    }

    deinit {
        unregister()
    }

    @discardableResult
    public func register() -> Bool {
        unregister()
        guard !mask.isEmpty else { return false }
        add(.flagsChanged) { [weak self] in self?.handleFlags($0) }
        add(.keyDown) { [weak self] event in self?.handleKeyDown(event) }
        add(.systemDefined) { [weak self] event in
            guard let self else { return }
            if event.subtype.rawValue == Self.mediaKeySubtype {
                self.handleKeyDownOrSystemDefined()
            } else if self.mask != .function {
                // Mouse clicks arrive here too. They must not cut a dictation short,
                // but ⌘-click and the like must not start one.
                self.cancelPending()
            }
        }
        guard monitors.count == 6 else {
            unregister()
            return false
        }
        return true
    }

    public func unregister() {
        monitors.forEach(removeMonitor)
        monitors.removeAll()
        handleRelease()
    }

    private func add(_ mask: NSEvent.EventTypeMask, _ handler: @escaping (NSEvent) -> Void) {
        if let global = installGlobal(mask, handler) {
            monitors.append(global)
        }
        if let local = installLocal(mask, handler) {
            monitors.append(local)
        }
    }

    internal var isActive: Bool { isDown }

    internal func handleKeyDown(_ event: NSEvent) {
        guard !SyntheticKeyboardEvent.isSynthetic(event) else { return }
        handleKeyDownOrSystemDefined()
    }

    internal func handleKeyDownOrSystemDefined() {
        cancelPending()
        if isDown {
            NuviLog.write("Nuvi/hotkey: push to talk ended by another key")
            handleRelease()
        }
    }

    /// Reads the physical keyboard hardware state from `.hidSystemState` so
    /// synthetic `⌘V` / `Delete` events posted during Live dictation never
    /// masquerade as a physical modifier release.
    public static func physicalModifierFlags() -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        let hidFlags = CGEventSource.flagsState(.hidSystemState)
        if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Function))
            || hidFlags.contains(.maskSecondaryFn)
        {
            flags.insert(.function)
        }
        if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Command))
            || CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_RightCommand))
        {
            flags.insert(.command)
        }
        if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Option))
            || CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_RightOption))
        {
            flags.insert(.option)
        }
        if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Control))
            || CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_RightControl))
        {
            flags.insert(.control)
        }
        if CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_Shift))
            || CGEventSource.keyState(.hidSystemState, key: CGKeyCode(kVK_RightShift))
        {
            flags.insert(.shift)
        }
        return flags
    }

    private func handleFlags(_ event: NSEvent) {
        guard !SyntheticKeyboardEvent.isSynthetic(event) else { return }
        handleFlagsChanged(event.modifierFlags)
    }

    internal func handleFlagsChanged(_ flags: NSEvent.ModifierFlags) {
        let current = flags.intersection(KeyCombo.relevantMask)
        if current == mask {
            // Modifier(s) held exactly. Arm activation, but only commit if it
            // stays held alone past the delay (a real shortcut presses a key,
            // which cancels via the keyDown monitor).
            guard !isDown, pending == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pending = nil
                self.isDown = true
                self.startWatchdog()
                self.onPress()
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + activationDelay, execute: work)
        } else {
            // WindowServer can emit a synthetic flagsChanged when Nuvi posts
            // Cmd+V or Delete during Live mode. If the physical modifier key is
            // still held down, ignore that transient event.
            if isDown,
                SyntheticKeyboardEvent.isRecentlyPosting,
                currentModifierFlags().intersection(KeyCombo.relevantMask) == mask
            {
                return
            }
            // Combo broken (released or changed).
            if isDown {
                NuviLog.write("Nuvi/hotkey: push to talk released (flagsChanged)")
            }
            handleRelease()
        }
    }

    private func startWatchdog() {
        stopWatchdog()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let intervalMs = max(10, Int(watchdogInterval * 1000))
        timer.schedule(
            deadline: .now() + watchdogInterval,
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(5)
        )
        timer.setEventHandler { [weak self] in
            guard let self, self.isDown else { return }
            guard !SyntheticKeyboardEvent.isRecentlyPosting else { return }
            let current = self.currentModifierFlags().intersection(KeyCombo.relevantMask)
            if current != self.mask {
                NuviLog.write("Nuvi/hotkey: push to talk released (watchdog)")
                self.handleRelease()
            }
        }
        watchdogTimer = timer
        timer.resume()
    }

    private func stopWatchdog() {
        watchdogTimer?.cancel()
        watchdogTimer = nil
    }

    private func handleRelease() {
        stopWatchdog()
        cancelPending()
        if isDown {
            isDown = false
            onRelease?()
        }
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
    }
}
