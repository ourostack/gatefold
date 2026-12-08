import Foundation
import os
import GatefoldCore
import ReadiumShared
import ReadiumStreamer
import UIKit

/// Opens EPUB files with Readium.
@MainActor
final class BookOpener {
    static let shared = OwnLaunchWork.measure("book opener") { BookOpener() }

    /// UI tests only (`LaunchOptions.lateLayout`): set once his first turn has landed; chapters served after it lay
    /// out late. Read on Readium's thread as each chapter is served.
    nonisolated static let lateLayoutArmed = OSAllocatedUnfairLock(initialState: false)
    private let lateLayout = LaunchOptions.lateLayout
    /// UI tests only (`LaunchOptions.holdNextChapterSeconds`): each parsed book's second chapter in its reading order,
    /// and when the reader's first turn landed (`turnLanded`). Read on Readium's thread as each chapter is served.
    nonisolated static let nextChapterHold = OSAllocatedUnfairLock<(hrefs: Set<String>, landed: ContinuousClock.Instant?, held: Int)>(
        initialState: ([], nil, 0))
    /// UI tests only (`LaunchOptions.holdNextChapterLoads`): how many of the held chapter's requests are held.
    nonisolated private static let nextChapterHeldLoads = LaunchOptions.holdNextChapterLoads
    /// UI tests: set while the app reads a book's file itself (placing Contents, positions, a sentence, an anchor's
    /// place, search), not WebKit asking the navigator's server for it. A chapter hold lets these through: it stands for
    /// WebKit's requests, and in run 46896122712 Contents' placing read took the one held load before the jump.
    nonisolated static let appReading = TaskLocal(wrappedValue: false)
    /// UI tests only: the chapter a hold or a freeze stands still (`readingOrder[1]`'s href) and how many of its loads
    /// have stood still so far, read by the reader's `reader.stall` probe, so a test can tell its jump went into the stall.
    nonisolated static let stallForTest = OSAllocatedUnfairLock<(href: String?, held: Int)>(initialState: (nil, 0))
    /// A held chapter is served all the same this long after it was asked for, so nothing waits on it for good.
    nonisolated static let nextChapterHoldLimit = Duration.seconds(600)
    private let holdNextChapter = LaunchOptions.holdNextChapterSeconds
    /// UI tests only (`LaunchOptions.slowChapterSeconds`): set once the opened page shows; chapters asked for after it are
    /// served late. Read on Readium's thread as each chapter is served.
    nonisolated static let slowChaptersArmed = OSAllocatedUnfairLock(initialState: false)
    /// UI tests only: the chapters served late so far, and the jump probe's waits for the next one (`slowChapterHeld`).
    nonisolated private static let slowChapterHolds = OSAllocatedUnfairLock<(count: Int, waits: [Int: (after: Int, wait: CheckedContinuation<Void, Never>)], next: Int)>(initialState: (0, [:], 0))
    /// UI tests only: how many chapters have been served late so far.
    nonisolated static var slowChaptersHeld: Int { slowChapterHolds.withLock { $0.count } }
    /// UI tests only: returns once more than `count` chapters have been served late, or after `limit`: a held chapter is
    /// one Readium is loading for a jump, so it is busy until the chapter comes. True if one was.
    nonisolated static func slowChapterHeld(after count: Int, limit: Duration) async -> Bool {
        let id = slowChapterHolds.withLock { s -> Int in s.next += 1; return s.next }
        await withCheckedContinuation { (wait: CheckedContinuation<Void, Never>) in
            let now = slowChapterHolds.withLock { s -> Bool in
                if s.count > count { return true }
                s.waits[id] = (count, wait)
                return false
            }
            if now { wait.resume(); return }
            Task {
                try? await Task.sleep(for: limit)
                slowChapterHolds.withLock { $0.waits.removeValue(forKey: id) }?.wait.resume()
            }
        }
        return slowChaptersHeld > count
    }
    #if DEBUG
    /// Tests only: while held, each stylesheet WebKit asks of a book (`.css`) waits until `releaseStylesheets()`, or 60 s.
    /// A page laid out before its stylesheets came is laid out again once they do (run 47676665399).
    nonisolated private static let stylesheetHold = OSAllocatedUnfairLock<(on: Bool, asked: Int, waits: [CheckedContinuation<Void, Never>])>(
        initialState: (false, 0, []))
    /// Tests only: the stylesheets asked for from now on wait until `releaseStylesheets()`.
    nonisolated static func holdStylesheets() { stylesheetHold.withLock { $0.on = true; $0.asked = 0 } }
    /// Tests only: every held stylesheet is served, and none is held from now on.
    nonisolated static func releaseStylesheets() {
        let waits = stylesheetHold.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.on = false
            defer { s.waits = [] }
            return s.waits
        }
        waits.forEach { $0.resume() }
    }
    /// Tests only: how many stylesheets were held since `holdStylesheets()`.
    nonisolated static var stylesheetsHeld: Int { stylesheetHold.withLock { $0.asked } }
    nonisolated fileprivate static var holdsStylesheets: Bool { stylesheetHold.withLock { $0.on } }
    nonisolated fileprivate static func waitOutStylesheetHold(_ path: String) async {
        await withCheckedContinuation { (wait: CheckedContinuation<Void, Never>) in
            let held = stylesheetHold.withLock { s -> Bool in
                guard s.on else { return false }
                s.asked += 1
                s.waits.append(wait)
                return true
            }
            guard held else { wait.resume(); return }
            readerLog.notice("UI test: the stylesheet \(path, privacy: .public) is held")
            Task {
                try? await Task.sleep(for: .seconds(60))
                let late = stylesheetHold.withLock { s -> [CheckedContinuation<Void, Never>] in
                    defer { s.waits = [] }
                    return s.waits
                }
                late.forEach { $0.resume() }
            }
        }
    }
    #endif

    nonisolated private static func noteSlowChapterHeld() {
        let due = slowChapterHolds.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.count += 1
            let ids = s.waits.filter { $0.value.after < s.count }.map(\.key)
            return ids.compactMap { s.waits.removeValue(forKey: $0)?.wait }
        }
        due.forEach { $0.resume() }
    }
    private let slowChapter = LaunchOptions.slowChapterSeconds
    private let freezeNextChapter = LaunchOptions.freezeNextChapterLoads
    private let lateParagraphs = LaunchOptions.lateParagraphs
    private let launchLabel = LaunchOptions.launchLabelSuffix

    private let httpClient = OnFirstUseHTTPClient()
    /// Tests: whether Readium's HTTP client has been made.
    var httpClientIsMade: Bool { httpClient.isMade }
    private lazy var assetRetriever = AssetRetriever(httpClient: httpClient)
    private lazy var opener = PublicationOpener(
        parser: DefaultPublicationParser(
            httpClient: httpClient,
            assetRetriever: assetRetriever,
            pdfFactory: DefaultPDFDocumentFactory()
        ),
        onCreatePublication: { [lateLayout, lateParagraphs, holdNextChapter, slowChapter, freezeNextChapter, launchLabel] manifest, container, _ in
            if holdNextChapter != nil, manifest.readingOrder.count > 1 {
                let next = manifest.readingOrder[1].url().normalized.string
                BookOpener.nextChapterHold.withLock { _ = $0.hrefs.insert(next) }
                BookOpener.stallForTest.withLock { $0.href = next }
            }
            var frozenChapter: String?
            if let freezeNextChapter, manifest.readingOrder.count > 1 {
                let next = manifest.readingOrder[1].url().normalized
                frozenChapter = next.string
                BookOpener.stallForTest.withLock { $0.href = next.string }
                if let picture = AnyURL(string: FrozenPicture.name).flatMap({ next.resolve($0) }) {
                    container = CompositeContainer(container, SingleResourceContainer(resource: FrozenPicture(held: freezeNextChapter), at: picture))
                }
            }
            // Gatefold's own few lines of CSS in every chapter (see `BookStyle`).
            container = container.map { href, resource in
                #if DEBUG
                if href.string.hasSuffix(".css"), BookOpener.holdsStylesheets, !BookOpener.appReading.get() {
                    let path = href.string
                    return resource.mapAsString { css in
                        await BookOpener.waitOutStylesheetHold(path)
                        return css
                    }
                }
                #endif
                guard BookStyle.applies(toPath: href.string) else { return resource }
                let path = href.normalized.string
                return resource.mapAsString { html in
                    BookOpener.chapterAsked(launchLabel)
                    if let holdNextChapter { await BookOpener.waitOutNextChapterHold(path, seconds: holdNextChapter) }
                    if let slowChapter, !BookOpener.appReading.get(), BookOpener.slowChaptersArmed.withLock({ $0 }) {
                        readerLog.notice("UI test: \(path, privacy: .public) is served \(slowChapter, privacy: .public) s late")
                        BookOpener.noteSlowChapterHeld()
                        try? await Task.sleep(for: .seconds(slowChapter))
                    }
                    var styled = BookStyle.inject(into: html)
                    if path == frozenChapter { styled = FrozenPicture.shown(in: styled) }
                    guard BookOpener.lateLayoutArmed.withLock({ $0 }) else { return styled }
                    if let lateParagraphs { return BookStyle.layingOutParagraphsLate(styled, seconds: lateParagraphs) }
                    guard let lateLayout else { return styled }
                    return BookStyle.layingOutLate(styled, seconds: lateLayout)
                }
            }
        }
    )

    /// UI tests only: `path` is a held chapter's: waits until `seconds` after the first turn landed, or the hold's limit.
    nonisolated private static func waitOutNextChapterHold(_ path: String, seconds: Double) async {
        guard !appReading.get(), nextChapterHold.withLock({ hold -> Bool in
            guard hold.hrefs.contains(path) else { return false }
            hold.held += 1
            return nextChapterHeldLoads.map { hold.held <= $0 } ?? true
        }) else { return }
        stallForTest.withLock { $0.held += 1 }
        readerLog.notice("UI test: \(path, privacy: .public) is held until \(seconds, privacy: .public) s after the first turn lands")
        let asked = ContinuousClock.now
        func due() -> Bool {
            guard let landed = nextChapterHold.withLock({ $0.landed }) else { return false }
            return ContinuousClock.now - landed >= .seconds(seconds)
        }
        while !due(), ContinuousClock.now - asked < nextChapterHoldLimit {
            try? await Task.sleep(for: .milliseconds(100))
        }
        readerLog.notice("UI test: \(path, privacy: .public) served after \(String(describing: ContinuousClock.now - asked), privacy: .public) held")
    }

    /// When he last tapped a book open, until its first chapter was asked of the book.
    nonisolated private static let tap = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    /// He tapped a book open: the first chapter asked of a book after this is logged with its wait.
    nonisolated static func tapped() {
        tap.withLock { $0 = .now }
    }

    /// The open failed: no first chapter is coming for the tap.
    nonisolated static func forgetTap() {
        tap.withLock { $0 = nil }
    }

    /// A chapter was asked of the book (its document's request reached the navigator's server): the first after a tap
    /// is logged with the time since the tap, the wait a warm WebKit shortens.
    nonisolated static func chapterAsked(_ launchLabel: String) {
        guard let tapped = tap.withLock({ value -> ContinuousClock.Instant? in defer { value = nil }; return value }) else { return }
        let ms = (ContinuousClock.now - tapped).components
        let total = ms.seconds * 1_000 + ms.attoseconds / 1_000_000_000_000_000
        readerLog.notice("open: the first chapter was asked of the book \(total, privacy: .public) ms after the tap\(launchLabel, privacy: .public)")
    }

    /// UI tests only: the reader's first turn has landed; held chapters are served `holdNextChapterSeconds` after it.
    nonisolated static func turnLanded() {
        nextChapterHold.withLock { if $0.landed == nil { $0.landed = .now } }
    }

    enum OpenError: LocalizedError {
        case unreadable(String)
        case notAnEPUB

        var errorDescription: String? {
            switch self {
            // The detail is for the log; the reader gets words (`FriendlyError`).
            case .unreadable: FriendlyError.unreadable.message
            case .notAnEPUB: "Gatefold only reads EPUB books for now, and this one's something else."
            }
        }
    }

    /// A book opened ahead of its reader (the one being reopened at launch), handed to the first `open`.
    private var early: (url: URL, task: Task<Opened, Error>)?

    /// Readium's publication crossing from the opening task to the reader that asked: it is only ever
    /// used by one of them at a time.
    private struct Opened: @unchecked Sendable { let publication: Publication }

    /// Starts opening `url` now, before anything asks for it.
    func openEarly(_ url: URL) {
        early = (url, Task { Opened(publication: try await self.parse(url)) })
    }

    func open(_ url: URL) async throws -> Publication {
        if LaunchOptions.isUITest, let early, OwnLaunchWork.shared.earlyOpen == nil {
            OwnLaunchWork.shared.earlyOpen = early.url == url ? "taken \(url.lastPathComponent)"
                : "passed over \(early.url.lastPathComponent) for \(url.lastPathComponent)"
        }
        if let early, early.url == url {
            self.early = nil
            return try await early.task.value.publication
        }
        return try await parse(url)
    }

    private func parse(_ url: URL) async throws -> Publication {
        guard let fileURL = FileURL(url: url) else { throw OpenError.unreadable("The file is missing.") }
        // Readium 3 predates strict concurrency; its retriever and opener are only used from here.
        nonisolated(unsafe) let retriever = assetRetriever
        nonisolated(unsafe) let opener = opener
        let asset: Asset
        switch await retriever.retrieve(url: fileURL) {
        case let .success(a): asset = a
        case let .failure(error): throw OpenError.unreadable(error.localizedDescription)
        }
        switch await opener.open(asset: asset, allowUserInteraction: false, sender: nil) {
        case let .success(publication):
            guard publication.conforms(to: .epub) else { throw OpenError.notAnEPUB }
            return publication
        case let .failure(error):
            throw OpenError.unreadable(error.localizedDescription)
        }
    }

    struct Metadata {
        var title: String
        var author: String
        var cover: UIImage?
    }

    func metadata(of url: URL) async throws -> Metadata {
        nonisolated(unsafe) let publication = try await open(url)
        defer { publication.close() }
        let cover = try? await publication.cover().get()
        return Metadata(
            title: publication.metadata.title ?? url.deletingPathExtension().lastPathComponent,
            author: publication.metadata.authors.map(\.name).joined(separator: ", "),
            cover: cover
        )
    }
}

/// Readium's HTTP client, made the first time Readium asks for something over the network, which an EPUB on the device
/// never does. Made up front, its user agent and URL session held main 78 ms of CI's iPad's launch (probe run
/// 47801915042), before the first frame of a reopen. Made off main, it is given a user agent that doesn't ask
/// `UIDevice`.
final class OnFirstUseHTTPClient: HTTPClient, @unchecked Sendable {
    private let client = OSAllocatedUnfairLock<DefaultHTTPClient?>(uncheckedState: nil)
    /// Tests: whether the client has been made.
    var isMade: Bool { client.withLockUnchecked { $0 != nil } }

    func stream(request: any HTTPRequestConvertible,
                consume: @escaping (Data, Double?) -> HTTPResult<Void>) async -> HTTPResult<HTTPResponse> {
        let made = client.withLockUnchecked { client in
            if let client { return client }
            let new = DefaultHTTPClient(userAgent: Self.userAgent)
            client = new
            return new
        }
        return await made.stream(request: request, consume: consume)
    }

    /// `Gatefold/1.0 iOS/26.1`: the app and the system, as Readium's own names them.
    static var userAgent: String {
        let info = Bundle.main.infoDictionary
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(info?["CFBundleName"] as? String ?? "Gatefold")/\(info?["CFBundleShortVersionString"] as? String ?? "0") "
            + "iOS/\(version.majorVersion).\(version.minorVersion)"
    }
}

/// UI tests only (`LaunchOptions.freezeNextChapterLoads`): a picture in the first chapter past the cover that the server
/// holds for the first `held` asks, so each of those loads stands still after its document was answered: the page's
/// load event, which Readium's script waits on to say the spread has loaded, waits on every picture (gatefold#858). A
/// later ask, a fresh page's past the held ones, gets it at once. A held ask ends when WebKit stops it, or after 600 s.
final class FrozenPicture: Resource, @unchecked Sendable {
    static let name = "gatefold-frozen.svg"
    private static let asks = OSAllocatedUnfairLock(initialState: 0)
    private let held: Int
    private let data = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1\" height=\"1\"/>".utf8)

    init(held: Int) { self.held = held }

    /// The chapter with the picture at the end of its body. No `&` or `<` beyond the tag, so XHTML still parses.
    static func shown(in html: String) -> String {
        guard let body = html.range(of: "</body>", options: .caseInsensitive) else { return html }
        return html.replacingCharacters(in: body.lowerBound ..< body.lowerBound,
                                        with: "<img src=\"\(name)\" alt=\"\" width=\"1\" height=\"1\"/>")
    }

    var sourceURL: AbsoluteURL? { nil }
    func properties() async -> ReadResult<ResourceProperties> { .success(ResourceProperties()) }
    func estimatedLength() async -> ReadResult<UInt64?> { .success(UInt64(data.count)) }

    func stream(range: Range<UInt64>?, consume: @escaping (Data) -> Void) async -> ReadResult<Void> {
        let ask = Self.asks.withLock { $0 += 1; return $0 }
        if ask <= held {
            BookOpener.stallForTest.withLock { $0.held += 1 }
            readerLog.notice("UI test: the frozen chapter's picture is held, ask \(ask, privacy: .public) of \(self.held, privacy: .public) held")
            try? await Task.sleep(for: .seconds(600))
            readerLog.notice("UI test: the frozen chapter's picture, ask \(ask, privacy: .public), let go (cancelled \(Task.isCancelled, privacy: .public))")
        }
        let bytes = range.map { data.subdata(in: Int($0.lowerBound) ..< min(Int($0.upperBound), data.count)) } ?? data
        consume(bytes)
        return .success(())
    }
}
