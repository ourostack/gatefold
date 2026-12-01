import GatefoldCore
import Observation
import SwiftUI
import Testing
import UIKit
@testable import Gatefold

/// The curl is drawn once per process, unseen (`CurlPrimer`): both of a turn's draws, the leaf alone and the leaf over a
/// page beneath, at the size it was given, and never again; and it says when it has been drawn.
@MainActor @Suite(.serialized) struct CurlPrimerTests {
    @Test func itDrawsBothOfATurnsCurlsOncePerProcess() throws {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        #expect(CurlPrimer.view(size: .zero) == nil, "nothing is drawn before there is a size")
        #expect(!CurlPrimer.drawn, "a view with no size yet doesn't count as drawn")
        let size = CGSize(width: 393, height: 852)
        let view = try #require(CurlPrimer.view(size: size), "the first sized place draws it")
        #expect(view.bounds.size == size)
        #expect(!view.isUserInteractionEnabled, "it never takes a touch")
        #expect(view.accessibilityElementsHidden)
        #expect(view.subviews.count == 2, "the leaf alone, and the leaf over a page beneath")
        #expect(view.subviews.allSatisfy { $0.frame == view.bounds })
        #expect(CurlPrimer.view(size: size) == nil, "a process draws it once")
    }

    /// A first layout with no size leaves the holder empty; the first update with a size puts the curls in.
    @Test func aFirstLayoutWithNoSizeDrawsAtTheNextOne() {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        let holder = UIView()
        CurlPrimer.place(in: holder, size: .zero) {}
        #expect(holder.subviews.isEmpty)
        #expect(!CurlPrimer.drawn)
        CurlPrimer.place(in: holder, size: CGSize(width: 393, height: 852)) {}
        #expect(holder.subviews.count == 1, "drawn at the first size")
        #expect(CurlPrimer.drawn)
        CurlPrimer.place(in: holder, size: CGSize(width: 393, height: 852)) {}
        #expect(holder.subviews.count == 1, "and only once")
    }

    /// Hosted by SwiftUI, a first layout with no size draws nothing, and the update that brings a size draws it.
    @Test func swiftUIsFirstSizedUpdateDrawsIt() async throws {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        let box = SizeBox()
        let host = UIHostingController(rootView: SizedPrimer(box: box))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!CurlPrimer.drawn, "nothing drawn at no size")
        box.size = CGSize(width: 393, height: 852)
        for _ in 0..<100 where !CurlPrimer.drawn {
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(CurlPrimer.drawn, "drawn once SwiftUI gives it a size")
    }

    /// It says it has been drawn once it has been in a window for a few frames, not before, and only once.
    @Test func itSaysWhenItHasBeenDrawn() async throws {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        var calls = 0
        let size = CGSize(width: 393, height: 852)
        let view = try #require(CurlPrimer.view(size: size) { calls += 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(calls == 0, "not before it is on screen")
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.isHidden = false
        defer { window.isHidden = true }
        window.addSubview(view)
        for _ in 0..<250 where calls == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(calls == 1, "once it has been drawn")
        try await Task.sleep(for: .milliseconds(200))
        #expect(calls == 1, "and once only")
        view.removeFromSuperview()
    }

    /// Not under the app's first frame: drawn there it held the first frame's commit, 1,073 ms against 266 ms on CI's
    /// cold iPad (probe run 46537888504). A book warm behind the shelf draws it once its turn has come (the shelf quiet
    /// again after the web warm-up's turn), and only when its turns are curls.
    @Test func aWarmPageDrawsItOnlyOnItsTurnWithCurls() {
        #expect(!CurlPrimer.mayDrawBehindTheShelf(style: .curl, turnCome: false), "never before its turn")
        #expect(CurlPrimer.mayDrawBehindTheShelf(style: .curl, turnCome: true))
        for style in [PageTurnStyle.slide, .scroll, .fade] {
            #expect(!CurlPrimer.mayDrawBehindTheShelf(style: style, turnCome: true), "\(style) turns build no curl")
        }
    }

    /// Before its turn, a layer draws nothing and doesn't give up (its 5 s run from its turn); once its turn comes it
    /// draws.
    @Test func aLayerWaitsForItsTurnThenDraws() async throws {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        let size = CGSize(width: 393, height: 852)
        let turn = Gate()
        turn.open = false
        let host = UIHostingController(rootView: TurnPrimed(turn: turn))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<20 { host.view.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(primers(in: host.view) == 0, "nothing drawn before its turn")
        #expect(!CurlPrimer.drawn)
        turn.open = true
        var seen = 0
        for _ in 0..<100 where seen == 0 {
            host.view.layoutIfNeeded()
            seen = primers(in: host.view)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(seen == 1, "drawn once its turn has come")
        CurlPrimer.turnBegan(style: .curl)  // so its display link is done with before the test ends
    }

    /// Its give-up runs from its turn, not from its first appearance: a layer waiting longer than the give-up for its
    /// turn is still there, and one whose turn came with nothing to draw goes once the give-up has run.
    @Test func itGivesUpOnlyAfterItsTurn() async throws {
        let was = (CurlPrimer.drawn, CurlPrimerLayer.giveUp)
        defer { CurlPrimer.drawn = was.0; CurlPrimerLayer.giveUp = was.1 }
        CurlPrimer.drawn = false
        CurlPrimerLayer.giveUp = .milliseconds(200)
        let turn = Gate()
        turn.open = false
        // Nothing to draw: its gate stays shut, so only the give-up takes it away.
        let host = UIHostingController(rootView: GivingUp(turn: turn))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<20 { host.view.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(holders(in: host.view) == 1, "still waiting for its turn after twice its give-up")
        turn.open = true
        var left = 1
        for _ in 0..<50 where left > 0 {
            host.view.layoutIfNeeded()
            left = holders(in: host.view)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(left == 0, "gone once its give-up has run from its turn")
    }

    /// A book opened when the launch didn't draw it draws it under its cover: the reader's own paper lies over it. Where
    /// it may not (the cover lifted, or turns that aren't curls), it doesn't.
    @Test func aReaderDrawsItUnderItsCoverOnlyWhereItMay() async throws {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        let size = CGSize(width: 393, height: 852)
        let lifted = UIHostingController(rootView: CurlPrimerLayer(may: { false }))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = lifted
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<10 { lifted.view.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(primers(in: lifted.view) == 0, "nothing drawn where it may not")
        let reader = UIHostingController(rootView: ReaderPrimed(paper: true))
        window.rootViewController = reader
        var seen = 0
        for _ in 0..<100 where seen == 0 {
            reader.view.layoutIfNeeded()
            seen = primers(in: reader.view)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(seen == 1, "an opened reader draws it under its paper")
        CurlPrimer.turnBegan(style: .curl)  // so its display link is done with before the test ends
    }

    /// A reader draws it only while its cover is up, and only when its turns are curls.
    @Test func aReaderMayDrawItOnlyUnderItsCoverWithCurls() {
        #expect(CurlPrimer.mayDrawInReader(style: .curl, coverLifted: false))
        #expect(!CurlPrimer.mayDrawInReader(style: .curl, coverLifted: true), "never once the page can be touched")
        for style in [PageTurnStyle.slide, .scroll, .fade] {
            #expect(!CurlPrimer.mayDrawInReader(style: style, coverLifted: false), "\(style) turns build no curl")
        }
    }

    /// The gate is read as it draws, not when its owner's view was last built: a size that comes after the gate has
    /// closed, with nothing building the owner again, draws nothing.
    @Test func aSizeAfterTheGateClosesDrawsNothing() async throws {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        let gate = Gate()
        let host = UIHostingController(rootView: CurlPrimerLayer(may: { gate.open }))
        let window = UIWindow(frame: .zero)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        gate.open = false
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        for _ in 0..<20 { host.view.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(primers(in: host.view) == 0, "the gate closed before it had a size")
        #expect(!CurlPrimer.drawn)
    }

    /// Turned before it has been drawn for its frames (a rotation, or a fold opened), it is taken away and drawn again
    /// at the new size where it may be; where it may not, the next reader draws it.
    @Test func aNewSizeBeforeItIsDrawnStartsItAgain() {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        let portrait = CGSize(width: 393, height: 852), landscape = CGSize(width: 852, height: 393)
        let holder = UIView()
        CurlPrimer.place(in: holder, size: portrait, may: { true }) {}
        CurlPrimer.place(in: holder, size: landscape, may: { true }) {}
        #expect(holder.subviews.count == 1)
        #expect(holder.subviews.first?.bounds.size == landscape, "drawn again at the new size")
        let shelf = UIView()
        CurlPrimer.drawn = false
        var done = 0
        CurlPrimer.place(in: shelf, size: portrait, may: { true }) { done += 1 }
        CurlPrimer.place(in: shelf, size: landscape, may: { false }) { done += 1 }
        #expect(shelf.subviews.isEmpty, "taken away")
        #expect(!CurlPrimer.drawn, "and left for the next reader")
        #expect(done == 1, "its owner hears it is done, and takes its layer away")
    }

    /// A turn builds the curl itself: one that begins while the primer is drawing takes it away at once (two curls'
    /// first builds would hold the turn's frames), and none is drawn after it.
    @Test func aTurnTakesItAwayAndNoneComesAfter() async throws {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        var calls = 0
        let size = CGSize(width: 393, height: 852)
        let view = try #require(CurlPrimer.view(size: size) { calls += 1 })
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.isHidden = false
        defer { window.isHidden = true }
        window.addSubview(view)
        for style in [PageTurnStyle.slide, .scroll, .fade] { CurlPrimer.turnBegan(style: style) }
        #expect(calls == 0 && !view.subviews.isEmpty, "a slide, a scroll or a fade builds no curl, and leaves it be")
        CurlPrimer.turnBegan(style: .curl)
        #expect(calls == 1, "its owner hears it is done")
        #expect(view.subviews.isEmpty, "its curls are gone")
        try await Task.sleep(for: .milliseconds(200))
        #expect(calls == 1, "and hears it once")
        CurlPrimer.drawn = false
        CurlPrimer.turnBegan(style: .slide)
        #expect(!CurlPrimer.drawn, "a slide leaves it to draw")
        CurlPrimer.turnBegan(style: .curl)
        #expect(CurlPrimer.view(size: size) == nil, "a curl turn before any primer leaves none to draw")
        view.removeFromSuperview()
    }
}

/// How many primer holders (the layer's own view, drawn or not) are in `view`'s tree.
@MainActor private func holders(in view: UIView) -> Int {
    (view.accessibilityIdentifier == "curlPrimer.holder" ? 1 : 0) + view.subviews.reduce(0) { $0 + holders(in: $1) }
}

/// A layer whose turn comes but whose gate never opens: nothing to draw.
private struct GivingUp: View {
    let turn: Gate
    var body: some View { CurlPrimerLayer(turnCome: turn.open, may: { false }) }
}

/// How many primers are in `view`'s tree.
@MainActor private func primers(in view: UIView) -> Int {
    (String(describing: type(of: view)).contains("PrimerView") ? 1 : 0) + view.subviews.reduce(0) { $0 + primers(in: $1) }
}

/// A gate, observable so a hosted view that reads it in its body is built again when it changes.
@MainActor @Observable private final class Gate {
    var open = true
}

/// A primer waiting for its turn under a paper, as `WarmPage` lays it under the shelf.
private struct TurnPrimed: View {
    let turn: Gate
    var body: some View {
        ZStack {
            CurlPrimerLayer(turnCome: turn.open, may: { turn.open })
            Color.white
        }
    }
}

/// A reader's paper over its primer, as `ReaderScreen` lays them.
private struct ReaderPrimed: View {
    let paper: Bool
    var body: some View {
        ZStack {
            CurlPrimerLayer(may: { true })
            if paper { Color.white }
        }
    }
}

@MainActor @Observable private final class SizeBox {
    var size = CGSize.zero
}

private struct SizedPrimer: View {
    let box: SizeBox
    var body: some View { CurlPrimer(size: box.size) {} }
}
