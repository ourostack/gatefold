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
    private let lateParagraphs = LaunchOptions.lateParagraphs

    private let httpClient = DefaultHTTPClient()
    private lazy var assetRetriever = AssetRetriever(httpClient: httpClient)
    private lazy var opener = PublicationOpener(
        parser: DefaultPublicationParser(
            httpClient: httpClient,
            assetRetriever: assetRetriever,
            pdfFactory: DefaultPDFDocumentFactory()
        ),
        onCreatePublication: { [lateLayout, lateParagraphs] _, container, _ in
            // Gatefold's own few lines of CSS in every chapter (see `BookStyle`).
            container = container.map { href, resource in
                guard BookStyle.applies(toPath: href.string) else { return resource }
                return resource.mapAsString { html in
                    let styled = BookStyle.inject(into: html)
                    guard BookOpener.lateLayoutArmed.withLock({ $0 }) else { return styled }
                    if let lateParagraphs { return BookStyle.layingOutParagraphsLate(styled, seconds: lateParagraphs) }
                    guard let lateLayout else { return styled }
                    return BookStyle.layingOutLate(styled, seconds: lateLayout)
                }
            }
        }
    )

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
