import Foundation
import os
import GatefoldCore
import ReadiumShared
import ReadiumStreamer
import UIKit

/// Opens EPUB files with Readium.
@MainActor
final class BookOpener {
    static let shared = BookOpener()

    /// UI tests only (`LaunchOptions.lateLayout`): set once his first turn has landed; chapters served after it lay
    /// out late. Read on Readium's thread as each chapter is served.
    nonisolated static let lateLayoutArmed = OSAllocatedUnfairLock(initialState: false)
    private let lateLayout = LaunchOptions.lateLayout
    /// UI tests only (`LaunchOptions.holdNextChapterSeconds`): each parsed book's second chapter in its reading order,
    /// and when the reader's first turn landed (`turnLanded`). Read on Readium's thread as each chapter is served.
    nonisolated static let nextChapterHold = OSAllocatedUnfairLock<(hrefs: Set<String>, landed: ContinuousClock.Instant?)>(
        initialState: ([], nil))
    /// A held chapter is served all the same this long after it was asked for, so nothing waits on it for good.
    nonisolated static let nextChapterHoldLimit = Duration.seconds(600)
    private let holdNextChapter = LaunchOptions.holdNextChapterSeconds
    private let lateParagraphs = LaunchOptions.lateParagraphs
    /// UI tests only (`LaunchOptions.stallChapter`): each parsed book's second chapter in its reading order, and
    /// whether the reader has loaded a stalled spread again (`stalledSpreadReloaded`). Read on Readium's thread as each
    /// chapter is served.
    nonisolated static let chapterStall = OSAllocatedUnfairLock<(hrefs: Set<String>, reloaded: Bool)>(initialState: ([], false))
    /// A stalled chapter's read is served all the same this long after it began, so nothing waits on it for good.
    nonisolated static let stalledChapterLimit = Duration.seconds(600)
    private let stallChapter = LaunchOptions.stallChapter

    private let httpClient = DefaultHTTPClient()
    private lazy var assetRetriever = AssetRetriever(httpClient: httpClient)
    private lazy var opener = PublicationOpener(
        parser: DefaultPublicationParser(
            httpClient: httpClient,
            assetRetriever: assetRetriever,
            pdfFactory: DefaultPDFDocumentFactory()
        ),
        onCreatePublication: { [lateLayout, lateParagraphs, holdNextChapter, stallChapter] manifest, container, _ in
            if holdNextChapter != nil, manifest.readingOrder.count > 1 {
                let next = manifest.readingOrder[1].url().normalized.string
                BookOpener.nextChapterHold.withLock { _ = $0.hrefs.insert(next) }
            }
            if stallChapter, manifest.readingOrder.count > 1 {
                let next = manifest.readingOrder[1].url().normalized.string
                BookOpener.chapterStall.withLock { _ = $0.hrefs.insert(next) }
            }
            // Gatefold's own few lines of CSS in every chapter (see `BookStyle`).
            container = container.map { href, resource in
                guard BookStyle.applies(toPath: href.string) else { return resource }
                let path = href.normalized.string
                return resource.mapAsString { html in
                    if let holdNextChapter { await BookOpener.waitOutNextChapterHold(path, seconds: holdNextChapter) }
                    if stallChapter { await BookOpener.stallIfAsked(path) }
                    let styled = BookStyle.inject(into: html)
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
        guard nextChapterHold.withLock({ $0.hrefs.contains(path) }) else { return }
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

    /// UI tests only: the reader's first turn has landed; held chapters are served `holdNextChapterSeconds` after it.
    nonisolated static func turnLanded() {
        nextChapterHold.withLock { if $0.landed == nil { $0.landed = .now } }
    }

    /// UI tests only: `path` is the stalled chapter's, read before the reader loaded a stalled spread again: held
    /// until the limit. Reads begun after a reload are served at once.
    nonisolated private static func stallIfAsked(_ path: String) async {
        guard chapterStall.withLock({ $0.hrefs.contains(path) && !$0.reloaded }) else { return }
        readerLog.notice("UI test: \(path, privacy: .public) stalls until a reload (gatefold#94)")
        let began = ContinuousClock.now
        // A reload doesn't end a held read (Readium's resource runs it in a task of its own, which nothing cancels): it
        // waits out the limit. Cancelled all the same, it ends here, where a sleep would return at once, over and over.
        while ContinuousClock.now - began < stalledChapterLimit, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
        }
        readerLog.notice("UI test: \(path, privacy: .public) served after its stall's limit")
    }

    /// UI tests only: the reader has loaded a stalled spread again; reads of the stalled chapter from now on are served.
    nonisolated static func stalledSpreadReloaded() {
        chapterStall.withLock { $0.reloaded = true }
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
