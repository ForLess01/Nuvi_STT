import AppKit
import SwiftUI

/// Shows the popup under the status item without activating Nuvi, so the app
/// you are dictating into stays frontmost.
@MainActor
final class MenuPopupController {
    private enum Layout {
        static let gap: CGFloat = 6
        static let screenMargin: CGFloat = 8
    }

    let model: MenuPopupModel
    let panel = MenuPopupPanel()
    private let hosting: FirstClickHostingView<MenuPopupView>
    private var anchor: NSRect = .zero
    private var visibleFrame: NSRect = .zero
    private weak var button: NSStatusBarButton?
    private var eventMonitors: [Any] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    var isVisible: Bool { panel.isVisible }

    init(model: MenuPopupModel) {
        self.model = model
        let relay = SizeRelay()
        hosting = FirstClickHostingView(rootView: MenuPopupView(model: model) { relay.changed?() })
        hosting.sizingOptions = [.intrinsicContentSize]

        // The hosting view stays inside a plain container: directly in the glass
        // it would resize the window by itself in the middle of a layout pass.
        let container = NSView()
        container.addSubview(hosting)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = NuviSurface.cornerRadius
            glass.contentView = container
            panel.contentView = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = NuviSurface.cornerRadius
            effect.layer?.masksToBounds = true
            container.autoresizingMask = [.width, .height]
            effect.addSubview(container)
            panel.contentView = effect
        }

        relay.changed = { [weak self] in
            DispatchQueue.main.async { self?.layoutIfVisible() }
        }
        model.onClose = { [weak self] in self?.close() }
    }

    func toggle(from button: NSStatusBarButton) {
        if isVisible { close() } else { show(from: button) }
    }

    func show(from button: NSStatusBarButton) {
        guard let window = button.window, let screen = window.screen ?? NSScreen.main else { return }
        self.button = button
        anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        visibleFrame = screen.visibleFrame
        model.page = .dictation
        layout()
        // LIVE writes into the field that has the keyboard, so during a session
        // the popup must not take it.
        panel.allowsKey = !model.isSessionActive
        if panel.allowsKey { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        startObserving()
        // AppKit clears the highlight when the mouse button is released.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.button?.highlight(true)
        }
    }

    func close() {
        guard isVisible else { return }
        stopObserving()
        panel.orderOut(nil)
        button?.highlight(false)
    }

    /// A dictation started from the keyboard needs the focused field back.
    func sessionDidBegin() {
        if panel.isKeyWindow { close() }
    }

    static func frame(for size: NSSize, below anchor: NSRect, in visibleFrame: NSRect) -> NSRect {
        let minX = visibleFrame.minX + Layout.screenMargin
        let maxX = max(minX, visibleFrame.maxX - Layout.screenMargin - size.width)
        return NSRect(
            x: min(max(anchor.minX, minX), maxX),
            y: anchor.minY - Layout.gap - size.height,
            width: size.width,
            height: size.height
        )
    }

    private func layoutIfVisible() {
        if isVisible { layout() }
    }

    private func layout() {
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let frame = Self.frame(for: size, below: anchor, in: visibleFrame)
        guard frame != panel.frame || hosting.frame.size != size else { return }
        panel.setFrame(frame, display: true)
        hosting.frame = NSRect(origin: .zero, size: size)
        panel.invalidateShadow()
    }

    // MARK: Closing

    private func startObserving() {
        stopObserving()
        let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: mouse,
            handler: { [weak self] _ in
                MainActor.assumeIsolated {
                    // A click on the status item closes the popup through its action.
                    guard let self, !self.anchor.contains(NSEvent.mouseLocation) else { return }
                    self.close()
                }
            })
        {
            eventMonitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(
            matching: mouse.union(.keyDown),
            handler: { [weak self] event in
                MainActor.assumeIsolated { self?.handleLocal(event) == true } ? nil : event
            })
        {
            eventMonitors.append(monitor)
        }

        observe(.default, NSWindow.didResignKeyNotification, object: panel)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, object: Any? = nil) {
        let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        observers.append((center, token))
    }

    private func stopObserving() {
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors.removeAll()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers.removeAll()
    }

    /// Returns true when the event is consumed.
    private func handleLocal(_ event: NSEvent) -> Bool {
        if event.type == .keyDown {
            guard event.keyCode == 53, event.window === panel else { return false } // Escape
            close()
            return true
        }
        // The status item toggles the popup itself.
        if event.window !== panel, event.window !== button?.window { close() }
        return false
    }
}

/// Lets the view report size changes before its controller finished `init`.
@MainActor
private final class SizeRelay {
    var changed: (() -> Void)?
}

@MainActor
final class MenuPopupPanel: NSPanel {
    var allowsKey = true
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: MenuPopupView.width, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        // Dark glass, also when macOS is in light mode.
        appearance = NSAppearance(named: .darkAqua)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
    }
}

/// The first click must reach the controls while the panel is not key.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
