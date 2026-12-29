import AppKit

/// One moment of the menu-bar item: the isologo and its status while it changes.
struct MenuBarFrame: Equatable {
    struct Text: Equatable {
        var string: String
        var alpha: CGFloat
        /// Distance below its resting place, in points.
        var drop: CGFloat
    }

    var width: CGFloat
    var texts: [Text]
}

/// Moves the menu-bar item from one status to the next. The old text leaves upward
/// while the new one arrives from below and the item widens or narrows around them.
/// A change that arrives midway starts from what is on screen.
struct MenuBarTransition {
    static let duration: CFTimeInterval = 0.28

    private(set) var status: String?
    private var startWidth: CGFloat
    private var leaving: MenuBarFrame.Text?
    private var start: CFTimeInterval = -.infinity
    private let widthOf: (String?) -> CGFloat

    init(widthOf: @escaping (String?) -> CGFloat) {
        self.widthOf = widthOf
        startWidth = widthOf(nil)
    }

    mutating func change(to status: String?, at now: CFTimeInterval, animated: Bool) {
        guard status != self.status else { return }
        let current = frame(at: now)
        startWidth = current.width
        leaving = current.texts.max { $0.alpha < $1.alpha }
        self.status = status
        start = animated ? now : -.infinity
    }

    func isFinished(at now: CFTimeInterval) -> Bool { now - start >= Self.duration }

    func frame(at now: CFTimeInterval) -> MenuBarFrame {
        let target = widthOf(status)
        guard !isFinished(at: now) else {
            return MenuBarFrame(width: target, texts: status.map { [.init(string: $0, alpha: 1, drop: 0)] } ?? [])
        }
        let time = CGFloat(max(0, now - start) / Self.duration)
        let eased = 1 - pow(1 - time, 4)
        var texts: [MenuBarFrame.Text] = []
        if let leaving {
            let gone = min(1, time / 0.25)
            texts.append(.init(string: leaving.string, alpha: leaving.alpha * (1 - gone), drop: leaving.drop - 3 * gone))
        }
        if let status {
            let arrived = 1 - pow(1 - max(0, (time - 0.2) / 0.8), 3)
            texts.append(.init(string: status, alpha: arrived, drop: 4 * (1 - arrived)))
        }
        return MenuBarFrame(width: startWidth + (target - startWidth) * eased, texts: texts)
    }
}

/// Draws the menu-bar item and drives its transitions.
@MainActor
final class MenuBarLabel: NSObject {
    private static let logoSize: CGFloat = 20
    private static let gap: CGFloat = 5
    private static let trailing: CGFloat = 4

    private let item: NSStatusItem
    private let thickness = NSStatusBar.system.thickness
    private let logo = NuviBrand.menuBarImage(pointSize: MenuBarLabel.logoSize)
    private var transition: MenuBarTransition
    private var displayLink: CADisplayLink?

    init(item: NSStatusItem) {
        self.item = item
        let thickness = thickness
        transition = MenuBarTransition { Self.width(of: $0, thickness: thickness) }
        super.init()
        item.button?.imagePosition = .imageOnly
        item.button?.toolTip = "Nuvi"
        draw(at: CACurrentMediaTime())
    }

    func show(_ status: String?) {
        guard status != transition.status else { return }
        let now = CACurrentMediaTime()
        transition.change(
            to: status, at: now, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        )
        item.button?.setAccessibilityLabel(status.map { $0 == "Nuvi" ? $0 : "Nuvi, \($0)" } ?? "Nuvi")
        draw(at: now)
        guard displayLink == nil, !transition.isFinished(at: now), let button = item.button else { return }
        let link = button.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        draw(at: now)
        guard transition.isFinished(at: now) else { return }
        link.invalidate()
        displayLink = nil
    }

    private func draw(at now: CFTimeInterval) {
        guard let button = item.button else { return }
        guard transition.status != nil || !transition.isFinished(at: now) else {
            button.imageScaling = .scaleProportionallyUpOrDown
            button.image = logo
            item.length = NSStatusItem.squareLength
            return
        }
        let frame = transition.frame(at: now)
        button.imageScaling = .scaleNone
        button.image = Self.image(frame, logo: logo, height: thickness)
        item.length = frame.width
    }

    static func width(of status: String?, thickness: CGFloat) -> CGFloat {
        guard let status else { return thickness }
        let text = (status as NSString).size(withAttributes: [.font: font]).width
        return ceil((thickness + logoSize) / 2 + gap + text + trailing)
    }

    /// The isologo keeps its place at the left while the text changes beside it. The
    /// colors are resolved when drawing, so they follow a light or dark menu bar.
    static func image(_ frame: MenuBarFrame, logo: NSImage, height: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: frame.width, height: height), flipped: false) { rect in
            let inset = (height - logoSize) / 2
            logo.draw(in: NSRect(x: inset, y: inset, width: logoSize, height: logoSize))
            NSBezierPath(rect: rect).addClip()
            for text in frame.texts where text.alpha > 0.01 {
                let string = NSAttributedString(
                    string: text.string,
                    attributes: [
                        .font: font, .foregroundColor: NSColor.labelColor.withAlphaComponent(text.alpha)
                    ])
                let baseline = (height - font.capHeight) / 2 - text.drop
                string.draw(at: NSPoint(x: inset + logoSize + gap, y: baseline + font.descender))
            }
            return true
        }
        image.accessibilityDescription = "Nuvi"
        return image
    }

    static let font: NSFont = {
        let base = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: base.pointSize) } ?? base
    }()
}
