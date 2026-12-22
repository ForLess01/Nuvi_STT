import AppKit
import XCTest
@testable import Nuvi

@MainActor
final class MenuBarLabelTests: XCTestCase {
    private func makeTransition() -> MenuBarTransition {
        MenuBarTransition { CGFloat(24 + ($0?.count ?? 0) * 10) }
    }

    func testTheItemGrowsSmoothlyAndSettles() {
        var transition = makeTransition()
        transition.change(to: "Listening", at: 0, animated: true)
        let frames = (0...20).map { transition.frame(at: Double($0) / 60) }
        XCTAssertEqual(frames.first?.width, 24)
        XCTAssertEqual(frames.last, MenuBarFrame(width: 114, texts: [.init(string: "Listening", alpha: 1, drop: 0)]))
        for (before, after) in zip(frames, frames.dropFirst()) {
            XCTAssertGreaterThanOrEqual(after.width, before.width)
            XCTAssertLessThan(after.width - before.width, 30)
        }
    }

    func testAChangeMidwayStartsFromWhatIsOnScreen() {
        var transition = makeTransition()
        transition.change(to: "Listening", at: 0, animated: true)
        let before = transition.frame(at: 0.1)
        transition.change(to: "Copied", at: 0.1, animated: true)
        let after = transition.frame(at: 0.1)
        XCTAssertEqual(after.width, before.width, accuracy: 0.001)
        XCTAssertEqual(after.texts.first, before.texts.first)
        XCTAssertEqual(transition.frame(at: 1).texts.map(\.string), ["Copied"])
    }

    func testReducedMotionChangesAtOnce() {
        var transition = makeTransition()
        transition.change(to: "Listening", at: 5, animated: false)
        XCTAssertTrue(transition.isFinished(at: 5))
        XCTAssertEqual(transition.frame(at: 5).width, 114)
    }

    func testTextFitsInsideTheItem() {
        for text in ["Nuvi", "LIVE", "Escuchando…", "Transcribiendo…"] {
            let width = MenuBarLabel.width(of: text, thickness: 24)
            let needed = (text as NSString).size(withAttributes: [.font: MenuBarLabel.font]).width
            XCTAssertGreaterThanOrEqual(width, 2 + 20 + 5 + needed)
        }
    }
}
