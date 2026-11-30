import Observation
import SwiftUI
import Testing
import UIKit
@testable import Gatefold

/// The curl is drawn once per process, under the first frame (`CurlPrimer`): both of a turn's draws, the leaf alone
/// and the leaf over a page beneath, at the size it was given, and never again; and it says when it has been drawn.
@MainActor @Suite(.serialized) struct CurlPrimerTests {
    @Test func itDrawsBothOfATurnsCurlsOncePerProcess() throws {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        #expect(CurlPrimer.view(size: .zero) == nil, "nothing is drawn before there is a size")
        #expect(!CurlPrimer.drawn, "a view with no size yet doesn't count as drawn")
        let size = CGSize(width: 393, height: 852)
        let view = try #require(CurlPrimer.view(size: size), "the first frame draws it")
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

    /// Never behind the live shelf: once the app's first frame is up, the shelf can be touched, and the curl's first
    /// build would hold it. The launch's primer draws only under that first frame; a reader opened later draws it.
    @Test func itNeverDrawsBehindTheLiveShelf() {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        // As this test's host app does (once only, whichever comes first).
        LaunchClock.firstFrame()
        #expect(LaunchClock.firstFrameShown)
        #expect(!CurlPrimer.mayDrawUnderTheShelf, "the shelf is live once the first frame is up")
        let holder = UIView()
        CurlPrimer.place(in: holder, size: CGSize(width: 393, height: 852), may: false) {}
        #expect(holder.subviews.isEmpty, "nothing drawn where it may not")
        #expect(!CurlPrimer.drawn, "so a reader opened later still draws it")
    }

    /// A book opened when the launch didn't draw it (a warm one off the shelf, or one opened from the welcome) draws
    /// it under its cover: the reader's own paper lies over it. A book open behind the shelf never does.
    @Test func aReaderDrawsItUnderItsCoverButNotWhileWarm() async throws {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        let size = CGSize(width: 393, height: 852)
        let warm = UIHostingController(rootView: CurlPrimerLayer(may: false))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = warm
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<10 { warm.view.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(!CurlPrimer.drawn, "a book warming behind the shelf doesn't draw it")
        let reader = UIHostingController(rootView: ReaderPrimed(paper: true))
        window.rootViewController = reader
        for _ in 0..<100 where !CurlPrimer.drawn {
            reader.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(CurlPrimer.drawn, "an opened reader draws it")
    }

    /// Turned before it has been drawn for its frames (a rotation, or a fold opened), it is taken away and drawn again
    /// at the new size where it may be; where it may not, the next reader draws it.
    @Test func aNewSizeBeforeItIsDrawnStartsItAgain() {
        let was = CurlPrimer.drawn
        defer { CurlPrimer.drawn = was }
        CurlPrimer.drawn = false
        let portrait = CGSize(width: 393, height: 852), landscape = CGSize(width: 852, height: 393)
        let holder = UIView()
        CurlPrimer.place(in: holder, size: portrait) {}
        CurlPrimer.place(in: holder, size: landscape) {}
        #expect(holder.subviews.count == 1)
        #expect(holder.subviews.first?.bounds.size == landscape, "drawn again at the new size")
        let shelf = UIView()
        CurlPrimer.drawn = false
        CurlPrimer.place(in: shelf, size: portrait) {}
        CurlPrimer.place(in: shelf, size: landscape, may: false) {}
        #expect(shelf.subviews.isEmpty, "taken away")
        #expect(!CurlPrimer.drawn, "and left for the next reader")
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
        CurlPrimer.turnBegan()
        #expect(calls == 1, "its owner hears it is done")
        #expect(view.subviews.isEmpty, "its curls are gone")
        try await Task.sleep(for: .milliseconds(200))
        #expect(calls == 1, "and hears it once")
        CurlPrimer.drawn = false
        CurlPrimer.turnBegan()
        #expect(CurlPrimer.view(size: size) == nil, "a turn before any primer leaves none to draw")
        view.removeFromSuperview()
    }
}

/// A reader's paper over its primer, as `ReaderScreen` lays them.
private struct ReaderPrimed: View {
    let paper: Bool
    var body: some View {
        ZStack {
            CurlPrimerLayer(may: true)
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
