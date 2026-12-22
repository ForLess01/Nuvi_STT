import AppKit
import SwiftUI

/// Hosts the pill in a borderless, non-activating floating panel pinned to the
/// top-left of the active screen. Non-activating means dictating never steals
/// focus from the app you're typing into.
@MainActor
final class PillWindowController {
    /// The geometry seam keeps placement tests independent from AppKit's
    /// process-global screen list and from a physical multi-monitor setup.
    internal typealias ScreenGeometry = Nuvi.ScreenGeometry

    private enum Layout {
        static let screenInset: CGFloat = 22
        static let shadowPadding: CGFloat = 34
    }

    private enum Motion {
        // Fast at the start and soft at the end. Leaving is faster than entering.
        static let showDuration: CFTimeInterval = 0.26
        static let hideDuration: CFTimeInterval = 0.14
        static let hiddenScale: CGFloat = 0.96
        static let curve = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    }

    internal let dropZoneOverlay: PillDropZoneOverlay
    internal let pillPanel: PillPanel
    private var panel: NSPanel { pillPanel }
    private let container = NSView()
    private let hosting: NSHostingView<PillView>
    private let screenProvider: () -> ScreenGeometry?
    private let layoutScheduler = PillLayoutScheduler()
    private var animationToken = 0
    private var isProgrammaticMove = false

    init(
        controller: DictationController,
        screenProvider: (() -> ScreenGeometry?)? = nil,
        dropZoneOverlay: PillDropZoneOverlay? = nil
    ) {
        self.dropZoneOverlay = dropZoneOverlay ?? PillDropZoneOverlay()
        self.screenProvider = screenProvider ?? { PillWindowController.currentScreenGeometry() }
        hosting = NSHostingView(rootView: PillView(controller: controller))

        let panel = PillPanel(
            contentRect: NSRect(x: 0, y: 0, width: 268, height: 132),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pillPanel = panel
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false

        panel.onDragBegan = { [weak self] in
            guard let self else { return }
            guard let screen = self.screenProvider() ?? Self.fallbackScreenGeometry() else { return }
            let safeContentSize = self.currentSafeContentSize()
            let nearest = PillPosition.nearestPreset(
                from: self.panel.frame.origin,
                contentSize: safeContentSize,
                screen: screen,
                threshold: 60.0,
                padding: Layout.shadowPadding,
                screenInset: Layout.screenInset
            )
            self.dropZoneOverlay.show(on: screen, contentSize: safeContentSize, activePreset: nearest)
        }

        panel.onDragMoved = { [weak self] rawOrigin in
            guard let self else { return rawOrigin }
            guard let screen = self.screenProvider() ?? Self.fallbackScreenGeometry() else { return rawOrigin }
            let safeContentSize = self.currentSafeContentSize()
            let nearest = PillPosition.nearestPreset(
                from: rawOrigin,
                contentSize: safeContentSize,
                screen: screen,
                threshold: 60.0,
                padding: Layout.shadowPadding,
                screenInset: Layout.screenInset
            )
            if let nearest {
                self.dropZoneOverlay.updateHighlight(activePreset: nearest)
                let targetOrigin = PillPosition.origin(
                    for: nearest,
                    contentSize: safeContentSize,
                    screen: screen,
                    padding: Layout.shadowPadding,
                    screenInset: Layout.screenInset
                )
                let padding = Layout.shadowPadding
                let rawCenter = NSPoint(
                    x: rawOrigin.x + padding + safeContentSize.width / 2.0,
                    y: rawOrigin.y + padding + safeContentSize.height / 2.0
                )
                let targetCenter = NSPoint(
                    x: targetOrigin.x + padding + safeContentSize.width / 2.0,
                    y: targetOrigin.y + padding + safeContentSize.height / 2.0
                )
                let dist = hypot(rawCenter.x - targetCenter.x, rawCenter.y - targetCenter.y)
                let threshold: CGFloat = 60.0

                if dist <= 12.0 {
                    return targetOrigin
                } else {
                    let t = (dist - 12.0) / (threshold - 12.0)
                    let pull = 1.0 - (t * t * (3.0 - 2.0 * t))
                    let smoothX = rawOrigin.x + (targetOrigin.x - rawOrigin.x) * pull
                    let smoothY = rawOrigin.y + (targetOrigin.y - rawOrigin.y) * pull
                    return NSPoint(x: smoothX, y: smoothY)
                }
            } else {
                self.dropZoneOverlay.updateHighlight(activePreset: nil)
                return rawOrigin
            }
        }

        panel.onDragEnded = { [weak self] finalOrigin in
            guard let self else { return }
            guard let screen = self.screenProvider() ?? Self.fallbackScreenGeometry() else {
                self.dropZoneOverlay.hide()
                return
            }
            let safeContentSize = self.currentSafeContentSize()
            let nearest = PillPosition.nearestPreset(
                from: finalOrigin,
                contentSize: safeContentSize,
                screen: screen,
                threshold: 60.0,
                padding: Layout.shadowPadding,
                screenInset: Layout.screenInset
            )

            self.isProgrammaticMove = true
            if let nearest {
                SettingsStore.shared.pillPosition = nearest
                let presetOrigin = PillPosition.origin(
                    for: nearest,
                    contentSize: safeContentSize,
                    screen: screen,
                    padding: Layout.shadowPadding,
                    screenInset: Layout.screenInset
                )
                self.panel.setFrameOrigin(presetOrigin)
            } else {
                let visible = screen.visibleFrame
                let minContentX = visible.minX + Layout.screenInset
                let maxContentX = max(minContentX, visible.maxX - Layout.screenInset - safeContentSize.width)
                let minContentY = visible.minY + Layout.screenInset
                let maxContentY = max(minContentY, visible.maxY - Layout.screenInset - safeContentSize.height)

                let contentX = finalOrigin.x + Layout.shadowPadding
                let contentY = finalOrigin.y + Layout.shadowPadding

                let xRatio: Double = maxContentX > minContentX
                    ? Double((contentX - minContentX) / (maxContentX - minContentX))
                    : 0.0
                let yRatio: Double = maxContentY > minContentY
                    ? Double((maxContentY - contentY) / (maxContentY - minContentY))
                    : 0.0

                let clampedX = min(max(xRatio, 0.0), 1.0)
                let clampedY = min(max(yRatio, 0.0), 1.0)
                let customPosition = PillPosition.custom(xRatio: clampedX, yRatio: clampedY)
                SettingsStore.shared.pillPosition = customPosition

                let customOrigin = PillPosition.origin(
                    for: customPosition,
                    contentSize: safeContentSize,
                    screen: screen,
                    padding: Layout.shadowPadding,
                    screenInset: Layout.screenInset
                )
                self.panel.setFrameOrigin(customOrigin)
            }
            self.isProgrammaticMove = false
            self.dropZoneOverlay.hide()
        }

        container.wantsLayer = true
        container.layer?.masksToBounds = false
        container.layer?.opacity = 0   // starts hidden; show() fades it in
        container.autoresizingMask = [.width, .height]

        hosting.wantsLayer = true
        hosting.layer?.masksToBounds = false

        container.addSubview(hosting)
        panel.contentView = container

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(pillPositionPreferenceDidChange(_:)),
            name: .nuviPillPositionDidChange,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func show() {
        animationToken += 1

        // Size and position before animating. resizeToContent() does an immediate
        // pass plus a deferred one on the next runloop — the deferred pass is
        // what re-anchors top-left once SwiftUI commits the real content, so the
        // pill never settles shifted to the right.
        resizeToContent()
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        guard let layer = container.layer else { return }

        // Continue from whatever is on screen right now (e.g. mid hide-out), so
        // rapid push-to-talk reversals are seamless instead of snapping.
        let fromOpacity = layer.presentation()?.opacity ?? layer.opacity
        let fromTransform = layer.presentation()?.transform ?? positionAnchoredTransform(hiddenScale)

        layer.removeAllAnimations()
        layer.opacity = 1
        layer.transform = CATransform3DIdentity

        animate(layer, key: "show",
                fromOpacity: fromOpacity, toOpacity: 1,
                fromTransform: fromTransform, toTransform: CATransform3DIdentity,
                duration: Motion.showDuration, timing: Motion.curve,
                completion: nil)
    }

    func hide() {
        dropZoneOverlay.hide()
        guard panel.isVisible, let layer = container.layer else { return }
        animationToken += 1
        let token = animationToken

        let fromOpacity = layer.presentation()?.opacity ?? layer.opacity
        let fromTransform = layer.presentation()?.transform ?? CATransform3DIdentity
        let toTransform = positionAnchoredTransform(hiddenScale)

        layer.removeAllAnimations()
        layer.opacity = 0
        layer.transform = toTransform

        animate(layer, key: "hide",
                fromOpacity: fromOpacity, toOpacity: 0,
                fromTransform: fromTransform, toTransform: toTransform,
                duration: Motion.hideDuration, timing: Motion.curve) { [weak self] in
            guard let self, self.animationToken == token else { return }
            self.panel.orderOut(nil)
        }
    }

    private var hiddenScale: CGFloat {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : Motion.hiddenScale
    }

    /// A transform that scales `container` while pinning its anchor edge, so growth
    /// reads as expanding from the anchor. Anchored via a translation rather
    /// than mutating the layer's anchorPoint, which AppKit resets on layer-backed views.
    private func positionAnchoredTransform(_ scale: CGFloat) -> CATransform3D {
        let width = container.bounds.width
        let position = SettingsStore.shared.pillPosition
        let dx: CGFloat
        switch position {
        case .topLeft, .leftTop, .leftCenter, .leftBottom, .bottomLeft:
            dx = -(width * (1 - scale)) / 2
        case .topRight, .rightTop, .rightCenter, .rightBottom, .bottomRight:
            dx = +(width * (1 - scale)) / 2
        case .topCenter, .screenCenter, .bottomCenter:
            dx = 0
        case .topCenterLeft, .bottomCenterLeft:
            dx = -(width * (1 - scale)) / 4
        case .topCenterRight, .bottomCenterRight:
            dx = +(width * (1 - scale)) / 4
        case .custom(let xRatio, _):
            let factor = CGFloat(xRatio) - 0.5
            dx = factor * (width * (1 - scale))
        }
        return CATransform3DConcat(CATransform3DMakeScale(scale, scale, 1),
                                   CATransform3DMakeTranslation(dx, 0, 0))
    }

    private func animate(_ layer: CALayer, key: String,
                         fromOpacity: Float, toOpacity: Float,
                         fromTransform: CATransform3D, toTransform: CATransform3D,
                         duration: CFTimeInterval, timing: CAMediaTimingFunction,
                         completion: (() -> Void)?) {
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = fromOpacity
        opacity.toValue = toOpacity

        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: fromTransform)
        transform.toValue = NSValue(caTransform3D: toTransform)

        let group = CAAnimationGroup()
        group.animations = [opacity, transform]
        group.duration = duration
        group.timingFunction = timing
        group.isRemovedOnCompletion = true

        CATransaction.begin()
        if let completion { CATransaction.setCompletionBlock(completion) }
        layer.add(group, forKey: key)
        CATransaction.commit()
    }

    /// Keep the panel hugging the SwiftUI content as the transcript grows or a
    /// notification widens the pill.
    ///
    /// Coalesces each burst into one immediate and one next-runloop pass. SwiftUI commits content
    /// changes asynchronously, so an immediate measure can read a stale (wider)
    /// layout — sizing to that and letting the hosting view center the real
    /// content is what made the pill drift right after a notification. The
    /// deferred pass measures the committed content and re-anchors top-left.
    func resizeToContent() {
        layoutScheduler.request { [weak self] in self?.applyContentSize() }
    }

    private func applyContentSize() {
        hosting.layoutSubtreeIfNeeded()
        let contentSize = hosting.fittingSize
        guard contentSize.width > 0, contentSize.height > 0 else { return }

        let padding = Layout.shadowPadding
        let panelSize = NSSize(width: contentSize.width + padding * 2,
                               height: contentSize.height + padding * 2)

        guard let screen = screenProvider() ?? Self.fallbackScreenGeometry() else { return }
        let position = SettingsStore.shared.pillPosition
        let origin = PillPosition.origin(
            for: position,
            contentSize: contentSize,
            screen: screen,
            padding: padding,
            screenInset: Layout.screenInset
        )

        let frame = NSRect(origin: origin, size: panelSize)
        let containerFrame = NSRect(origin: .zero, size: panelSize)
        let hostingFrame = NSRect(x: padding, y: padding, width: contentSize.width, height: contentSize.height)
        guard Self.needsGeometryUpdate(current: panel.frame, proposed: frame)
                || container.frame != containerFrame || hosting.frame != hostingFrame else { return }
        isProgrammaticMove = true
        panel.setFrame(frame, display: true)
        isProgrammaticMove = false

        container.frame = containerFrame
        hosting.frame = hostingFrame
    }

    static func needsGeometryUpdate(current: NSRect, proposed: NSRect) -> Bool {
        current != proposed
    }

    private func currentSafeContentSize() -> NSSize {
        let contentSize = hosting.fittingSize
        return NSSize(
            width: contentSize.width > 0 ? contentSize.width : max(1, panel.frame.width - Layout.shadowPadding * 2),
            height: contentSize.height > 0 ? contentSize.height : max(1, panel.frame.height - Layout.shadowPadding * 2)
        )
    }

    func updatePosition(animated: Bool = false) {
        guard let screen = screenProvider() ?? Self.fallbackScreenGeometry() else { return }
        let padding = Layout.shadowPadding
        let safeContentSize = currentSafeContentSize()

        let position = SettingsStore.shared.pillPosition
        let origin = PillPosition.origin(
            for: position,
            contentSize: safeContentSize,
            screen: screen,
            padding: padding,
            screenInset: Layout.screenInset
        )

        isProgrammaticMove = true
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrameOrigin(origin)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.isProgrammaticMove = false
                }
            }
        } else {
            panel.setFrameOrigin(origin)
            isProgrammaticMove = false
        }
    }

    @objc private func pillPositionPreferenceDidChange(_ notification: Notification) {
        guard !isProgrammaticMove else { return }
        guard panel.isVisible else { return }
        dropZoneOverlay.hide()
        updatePosition(animated: true)
    }

    internal static func calculateOrigin(
        for position: PillPosition,
        contentSize: NSSize,
        screen: ScreenGeometry,
        padding: CGFloat = Layout.shadowPadding,
        screenInset: CGFloat = Layout.screenInset
    ) -> NSPoint {
        PillPosition.origin(
            for: position,
            contentSize: contentSize,
            screen: screen,
            padding: padding,
            screenInset: screenInset
        )
    }

    /// Chooses the display associated with the frontmost window first, then
    /// the display containing the pointer (the reliable active-display signal
    /// for a menu-bar app), and finally safe primary/available-screen fallbacks.
    internal static func selectPlacementScreen(
        frontmostScreen: ScreenGeometry?,
        pointerScreen: ScreenGeometry?,
        mainScreen: ScreenGeometry?,
        availableScreens: [ScreenGeometry]
    ) -> ScreenGeometry? {
        frontmostScreen ?? pointerScreen ?? mainScreen ?? availableScreens.first
    }

    private static func currentScreenGeometry() -> ScreenGeometry? {
        let screens = NSScreen.screens
        let available = screens.map { ScreenGeometry(visibleFrame: $0.visibleFrame, frame: $0.frame) }
        let pointer = NSEvent.mouseLocation
        let pointerScreen = screens.first(where: { $0.frame.contains(pointer) })
            .map { ScreenGeometry(visibleFrame: $0.visibleFrame, frame: $0.frame) }
        let frontmostScreen = (NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen)
            .map { ScreenGeometry(visibleFrame: $0.visibleFrame, frame: $0.frame) }
        let mainScreen = NSScreen.main.map { ScreenGeometry(visibleFrame: $0.visibleFrame, frame: $0.frame) }

        return selectPlacementScreen(
            frontmostScreen: frontmostScreen,
            pointerScreen: pointerScreen,
            mainScreen: mainScreen,
            availableScreens: available
        )
    }

    private static func fallbackScreenGeometry() -> ScreenGeometry? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        return ScreenGeometry(visibleFrame: screen.visibleFrame, frame: screen.frame)
    }

}

/// An NSPanel subclass that implements an event-tracking drag loop for the pill,
/// giving smooth real-time magnetic attraction to preset drop zones without flickering.
@MainActor
internal final class PillPanel: NSPanel {
    var onDragBegan: (@MainActor () -> Void)?
    var onDragMoved: (@MainActor (_ rawOrigin: NSPoint) -> NSPoint)?
    var onDragEnded: (@MainActor (_ finalOrigin: NSPoint) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            trackDrag(startingWith: event)
            return
        }
        super.sendEvent(event)
    }

    private func trackDrag(startingWith initialEvent: NSEvent) {
        let initialMouse = NSEvent.mouseLocation
        let initialOrigin = frame.origin
        var lastOrigin = initialOrigin

        onDragBegan?()

        while true {
            guard let event = NSApp.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ) else { break }

            if event.type == .leftMouseUp {
                break
            }

            if event.type == .leftMouseDragged {
                let currentMouse = NSEvent.mouseLocation
                let rawOrigin = NSPoint(
                    x: initialOrigin.x + (currentMouse.x - initialMouse.x),
                    y: initialOrigin.y + (currentMouse.y - initialMouse.y)
                )
                let finalOrigin = onDragMoved?(rawOrigin) ?? rawOrigin
                lastOrigin = finalOrigin
                setFrameOrigin(finalOrigin)
            }
        }

        onDragEnded?(lastOrigin)
    }
}

/// Keeps SwiftUI's deferred layout measurement independently testable.
@MainActor
final class PillLayoutScheduler {
    private let schedule: (@escaping @MainActor @Sendable () -> Void) -> Void
    private var pending = false

    init(schedule: @escaping (@escaping @MainActor @Sendable () -> Void) -> Void = { action in
        DispatchQueue.main.async(execute: action)
    }) {
        self.schedule = schedule
    }

    func request(measure: @escaping @MainActor @Sendable () -> Void) {
        guard !pending else { return }
        pending = true
        measure()
        schedule { [weak self] in
            self?.pending = false
            measure()
        }
    }
}
