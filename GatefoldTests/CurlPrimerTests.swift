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
        CurlPrimer.place(in: holder, size: CGSize(width: 852, height: 393)) {}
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
}

@MainActor @Observable private final class SizeBox {
    var size = CGSize.zero
}

private struct SizedPrimer: View {
    let box: SizeBox
    var body: some View { CurlPrimer(size: box.size) {} }
}
