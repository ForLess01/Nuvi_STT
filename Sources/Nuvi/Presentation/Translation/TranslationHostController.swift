import AppKit
import Combine
import SwiftUI
import Translation

/// Dedicated, pill-independent SwiftUI host for Apple's `.translationTask`
/// modifier. Only stays ordered on screen while `TranslationCoordinator` has an
/// active view-hosted configuration (e.g. interactive language-pack download or
/// automatic source detection), so translation works identically even when the
/// floating pill is hidden (`showPill == false`).
@MainActor
final class TranslationHostController {
    private let panel: NSPanel
    private let hosting: NSHostingView<TranslationHostView>
    private var cancellable: AnyCancellable?
    private(set) var isHosting = false

    init(translation: TranslationCoordinator) {
        hosting = NSHostingView(rootView: TranslationHostView(translation: translation))

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.alphaValue = 0.01
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = hosting
        self.panel = panel

        cancellable = translation.$configuration
            .sink { [weak self] configuration in
                self?.updateHosting(active: configuration != nil)
            }
    }

    private func updateHosting(active: Bool) {
        guard active != isHosting else { return }
        isHosting = active
        if active {
            if let visibleFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visibleFrame.midX, y: visibleFrame.midY))
            }
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    func shutdown() {
        cancellable?.cancel()
        cancellable = nil
        isHosting = false
        panel.orderOut(nil)
    }
}

private struct TranslationHostView: View {
    @ObservedObject var translation: TranslationCoordinator

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(translation.configuration) { session in
                await translation.perform(using: session)
            }
    }
}
