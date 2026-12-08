import Foundation
import Testing
import UIKit
@testable import Gatefold

/// His tap on a book waiting open behind the shelf, with no page count to make (a book counted before), asked for the
/// chapter beside his page 600 ms after the tap: a web view, and so a page process launched, in the zoom that brings the
/// page up (1.29 to 1.81 s on CI's iPad, probe run 47985940163). It is asked for once the zoom is over: here the reader's
/// appearance (`viewDidAppear`), told 1.5 s after the tap. The book's pages are counted before, as a first read leaves them.
@MainActor @Suite(.serialized) struct TapChapterAtRestTests {
    @Test(.timeLimit(.minutes(8))) func aTappedBookWithNoCountAsksForTheChapterBesideItOnlyOnceTheZoomIsOver() async throws {
        let publication = try await HighlightTests.publication()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        let name = "tap-chapter"
        let app = AppModel(sync: FakeSyncService(), libraryRoot: URL.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)"))
        await app.library.merge([CloudBook(fastHash: name, name: "pride-and-prejudice.epub", title: "Pride and Prejudice")])
        let book = try #require(app.library.book(name))
        func shown(_ model: ReaderModel) throws -> ReaderHostController {
            let host = try #require(model.hostController)
            root.addChild(host)
            host.view.frame = root.view.bounds
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
            return host
        }

        // Counted before: an open lays out its page map, and every chapter in it is recorded, as a count would, so the
        // next open has no count to make. Counting them for real took 6.4 s of the unit run (48040215817).
        let first = ReaderModel(book: book, publication: publication, app: app)
        let firstHost = try shown(first)
        Task { await first.load() }
        let mapped = ContinuousClock.now + .seconds(120)
        while first.screenPages == nil, ContinuousClock.now < mapped { try await Task.sleep(for: .milliseconds(100)) }
        let laidOut = first.screenPages
        first.close()
        firstHost.willMove(toParent: nil)
        firstHost.view.removeFromSuperview()
        firstHost.removeFromParent()
        var map = try #require(laidOut, "the first open laid out its page map within 2 min")
        for href in map.uncounted { map.record(href: href, columns: 1) }
        first.pageStore.save(map)

        let model = ReaderModel(book: book, publication: publication, app: app)
        defer { model.close() }
        let host = try shown(model)

        // Behind the shelf: its first page, and nothing past it.
        model.warm()
        let deadline = ContinuousClock.now + .seconds(120)
        while !model.pageReady, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        try #require(model.pageReady, "the warm open reached its first page within 2 min")
        try await Task.sleep(for: .seconds(1))
        let before = host.chapterAsksForTest.count

        // His tap, and the zoom: the reader appears 1.5 s on.
        let tap = ContinuousClock.now
        model.activate()
        try await Task.sleep(for: .milliseconds(1500))
        let zoomEnded = ContinuousClock.now
        host.viewDidAppear(true)
        let inZoom = host.chapterAsksForTest.dropFirst(before).filter { $0 <= zoomEnded }
        func s(_ at: ContinuousClock.Instant) -> String { String(format: "%.2f", Double((at - tap) / .milliseconds(1)) / 1000) }
        print("TAPCHAPTER zoom: chapter asked \(inZoom.count) times, at \(inZoom.map(s)) s after the tap; count held \(host.countHeldForTest), counting \(host.countingForTest)")
        #expect(inZoom.isEmpty, "the chapter beside the page was asked for \(inZoom.count) times in the zoom")

        // At rest it is asked for.
        let rest = ContinuousClock.now + .seconds(20)
        while host.chapterAsksForTest.count == before, ContinuousClock.now < rest { try await Task.sleep(for: .milliseconds(100)) }
        let all = host.chapterAsksForTest.dropFirst(before)
        print("TAPCHAPTER at rest: chapter asked at \(all.map(s)) s after the tap")
        #expect(!all.isEmpty, "the chapter beside the page was never asked for after the tap")
    }
}
