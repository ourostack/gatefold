import SwiftUI
import Testing
import UIKit
@testable import Gatefold

/// A reader zooms from its cover only when the shelf shows most of that cover. With the cover out of view, UIKit's
/// zoom grew the reader out of the middle of the shelf (`-GatefoldOpenBook` onto a book below the fold, as Shortcuts'
/// Open Book does), so then it comes up without the zoom. The shelf learns what it shows from each cover's own
/// visibility events, never by reading layout on a timer.
@MainActor
@Suite(.serialized)
struct CoverZoomTests {
    /// Where each cover was last laid out, in the window, as the shelf's own test probe reports it.
    @MainActor
    private final class Frames {
        var byBook: [String: CGRect] = [:]
    }

    private struct Shelf: View {
        let frames: Frames
        @Namespace private var covers
        var body: some View {
            LibraryView(namespace: covers) { _ in }
                .environment(\.coverFrameForTest) { id, frame in frames.byBook[id] = frame }
        }
    }

    private struct Hosted {
        let app: AppModel
        let window: UIWindow
        let scroll: UIScrollView
        let ids: [String]
        let frames: Frames
    }

    /// A shelf of 30 synthetic Cloud books in a phone-sized window.
    private func shelf() async throws -> Hosted {
        LibraryView.startedEmptyRead = { false }
        let sync = StubSync()
        let books = (1...30).map { n in
            CloudBook(fastHash: String(format: "%032x", n), name: "book-\(n).epub", title: "Book \(n)", authors: "Synthetic")
        }
        await sync.setLibrary(.success(books))
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "cover-zoom-\(UUID().uuidString)"))
        await app.library.refresh()
        let frames = Frames()
        let host = UIHostingController(rootView: Shelf(frames: frames).environment(app))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        window.rootViewController = host
        window.makeKeyAndVisible()
        var scroll: UIScrollView?
        for _ in 0..<40 where scroll == nil {
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            scroll = Self.scrollViews(in: host.view).max { $0.contentSize.height < $1.contentSize.height }
            if let s = scroll, s.contentSize.height <= s.bounds.height { scroll = nil }
        }
        return Hosted(app: app, window: window, scroll: try #require(scroll, "the shelf never scrolled"),
                      ids: app.library.allBooks.map(\.id), frames: frames)
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] } ?? [] + view.subviews.flatMap { scrollViews(in: $0) }
    }

    /// Waits a few frames for SwiftUI to tell the covers what they show.
    private func settle(_ h: Hosted) async throws {
        for _ in 0..<6 {
            h.window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Each cover's frame, by book, in the scroll view's content (where scrolling doesn't move it).
    private func coverFrames(_ h: Hosted) -> [String: CGRect] {
        h.frames.byBook.mapValues { h.scroll.convert($0, from: h.window) }
    }

    @Test func onlyACoverInViewIsZoomedFrom() async throws {
        let h = try await shelf()
        defer { h.window.isHidden = true }
        try await settle(h)
        let first = try #require(h.ids.first), last = try #require(h.ids.last)
        #expect(h.app.zoomsFromCover(first), "the first cover is in view, but a reader opened for it wouldn't zoom from it")
        #expect(!h.app.zoomsFromCover(last), "the last cover is below the fold, but a reader opened for it would zoom from it")

        // Scrolled to the end, the first cover is gone and the last is in view.
        h.scroll.setContentOffset(CGPoint(x: 0, y: h.scroll.contentSize.height - h.scroll.bounds.height), animated: false)
        try await settle(h)
        #expect(!h.app.zoomsFromCover(first), "the first cover scrolled out of view, but would still be zoomed from")
        #expect(h.app.zoomsFromCover(last), "the last cover scrolled into view, but wouldn't be zoomed from")
    }

    /// A cover mostly hidden under the shelf's top edge doesn't count; one mostly in view does.
    @Test func aCoverMostlyUnderTheTopEdgeIsNotInView() async throws {
        let h = try await shelf()
        defer { h.window.isHidden = true }
        try await settle(h)
        let frames = coverFrames(h)
        #expect(frames.count > 3, "the test found \(frames.count) covers through the shelf's probe")
        // A cover in the grid's second row: scrolling puts its top edge where we want it.
        let rows = Set(frames.values.map { ($0.minY * 2).rounded() / 2 }).sorted()
        let row = try #require(rows.dropFirst().first, "the grid has no second row")
        let id = try #require(frames.first { ($0.value.minY * 2).rounded() / 2 == row }?.key)
        let cover = try #require(frames[id])
        let top = h.scroll.adjustedContentInset.top

        // 70% of it above the top edge: out of view.
        h.scroll.setContentOffset(CGPoint(x: 0, y: cover.minY + cover.height * 0.7 - top), animated: false)
        try await settle(h)
        #expect(!h.app.zoomsFromCover(id), "a cover 70% hidden under the top edge still counts as in view")

        // 30% of it above the top edge: in view.
        h.scroll.setContentOffset(CGPoint(x: 0, y: cover.minY + cover.height * 0.3 - top), animated: false)
        try await settle(h)
        #expect(h.app.zoomsFromCover(id), "a cover 30% hidden under the top edge doesn't count as in view")
    }

    /// The same at the bottom edge: a cover mostly below it doesn't count; one mostly above it does.
    @Test func aCoverMostlyBelowTheBottomEdgeIsNotInView() async throws {
        let h = try await shelf()
        defer { h.window.isHidden = true }
        try await settle(h)
        // At the end of the shelf, the last row's covers are laid out and in view, so their frames are current.
        h.scroll.setContentOffset(CGPoint(x: 0, y: h.scroll.contentSize.height - h.scroll.bounds.height), animated: false)
        try await settle(h)
        let frames = coverFrames(h).filter { h.app.zoomsFromCover($0.key) }
        let (id, cover) = try #require(frames.max { $0.value.minY < $1.value.minY }, "no cover in view at the shelf's end")
        let visible = h.scroll.bounds.height - h.scroll.adjustedContentInset.bottom

        // 70% of it below the bottom edge: out of view.
        h.scroll.setContentOffset(CGPoint(x: 0, y: cover.minY + cover.height * 0.3 - visible), animated: false)
        try await settle(h)
        #expect(!h.app.zoomsFromCover(id), "a cover 70% hidden below the bottom edge still counts as in view")

        // 30% of it below the bottom edge: in view.
        h.scroll.setContentOffset(CGPoint(x: 0, y: cover.minY + cover.height * 0.7 - visible), animated: false)
        try await settle(h)
        #expect(h.app.zoomsFromCover(id), "a cover 30% hidden below the bottom edge doesn't count as in view")
    }
}
