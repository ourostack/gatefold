import GatefoldCore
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
        // Its layer back where its view is before it leaves: a view taken out with its layer elsewhere stayed in the
        // window's subview cache, and freeing it there on the window's next subview crashed the test host in
        // UIScrollView's dealloc (WebWarmupTests, run 47589392970; "freed pointer was not the last allocation" in run
        // 47586686415).
        defer {
            view.layer.removeAllAnimations()
            window.layer.addSublayer(holder.layer)
            holder.removeFromSuperview()
        }

        UIView.animate(withDuration: 0.7, animations: { view.alpha = 0.3 })
        spin(until: { open("opacity", 0.7) > 0 })
        XCTAssertEqual(open("opacity", 0.7), 1, "the block's animation is open while it runs")
        holder.layer.removeFromSuperlayer()
        let held = AnimationCensus.heldLong(over: 0) ?? ""
        XCTAssertTrue(held.contains("opacity 0.70 s from 1 to nil"), held)
        XCTAssertTrue(held.contains("on UIScrollView<UIView (UIKit's), key opacity, still on it, in a tree 1 up"), held)
        XCTAssertTrue(held.contains("frame 1,2 3x4"), held)
    }

    /// UIKit's block state can be told an animation stopped with no animation at all: the reopen's launch on CI's iPad
    /// crashed in the ledger's pairing of copies, which read the missing animation's type (gatefold#1148's run
    /// 47872464887, ipad-reviewer-rest: `swift_getObjectType` < `describe` < `pairCopy` < `stopped`, from
    /// `-[UIViewAnimationStateAccessibility animationDidStop:finished:]` through XCTest's `XCTAnimationDidStop`). The
    /// stop still takes one from the count, as XCTest's own does, and pairs with nothing.
    func testAStopWithNoAnimationTakesOneFromTheCountAndPairsNothing() {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.duration = 0.45
        let block = NSObject()
        defer { ViewAnimationLedger.forget(animation) }

        ViewAnimationLedger.started(animation, by: block)
        let before = ViewAnimationLedger.count
        ViewAnimationLedger.stopped(nil, by: block)
        XCTAssertEqual(ViewAnimationLedger.count, before - 1, "the stop takes one away, as XCTest's count does")
        XCTAssertEqual(open("opacity", 0.45), 1, "and closes nothing: there is nothing to pair it to")
    }

    /// UIKit's block state can be told an animation started or stopped with an object that isn't a CAAnimation: the
    /// swing-open's `UIViewPropertyAnimator` completion did, and the ledger's pairing of copies sent it a CAAnimation's
    /// message, and the app ended in every unfold and two place shards (main run 47887912628: `doesNotRecognizeSelector:`
    /// < `describe` < `pairCopy` < `stopped`). Such an object is taken as no animation: the count changes, as XCTest's
    /// does, and nothing is kept open or paired.
    func testAStopWithAnObjectThatIsNoAnimationTakesOneFromTheCountAndPairsNothing() {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.duration = 0.55
        let block = NSObject()
        defer { ViewAnimationLedger.forget(animation) }
        _ = ViewAnimationLedger.takeNotes()

        ViewAnimationLedger.started(animation, by: block)
        let before = ViewAnimationLedger.count
        ViewAnimationLedger.started(NSObject(), by: block)
        XCTAssertEqual(ViewAnimationLedger.count, before + 1, "a start with another object adds one, as XCTest's count does")
        ViewAnimationLedger.stopped(NSObject(), by: block)
        ViewAnimationLedger.stopped(NSObject(), by: block)
        XCTAssertEqual(ViewAnimationLedger.count, before - 1, "each stop with another object takes one away")
        XCTAssertEqual(open("opacity", 0.55), 1, "and closes nothing: there is nothing to pair it to")
        XCTAssertTrue(ViewAnimationLedger.takeNotes().allSatisfy { !$0.contains("paired") }, "and notes no pairing")
    }

    /// XCTest keeps one count, not a set (`+[XCTAnimationsIdleNotifier animationDidStart]` adds one, its
    /// `animationDidStop` takes one away, never below none), so an animation that starts twice and stops once holds
    /// every tap after it. The ledger counts the same way, and says which one it was. The starts and the stop go
    /// through the ledger's own seam (what its swizzles call), never UIKit's private delegate.
    func testOneThatStartsTwiceAndStopsOnceStaysOpenLikeXCTestsCount() {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.duration = 0.4
        let before = ViewAnimationLedger.count
        defer { ViewAnimationLedger.forget(animation) }

        ViewAnimationLedger.started(animation)
        ViewAnimationLedger.started(animation)
        XCTAssertEqual(ViewAnimationLedger.count, before + 2, "two starts, counted as XCTest counts them")
        ViewAnimationLedger.stopped(animation)
        XCTAssertEqual(ViewAnimationLedger.count, before + 1, "one stop takes one away, and one is left")
        XCTAssertEqual(open("opacity", 0.4), 1, "so the ledger still has it open")
        let held = AnimationCensus.heldLong(over: 0) ?? ""
        XCTAssertTrue(held.contains("opacity 0.40 s from 1 to nil started 2 times, stopped 1"), held)

        ViewAnimationLedger.stopped(animation)
        XCTAssertEqual(ViewAnimationLedger.count, before, "its second stop closes it")
        XCTAssertEqual(open("opacity", 0.4), 0)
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

    /// The idle guard's 10 s bar counts an animation's age only while main was answering (`HeldMain`, gatefold#885): a
    /// runner that stops the app's process holds main through a short fade's stop, and the fade stops as soon as the
    /// app runs again, holding no tap (main run 46762668411, job 143081356599: about 11 s). One open longer than the
    /// bar with main answering still trips it.
    func testAFadeWithMainHeldInItsMiddleIsNotHeldLong() {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.duration = 0.2
        let stuck = CABasicAnimation(keyPath: "opacity")
        stuck.duration = 0.25
        defer { ViewAnimationLedger.forget(fade); ViewAnimationLedger.forget(stuck) }
        let now = CACurrentMediaTime()
        ViewAnimationLedger.started(stuck, at: now - 30)
        ViewAnimationLedger.started(fade, at: now - 11.2)
        HeldMain.shared.held(from: now - 11.1, to: now - 0.1)

        let held = AnimationCensus.heldLong(over: 10) ?? ""
        XCTAssertFalse(held.contains("opacity 0.20 s"), "a 0.2 s fade with main held 11 s in its middle tripped the bar: \(held)")
        XCTAssertTrue(held.contains("opacity 0.25 s"), "one open 30 s, 19 s of it with main answering, didn't: \(held)")
    }

    /// Every UI test fails on a hold the app writes to its holds file (`IdleGuard`, `IdleHolds`). One that starts
    /// twice and stops once, as the shelf's hidden navigation bar did (main run 46285674021), is written there by
    /// what the census loop calls each time it looks, so the UI test's guard names it and fails.
    func testOneHeldOpenIsWrittenWhereTheUITestsGuardFailsOnIt() throws {
        let path = NSTemporaryDirectory() + "idle-holds-\(UUID().uuidString).txt"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let holds = try XCTUnwrap(ViewAnimationLedger.HoldsFile.open(at: path))
        let animation = CABasicAnimation(keyPath: "position")
        animation.duration = 0.35
        defer { ViewAnimationLedger.forget(animation) }
        ViewAnimationLedger.started(animation)
        ViewAnimationLedger.started(animation)
        ViewAnimationLedger.stopped(animation)

        var last = ""
        var lastAt = CACurrentMediaTime()
        ViewAnimationLedger.reportHolds(over: 0, to: holds, last: &last, lastAt: &lastAt)

        let verdict = IdleHolds.verdict(file: try? String(contentsOfFile: path, encoding: .utf8))
        XCTAssertTrue(verdict.report.contains("held XCTest's idle wait")
                      && verdict.report.contains("position 0.35 s from nil to nil started 2 times, stopped 1"),
                      "the guard never named the animation held open: \(verdict.report)")
        XCTAssertFalse(verdict.passes, "the guard passed an app that held an animation open: \(verdict.report)")
    }

    /// The census loop's look, over `seconds`, written to a new holds file; XCTest's stops it was told of, and the guard's
    /// verdict on what was written.
    private func look(over seconds: CFTimeInterval) throws -> (told: Int, verdict: IdleHolds.Verdict) {
        let path = NSTemporaryDirectory() + "idle-holds-\(UUID().uuidString).txt"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let holds = try XCTUnwrap(ViewAnimationLedger.HoldsFile.open(at: path))
        var told = 0
        let tell = ViewAnimationLedger.tellXCTestOneStopped
        ViewAnimationLedger.tellXCTestOneStopped = { told += 1; return true }
        defer { ViewAnimationLedger.tellXCTestOneStopped = tell }
        var last = ""
        var lastAt = CACurrentMediaTime()
        ViewAnimationLedger.reportHolds(over: seconds, to: holds, last: &last, lastAt: &lastAt)
        return (told, IdleHolds.verdict(file: try? String(contentsOfFile: path, encoding: .utf8)))
    }

    /// An animation on `layer` that starts `starts` times and stops `stops` times, through the
    /// ledger's own seam, as the swizzles call it.
    private func animation(_ keyPath: String, _ duration: CFTimeInterval, on layer: CALayer, starts: Int, stops: Int) -> CAAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.duration = duration
        ViewAnimationLedger.added(animation, to: layer, key: keyPath)
        for _ in 0..<starts { ViewAnimationLedger.started(animation) }
        for _ in 0..<stops { ViewAnimationLedger.stopped(animation) }
        return animation
    }

    /// UIKit held a 0.2 s position animation open 14.3 s as a book opened at launch in main run 47661572439
    /// (ContentsCloseUITests, job 146122607326), and 10.9 s in run 47642802987, and the census could say only "on no
    /// layer": nothing named the view it had been on. One open whose layer is freed still names the views it was added
    /// on, however many adds come after it.
    func testAnOpenOneWhoseLayerIsFreedStillNamesItsViews() throws {
        var held: CAAnimation?
        autoreleasepool {
            let bar = LedgerProbeBar(frame: CGRect(x: 0, y: 0, width: 100, height: 32))
            let inner = UIView(frame: bar.bounds)
            bar.addSubview(inner)
            held = animation("position", 0.21, on: inner.layer, starts: 1, stops: 0)
        }
        let one = try XCTUnwrap(held)
        defer { ViewAnimationLedger.forget(one) }
        // The implicit transaction keeps a layer whose properties were set until it commits, so let it commit.
        spin(until: { ViewAnimationLedger.layer(of: one)?.layer == nil })
        XCTAssertNil(ViewAnimationLedger.layer(of: one)?.layer, "its layer is gone")
        // More adds than the ledger keeps before it drops those whose layer is gone, each on a layer then freed. The
        // animations are kept: a freed one's address, and so its place in the ledger, would go to the next.
        var after: [CAAnimation] = []
        for _ in 0..<4100 {
            autoreleasepool {
                let added = CABasicAnimation(keyPath: "opacity")
                ViewAnimationLedger.added(added, to: CALayer(), key: "opacity")
                after.append(added)
            }
        }
        defer { after.forEach(ViewAnimationLedger.forget) }
        let report = try XCTUnwrap(AnimationCensus.heldLong(over: 0), "it is held")
        let line = try XCTUnwrap(report.components(separatedBy: "; ").first { $0.contains("position 0.21 s") }, report)
        XCTAssertTrue(line.contains("UIView<LedgerProbeBar"), "it names the views it was on: \(line)")
        XCTAssertTrue(line.contains("is gone"), "and says its layer is gone: \(line)")
    }

    /// UIKit started one of its block animations twice, stopped it once and freed its layer, in the Search sheet in main
    /// runs 46643836298 and 46676547102 (gatefold#856): XCTest's count stayed one above none, and every tap after waited
    /// 60 s. The census loop tells XCTest of the stop it was owed, closes it, and writes it as put back, not held.
    func testOneUIKitStartedTwiceStoppedOnceAndFreedIsPutBackNotHeld() throws {
        let before = ViewAnimationLedger.count
        let balanced = ViewAnimationLedger.balanced
        var stranded: CAAnimation?
        autoreleasepool {
            let layer = CALayer()
            stranded = animation("effect.keyAmount", 0.38, on: layer, starts: 2, stops: 1)
        }
        let one = try XCTUnwrap(stranded)
        defer { ViewAnimationLedger.forget(one) }
        XCTAssertEqual(ViewAnimationLedger.count, before + 1, "two starts and one stop leave one, as in XCTest's count")
        XCTAssertNil(ViewAnimationLedger.layer(of: one)?.layer, "its layer is gone")

        let (told, verdict) = try look(over: 0)
        XCTAssertEqual(told, 1, "XCTest is told of the one stop it was owed")
        XCTAssertEqual(ViewAnimationLedger.count, before, "and the ledger's count is back where it was")
        XCTAssertEqual(open("effect.keyAmount", 0.38), 0, "it is closed")
        XCTAssertEqual(ViewAnimationLedger.balanced, balanced + 1, "the census can say one was put back")
        // The look reports every animation open in the ledger, and another test's own UIKit animation may still be open
        // as it looks (a scroll view's `opacity` in run 46727631480), so only this one's lines are read. That a put-back
        // line alone passes the guard is IdleHoldsTests' `aCountPutBackPassesAndIsNamed`.
        let held = verdict.report.split(separator: "\n").filter { $0.hasPrefix("held XCTest's idle wait: effect.keyAmount") }
        XCTAssertTrue(held.isEmpty, "a count put back is no hold: \(verdict.report)")
        XCTAssertTrue(verdict.report.contains("put it back: effect.keyAmount 0.38 s from nil to nil started 2 times, stopped 1"), verdict.report)
    }

    /// UIKit started one of its block animations twice and stopped it once, then took its layer off every window with
    /// the animation no longer on it: UIKit's `_UITouchPassthroughView` in a rotation, main run 47558707458 (job
    /// 145796534811, gatefold#1060), and the shelf's hidden navigation bar in main run 46285674021, whose 27 taps each
    /// waited 60 s. The layer lives, but nothing can stop the animation again, so the census loop puts it back, as one
    /// whose layer is gone.
    func testOneStrandedOnALiveLayerOffScreenAndNoLongerOnItIsPutBack() throws {
        let layer = CALayer()
        let one = animation("position", 0.31, on: layer, starts: 2, stops: 1)
        defer { ViewAnimationLedger.forget(one) }
        XCTAssertNil(layer.superlayer, "its layer is off any superlayer")
        XCTAssertNil(layer.animation(forKey: "position"), "and the animation is no longer on it")
        let (told, verdict) = try look(over: 0)
        XCTAssertEqual(told, 1, "XCTest is told of the one stop it was owed")
        XCTAssertEqual(open("position", 0.31), 0, "it is closed")
        let held = verdict.report.split(separator: "\n").filter { $0.hasPrefix("held XCTest's idle wait: position 0.31 s") }
        XCTAssertTrue(held.isEmpty, "a count put back is no hold: \(verdict.report)")
        XCTAssertTrue(verdict.report.contains("put it back: position 0.31 s from nil to nil started 2 times, stopped 1"),
                      verdict.report)
        XCTAssertTrue(verdict.report.contains("its layer (key position) off screen, the animation no longer on it"),
                      verdict.report)
        withExtendedLifetime(layer) {}
    }

    /// The same with its layer on screen stays a hold: one a window shows is the app's to look at.
    func testOneStrandedOnALayerOnScreenStaysAHold() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try XCTUnwrap(scene.windows.first)
        let layer = CALayer()
        layer.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
        window.layer.addSublayer(layer)
        defer { layer.removeFromSuperlayer() }
        let held = animation("position", 0.32, on: layer, starts: 2, stops: 1)
        defer { ViewAnimationLedger.forget(held) }
        let (told, verdict) = try look(over: 0)
        // UIKit can host a window's layer under one of its own, so the census looks for the window all the way up.
        let above = sequence(first: window.layer, next: \.superlayer).dropFirst().map { String(describing: type(of: $0)) }
        XCTAssertEqual(told, 0, "XCTest is told nothing (the window's layer is under \(above))")
        XCTAssertEqual(open("position", 0.32), 1, "it stays open")
        XCTAssertFalse(verdict.passes, "it holds the test: \(verdict.report)")
        XCTAssertTrue(verdict.report.contains("held XCTest's idle wait: position 0.32 s"), "it is the hold named: \(verdict.report)")
    }

    /// One still on its layer stays a hold, even with the layer off screen: something can still stop it (its layer may
    /// go back in a window), and if nothing does, every tap waits 60 s.
    func testOneStillOnItsLayerOffScreenStaysAHold() throws {
        let layer = CALayer()
        let added = CABasicAnimation(keyPath: "position")
        added.duration = 0.34
        layer.add(added, forKey: "position")
        // The layer keeps its own copy: that is the one a UIKit block's swizzles see.
        let onIt = try XCTUnwrap(layer.animation(forKey: "position"))
        ViewAnimationLedger.added(onIt, to: layer, key: "position")
        ViewAnimationLedger.started(onIt)
        ViewAnimationLedger.started(onIt)
        ViewAnimationLedger.stopped(onIt)
        defer { ViewAnimationLedger.forget(onIt) }
        let (told, verdict) = try look(over: 0)
        XCTAssertEqual(told, 0, "XCTest is told nothing")
        XCTAssertEqual(open("position", 0.34), 1, "it stays open")
        XCTAssertFalse(verdict.passes, "it holds the test: \(verdict.report)")
        XCTAssertTrue(verdict.report.contains("held XCTest's idle wait: position 0.34 s"), "it is the hold named: \(verdict.report)")
    }

    /// One that started once and never stopped, whose layer was then freed, can't be moving: a freed layer draws
    /// nothing, and it sends no stop. As a book opened at launch in main run 47661572439 (ContentsCloseUITests, job
    /// 146122607326) a 0.2 s position animation sat open 14.3 s that way and failed the test. The census loop tells
    /// XCTest of the stop it was owed, closes it, and writes it as put back, naming the views it was on: not a hold.
    func testOneThatNeverStoppedWhoseLayerIsFreedIsPutBackAndNamed() throws {
        var never: CAAnimation?
        autoreleasepool {
            let bar = LedgerProbeBar(frame: CGRect(x: 0, y: 0, width: 100, height: 32))
            let inner = UIView(frame: bar.bounds)
            bar.addSubview(inner)
            never = animation("opacity", 0.33, on: inner.layer, starts: 1, stops: 0)
        }
        let one = try XCTUnwrap(never)
        defer { ViewAnimationLedger.forget(one) }
        // The implicit transaction keeps a layer whose properties were set until it commits, so let it commit.
        spin(until: { ViewAnimationLedger.layer(of: one)?.layer == nil })
        XCTAssertNil(ViewAnimationLedger.layer(of: one)?.layer, "its layer is gone")
        // Counted after the spin: the host app's own animations may stop while it runs (run 47693060881).
        let before = ViewAnimationLedger.count
        let (told, verdict) = try look(over: 0)
        XCTAssertEqual(told, 1, "XCTest is told of the one stop it was owed")
        XCTAssertEqual(ViewAnimationLedger.count, before - 1, "and the ledger's count drops by it")
        XCTAssertEqual(open("opacity", 0.33), 0, "it is closed")
        let held = verdict.report.split(separator: "\n").filter { $0.hasPrefix("held XCTest's idle wait: opacity 0.33 s") }
        XCTAssertTrue(held.isEmpty, "a freed layer's animation is no hold: \(verdict.report)")
        let back = verdict.report.split(separator: "\n").first { $0.contains("put it back: opacity 0.33 s") }.map(String.init) ?? ""
        XCTAssertTrue(back.contains("started once, never stopped"), "it says it never stopped: \(verdict.report)")
        XCTAssertTrue(back.contains("on UIView<LedgerProbeBar"), "it names the views it was on: \(verdict.report)")
    }

    /// One that started once and never stopped, still on a layer that lives, may still be moving: it stays a hold.
    func testOneThatNeverStoppedStillOnALiveLayerStaysAHold() throws {
        let layer = CALayer()
        let added = CABasicAnimation(keyPath: "opacity")
        added.duration = 0.36
        layer.add(added, forKey: "opacity")
        let onIt = try XCTUnwrap(layer.animation(forKey: "opacity"))
        ViewAnimationLedger.added(onIt, to: layer, key: "opacity")
        ViewAnimationLedger.started(onIt)
        defer { ViewAnimationLedger.forget(onIt) }
        let (told, verdict) = try look(over: 0)
        XCTAssertEqual(told, 0, "XCTest is told nothing")
        XCTAssertEqual(open("opacity", 0.36), 1, "it stays open")
        XCTAssertFalse(verdict.passes, "it holds the test: \(verdict.report)")
        XCTAssertTrue(verdict.report.contains("held XCTest's idle wait: opacity 0.36 s"), "it is the hold named: \(verdict.report)")
        withExtendedLifetime(layer) {}
    }

    /// One the ledger saw start but never saw added to a layer isn't one whose layer is gone: the census can't say
    /// where it is, so it stays a hold, and says the ledger saw no add for it rather than a bare "on no layer".
    func testOneWithNoAddSeenStaysAHoldAndSaysSo() throws {
        let unseen = CABasicAnimation(keyPath: "bounds")
        unseen.duration = 0.39
        ViewAnimationLedger.started(unseen)
        defer { ViewAnimationLedger.forget(unseen) }
        let (told, verdict) = try look(over: 0)
        XCTAssertEqual(told, 0, "XCTest is told nothing")
        XCTAssertFalse(verdict.passes, "it holds the test: \(verdict.report)")
        let line = verdict.report.split(separator: "\n").first { $0.hasPrefix("held XCTest's idle wait: bounds 0.39 s") }.map(String.init) ?? ""
        XCTAssertTrue(line.contains("on no layer (the ledger saw no add for it)"), "it says why it can't place it: \(verdict.report)")
    }

    /// The 32 pt slide main run 47800162626 held as a book opened on the iPad: a 0.2 s additive position animation.
    private func slide(_ duration: CFTimeInterval) -> CABasicAnimation {
        let slide = CABasicAnimation(keyPath: "position")
        slide.fromValue = NSValue(cgPoint: CGPoint(x: 0, y: -32))
        slide.toValue = NSValue(cgPoint: .zero)
        slide.isAdditive = true
        slide.duration = duration
        return slide
    }

    /// An opacity animation `block` adds to a bar of its own, as the ledger's add swizzle sees it, and starts.
    private func sibling(_ duration: CFTimeInterval, of block: LedgerProbeBlock, on bar: UIView) throws -> CAAnimation {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.duration = duration
        fade.delegate = block
        bar.layer.add(fade, forKey: "opacity")
        let onBar = try XCTUnwrap(bar.layer.animation(forKey: "opacity"))
        ViewAnimationLedger.added(onBar, to: bar.layer, key: "opacity")
        ViewAnimationLedger.started(onBar, by: block)
        return onBar
    }

    /// UIKit started one copy of a block's animation and stopped another, and the ledger never saw the started one
    /// added: XCTest's count came back to none while the ledger held it open, and the test failed on a hold that held
    /// nothing (main runs 47800162626 and 47661572439, PR run 47642802987; XCTest's waits for idle 6.7 s at most). The
    /// stop from the same block, for the same key path and values, closes it, and the ledger says what it paired.
    func testAStopForAnotherCopyOfItsBlocksAnimationClosesTheOneWithNoAdd() throws {
        let block = LedgerProbeBlock()
        let bar = LedgerProbeBar(frame: CGRect(x: 0, y: 0, width: 100, height: 32))
        let fade = try sibling(0.24, of: block, on: bar)
        let started = slide(0.24)
        ViewAnimationLedger.started(started, by: block)
        defer { ViewAnimationLedger.forget(fade); ViewAnimationLedger.forget(started) }
        ViewAnimationLedger.stopped(fade, by: block)
        XCTAssertEqual(open("position", 0.24), 1, "it is open until a stop for it comes")

        let other = try XCTUnwrap(started.copy() as? CAAnimation)
        ViewAnimationLedger.stopped(other, by: block)
        XCTAssertEqual(open("position", 0.24), 0, "the stop for its other copy closed it")
        let (told, verdict) = try look(over: 3600)
        XCTAssertEqual(told, 0, "XCTest is told nothing: its own count already came back")
        XCTAssertTrue(verdict.passes, "a pair is no hold: \(verdict.report)")
        let line = verdict.report.split(separator: "\n").first { $0.contains("position 0.24 s") }.map(String.init) ?? ""
        XCTAssertTrue(line.hasPrefix("the app's ledger noted: started one copy and stopped another: position 0.24 s from"), line)
        XCTAssertTrue(line.contains("additive open"), line)
        XCTAssertTrue(line.contains("its block added opacity on LedgerProbeBar; paired and closed"), "it names the block's views: \(line)")
    }

    /// Two open ones of one block that a stop could equally take (two views in a block sliding alike): the stop closes
    /// neither, as either may be the one truly stranded, and the ledger says so. Both stay holds.
    func testAStopTwoOpenOnesCouldTakeClosesNeither() throws {
        let block = LedgerProbeBlock()
        let first = slide(0.25), second = slide(0.25)
        ViewAnimationLedger.started(first, by: block)
        ViewAnimationLedger.started(second, by: block)
        defer { ViewAnimationLedger.forget(first); ViewAnimationLedger.forget(second) }

        ViewAnimationLedger.stopped(try XCTUnwrap(first.copy() as? CAAnimation), by: block)
        XCTAssertEqual(open("position", 0.25), 2, "neither is closed")
        let (told, verdict) = try look(over: 0)
        XCTAssertEqual(told, 0, "XCTest is told nothing")
        XCTAssertFalse(verdict.passes, "they still hold the test: \(verdict.report)")
        XCTAssertTrue(verdict.report.contains("the app's ledger noted: a stop for a copy 2 open ones of its block could take: "
            + "position 0.25 s"), verdict.report)
        XCTAssertTrue(verdict.report.contains("closed none"), verdict.report)
        XCTAssertTrue(verdict.report.contains("held XCTest's idle wait: position 0.25 s"), verdict.report)
    }

    /// A stop from another block, or one that came through no block, pairs with nothing: the open one stays a hold.
    func testAStopFromAnotherBlockClosesNothing() throws {
        let block = LedgerProbeBlock(), other = LedgerProbeBlock()
        let started = slide(0.26)
        ViewAnimationLedger.started(started, by: block)
        defer { ViewAnimationLedger.forget(started) }
        ViewAnimationLedger.stopped(try XCTUnwrap(started.copy() as? CAAnimation), by: other)
        ViewAnimationLedger.stopped(try XCTUnwrap(started.copy() as? CAAnimation))
        XCTAssertEqual(open("position", 0.26), 1, "it stays open")
        let (_, verdict) = try look(over: 0)
        XCTAssertFalse(verdict.passes, "it holds the test: \(verdict.report)")
        XCTAssertFalse(verdict.report.contains("noted: started one copy and stopped another: position 0.26 s"), verdict.report)
        XCTAssertTrue(verdict.report.contains("held XCTest's idle wait: position 0.26 s"), verdict.report)
    }

    /// A hold on one the ledger never saw added names what else its block added, so the next sighting says which views
    /// its block moved.
    func testAHoldWithNoAddNamesItsBlocksViews() throws {
        let block = LedgerProbeBlock()
        let bar = LedgerProbeBar(frame: CGRect(x: 0, y: 0, width: 100, height: 32))
        let fade = try sibling(0.27, of: block, on: bar)
        let started = slide(0.27)
        ViewAnimationLedger.started(started, by: block)
        defer { ViewAnimationLedger.forget(fade); ViewAnimationLedger.forget(started) }
        let (_, verdict) = try look(over: 0)
        let line = verdict.report.split(separator: "\n").first { $0.hasPrefix("held XCTest's idle wait: position 0.27 s") }.map(String.init) ?? ""
        XCTAssertTrue(line.contains("on no layer (the ledger saw no add for it), its block added opacity on LedgerProbeBar"),
                      "it names its block's views: \(verdict.report)")
    }

    /// One stranded for less than the look's wait isn't put back yet: its own stop may still be on its way.
    func testOneStrandedForLessThanTheWaitIsLeftForNow() throws {
        var stranded: CAAnimation?
        autoreleasepool { stranded = animation("bounds", 0.37, on: CALayer(), starts: 2, stops: 1) }
        let one = try XCTUnwrap(stranded)
        defer { ViewAnimationLedger.forget(one) }
        let (told, _) = try look(over: 3600)
        XCTAssertEqual(told, 0, "XCTest is told nothing yet")
        XCTAssertEqual(open("bounds", 0.37), 1, "it is still open")
    }

    /// An app that held nothing still wrote its file, so the guard passes it.
    func testAnAppThatHeldNothingPassesTheGuard() throws {
        let path = NSTemporaryDirectory() + "idle-holds-\(UUID().uuidString).txt"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let holds = try XCTUnwrap(ViewAnimationLedger.HoldsFile.open(at: path))

        var last = ""
        var lastAt = CACurrentMediaTime()
        ViewAnimationLedger.reportHolds(over: 3600, to: holds, last: &last, lastAt: &lastAt)

        let verdict = IdleHolds.verdict(file: try? String(contentsOfFile: path, encoding: .utf8))
        XCTAssertTrue(verdict.passes, "nothing was held: \(verdict.report)")
    }
}

/// A view with a name of its own, for the ledger to name.
private final class LedgerProbeBar: UIView {}

/// A stand-in for a UIKit block's animation state, the delegate its animations start and stop through.
private final class LedgerProbeBlock: NSObject, CAAnimationDelegate {}
