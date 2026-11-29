import UIKit
import XCTest
@testable import Gatefold

/// XCTest's idle wait waits on each animation a UIKit animation block adds until it stops; the app's ledger keeps
/// the same count, so a UI test shard whose taps wait 60 s logs what they wait on ("xctest hold:").
@MainActor
final class ViewAnimationLedgerTests: XCTestCase {
    private func spin(until done: () -> Bool, seconds: TimeInterval = 3) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    /// The open ones on `keyPath` lasting `duration`: only this test's, whatever the host app runs meanwhile.
    private func open(_ keyPath: String, _ duration: CFTimeInterval) -> Int {
        ViewAnimationLedger.opened().filter {
            ($0.animation as? CAPropertyAnimation)?.keyPath == keyPath && $0.animation.duration == duration
        }.count
    }

    func testAUIKitAnimationIsOpenUntilItStopsAndSaysWhereItIs() throws {
        ViewAnimationLedger.install()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try XCTUnwrap(scene.windows.first)
        let view = UIView(frame: CGRect(x: 10, y: 20, width: 30, height: 40))
        window.addSubview(view)
        defer { view.removeFromSuperview() }

        var stopped = false
        UIView.animate(withDuration: 0.6, animations: { view.alpha = 0.2 }, completion: { _ in stopped = true })
        spin(until: { open("opacity", 0.6) > 0 })
        XCTAssertEqual(open("opacity", 0.6), 1, "the block's animation is open while it runs")
        let held = AnimationCensus.heldLong(over: 0) ?? ""
        XCTAssertTrue(held.contains("opacity 0.60 s"), held)
        XCTAssertTrue(held.contains("at 10,20 30x40"), held)

        spin(until: { stopped })
        XCTAssertTrue(stopped, "the animation stopped")
        XCTAssertEqual(open("opacity", 0.6), 0, "and closed when it stopped")
    }

    /// One open on a layer that leaves every window (its view taken out mid-animation) still says which layer it is.
    func testOneOpenOnALayerThatLeftTheWindowsSaysWhichItIs() throws {
        ViewAnimationLedger.install()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try XCTUnwrap(scene.windows.first)
        let holder = UIView(frame: CGRect(x: 0, y: 0, width: 50, height: 50))
        let view = UIScrollView(frame: CGRect(x: 1, y: 2, width: 3, height: 4))
        holder.addSubview(view)
        window.addSubview(holder)
        defer { holder.removeFromSuperview() }

        UIView.animate(withDuration: 0.7, animations: { view.alpha = 0.3 })
        spin(until: { open("opacity", 0.7) > 0 })
        XCTAssertEqual(open("opacity", 0.7), 1, "the block's animation is open while it runs")
        holder.layer.removeFromSuperlayer()
        let held = AnimationCensus.heldLong(over: 0) ?? ""
        XCTAssertTrue(held.contains("opacity 0.70 s from 1 to nil"), held)
        XCTAssertTrue(held.contains("on UIScrollView<UIView (UIKit's), key opacity, still on it, in a tree 1 up"), held)
        XCTAssertTrue(held.contains("frame 1,2 3x4"), held)
    }

    /// XCTest keeps one count, not a set (`+[XCTAnimationsIdleNotifier animationDidStart]` adds one, its
    /// `animationDidStop` takes one away, never below none), so an animation that starts twice and stops once holds
    /// every tap after it. The ledger counts the same way, and says which one it was.
    func testOneThatStartsTwiceAndStopsOnceStaysOpenLikeXCTestsCount() throws {
        ViewAnimationLedger.install()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try XCTUnwrap(scene.windows.first)
        let view = UIView(frame: CGRect(x: 5, y: 6, width: 7, height: 8))
        window.addSubview(view)
        defer { view.removeFromSuperview() }

        let before = ViewAnimationLedger.count
        UIView.animate(withDuration: 0.4, animations: { view.alpha = 0.4 })
        spin(until: { open("opacity", 0.4) > 0 })
        let animation = try XCTUnwrap(view.layer.animation(forKey: "opacity"))
        let state = try XCTUnwrap(animation.delegate as? NSObject)
        // A second start for the same animation, as Core Animation sends one when it starts it again.
        state.perform(NSSelectorFromString("animationDidStart:"), with: animation)
        XCTAssertEqual(ViewAnimationLedger.count, before + 2, "two starts, counted as XCTest counts them")

        spin(until: { view.layer.animation(forKey: "opacity") == nil })
        spin(until: { false }, seconds: 0.2)
        XCTAssertEqual(ViewAnimationLedger.count, before + 1, "one stop takes one away, and one is left")
        XCTAssertEqual(open("opacity", 0.4), 1, "so the ledger still has it open")
        let held = AnimationCensus.heldLong(over: 0) ?? ""
        XCTAssertTrue(held.contains("opacity 0.40 s from 1 to nil started 2 times, stopped 1"), held)
        XCTAssertTrue(held.contains("on UIView<UIWindow"), held)
        ViewAnimationLedger.forget(animation)
    }

    func testACoreAnimationOfItsOwnOpensNothing() throws {
        ViewAnimationLedger.install()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try XCTUnwrap(scene.windows.first)
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        window.addSubview(view)
        defer { view.removeFromSuperview() }

        // A spinner's kind: added straight to the layer, repeating for ever. XCTest doesn't wait on it.
        let spin = CABasicAnimation(keyPath: "transform.rotation")
        spin.toValue = Double.pi * 2
        spin.duration = 0.5
        spin.repeatCount = .infinity
        view.layer.add(spin, forKey: "spin")
        self.spin(until: { false }, seconds: 0.5)
        XCTAssertEqual(open("transform.rotation", 0.5), 0, "a Core Animation one of its own opens nothing")
    }
}
