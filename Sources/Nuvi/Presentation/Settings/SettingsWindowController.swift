import AppKit
import SwiftUI

/// Hosts the Settings UI in a standard window. Because Nuvi is an `.accessory`
/// agent, opening Settings temporarily brings the app forward so the window can
/// take focus, then it behaves like any normal window.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let updates: AppUpdateService

    init(updates: AppUpdateService) {
        self.updates = updates
    }

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(updates: updates))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Nuvi Settings"
        // The sidebar's glass runs the full height of the window, under the buttons.
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.center()
        self.window = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
