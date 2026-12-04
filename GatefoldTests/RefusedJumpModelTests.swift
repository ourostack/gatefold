import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// A page whose jumps of his end as the test says (`RefusedJumps.Outcome`): taken, or never went.
@MainActor
final class RefusingPage: ReaderPage {
    var currentLocation: Locator?
    /// How each jump of his ends, in turn; taken once they run out.
    var outcomes: [RefusedJumps.Outcome] = []
    private(set) var paths: [RefusedJumpCounts.Path] = []
    private(set) var drops: [RefusedJumps.Drop] = []
    /// Reads of a match's words: a search's settle on its match.
    private(set) var wordReads = 0

    init(at location: Locator) { currentLocation = location }

    @discardableResult func go(to locator: Locator) async -> Bool {
        currentLocation = locator
        return true
    }
    func go(to link: ReadiumShared.Link) async {}
    func go(his locator: Locator, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        let outcome = next(path)
        if outcome.went { currentLocation = locator }
        return outcome
    }
    func go(his link: ReadiumShared.Link, path: RefusedJumpCounts.Path, limit: Duration) async -> RefusedJumps.Outcome {
        let outcome = next(path)
        if outcome.went { currentLocation = Locator(href: link.url(), mediaType: .xhtml, locations: .init(progression: 0)) }
        return outcome
    }
    func dropHeldJump(_ why: RefusedJumps.Drop) { drops.append(why) }
    /// The page shows words with nothing over it and nothing on its way; while false, `whenSettled` waits for `settle()`.
    var settled = true
    private var settleWaiters: [@MainActor () -> Void] = []
    func whenSettled(_ then: @escaping @MainActor () -> Void) {
        if settled { then() } else { settleWaiters.append(then) }
    }
    /// The earlier jump's chapter has come: the page shows its words.
    func settle() {
        settled = true
        let waiting = settleWaiters
        settleWaiters = []
        waiting.forEach { $0() }
    }
    private func next(_ path: RefusedJumpCounts.Path) -> RefusedJumps.Outcome {
        paths.append(path)
        return outcomes.isEmpty ? .taken : outcomes.removeFirst()
    }

    func visibleRange() async -> VisibleRange? {
        guard let here = currentLocation else { return nil }
        let start = here.locations.progression ?? 0
        return VisibleRange(href: here.href.string, start: start, end: min(1, start + 0.03), text: "words on the page")
    }
    func progression(of quote: String) async -> Double? {
        wordReads += 1
        return currentLocation?.locations.progression
    }
    func currentAnchor() async -> (ReadingAnchor, Locator)? {
        guard let here = currentLocation else { return nil }
        return (ReadingAnchor(href: here.href.string, progression: here.locations.progression ?? 0, text: "words on the page"), here)
    }
}

/// His jump that Readium never took is never a silent flash: the pill says so, as Back's does, and one more tap sends it
/// again. A jump that didn't go puts up no way back (he never left), and a search that didn't go never settles on a match.
@MainActor @Suite(.serialized) struct RefusedJumpModelTests {
    private struct Open {
        let model: ReaderModel
        let page: RefusingPage
        let publication: Publication
        let start: Locator
    }

    private func open() async throws -> Open {
        let sync = StubSync()
        await sync.setLibrary(.success([ReaderSyncTests.frankenstein]))
        await sync.setRemote(nil)
        let app = AppModel(sync: sync, libraryRoot: URL.temporaryDirectory.appending(path: "refused-jump-\(UUID().uuidString)"))
        await app.library.refresh()
        let publication = try await ReaderSyncTests.publication()
        let book = try #require(app.library.book(ReaderSyncTests.frankenstein.fastHash))
        let start = Locator(href: try #require(AnyURL(string: publication.readingOrder[10].url().string)), mediaType: .xhtml,
                            locations: .init(progression: 0.4, totalProgression: 0.30))
        let page = RefusingPage(at: start)
        let model = ReaderModel(book: book, publication: publication, app: app, page: page)
        await model.load()
        await model.locationDidChange(start)
        return Open(model: model, page: page, publication: publication, start: start)
    }

    /// Each of his jumps, as he makes it, and the path its count goes under.
    enum Jump: String, CaseIterable, Sendable { case scrubber, contents, link, highlight, search, bookmark }

    private func make(_ jump: Jump, _ o: Open) async throws {
        let target = o.publication.readingOrder[14]
        let place = Locator(href: try #require(AnyURL(string: target.url().string)), mediaType: .xhtml,
                            locations: .init(progression: 0.5, totalProgression: 0.6),
                            text: .init(highlight: "the words he wants"))
        switch jump {
        case .scrubber: await o.model.go(toProgression: 0.6, rememberBack: true)
        case .contents: await o.model.go(to: TOCEntry(id: 0, title: "Letter", level: 0, link: target, progression: 0.6))
        case .link: await o.model.follow(target)
        case .highlight: await o.model.go(to: place, rememberBack: true)
        case .search: await o.model.go(to: place, rememberBack: true, markingTheMatch: true)
        case .bookmark:
            let json = #"{"id":"\#(UUID().uuidString)","anchor":{"href":"\#(target.url().string)","progression":0.5},"title":"Letter","totalProgression":0.6,"created":0}"#
            await o.model.go(to: try JSONDecoder().decode(Bookmark.self, from: Data(json.utf8)))
        }
    }

    private func path(_ jump: Jump) -> RefusedJumpCounts.Path {
        switch jump {
        case .scrubber: .scrubber
        case .contents: .contents
        case .link: .link
        case .highlight: .highlight
        case .search: .search
        case .bookmark: .bookmark
        }
    }

    @Test(arguments: Jump.allCases)
    func aJumpOfHisGoesThroughTheHeldPathUnderItsOwnName(_ jump: Jump) async throws {
        let o = try await open()
        try await make(jump, o)
        #expect(o.page.paths == [path(jump)], "his \(jump) jump didn't go through the held path under its own name")
        #expect(!o.model.jumpGaveUp)
        o.model.close()
    }

    @Test(arguments: Jump.allCases)
    func aJumpStillRefusedAtItsLimitSaysSoAndOneMoreTapSendsItAgain(_ jump: Jump) async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        try await make(jump, o)
        #expect(o.model.jumpGaveUp, "his \(jump) jump that never went was a silent flash")
        #expect(o.model.pillUp, "the pill isn't up to say so")
        #expect(o.model.backLabel == "Couldn't get there. Try again")
        #expect(o.model.backLocator == nil, "a jump that never went put up a way back to the page he never left")
        await o.model.pillTapped()
        #expect(o.page.paths == [path(jump), path(jump)], "the pill's tap didn't send his \(jump) jump again")
        #expect(!o.model.jumpGaveUp, "the pill still says the jump didn't go after it went")
        o.model.close()
    }

    /// Given up on while an earlier jump's chapter still loads (a bare page, a spinner): the pill waits for a page of
    /// words, so it never says it gave up over a page still saying it is trying (after7, run 47337595533).
    @Test func aJumpThatGaveUpSaysSoOnlyOverAPageOfWords() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        o.page.settled = false
        try await make(.scrubber, o)
        #expect(!o.model.jumpGaveUp, "the pill said the jump didn't go over a page still loading")
        #expect(!o.model.pillUp)
        o.page.settle()
        #expect(o.model.jumpGaveUp, "the pill never said so once the page showed its words")
        #expect(o.model.backLabel == "Couldn't get there. Try again")
        await o.model.pillTapped()
        #expect(o.page.paths == [.scrubber, .scrubber], "the pill's tap didn't send the jump again")
        o.model.close()
    }

    /// A move of his before the page settles: the jump that gave up is no longer the one he wants, so no pill comes.
    @Test func aMoveOfHisBeforeThePageSettlesTakesTheGaveUpPillAway() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        o.page.settled = false
        try await make(.scrubber, o)
        o.model.userTurnedPage()
        o.page.settle()
        #expect(!o.model.jumpGaveUp, "the pill offered his old jump after he turned on")
        o.model.close()
    }

    /// The book closes before the page settles: nothing comes up after.
    @Test func theCloseBeforeThePageSettlesPutsUpNoPill() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        o.page.settled = false
        try await make(.scrubber, o)
        o.model.close()
        o.page.settle()
        #expect(!o.model.jumpGaveUp, "the pill came up on a closed book")
    }

    @Test func aJumpRefusedWithReadiumIdleSaysSoToo() async throws {
        let o = try await open()
        o.page.outcomes = [.refused]
        try await make(.scrubber, o)
        #expect(o.model.jumpGaveUp, "a jump Readium refused while idle was a silent flash")
        o.model.close()
    }

    @Test(arguments: [RefusedJumps.Outcome.replaced, .dropped(.hisMove), .dropped(.closed)])
    func aJumpReplacedOrDroppedSaysNothingAndPutsUpNoWayBack(_ outcome: RefusedJumps.Outcome) async throws {
        let o = try await open()
        o.page.outcomes = [outcome]
        try await make(.scrubber, o)
        #expect(!o.model.jumpGaveUp, "a jump his own newer move ended said it didn't go")
        #expect(o.model.backLocator == nil, "a jump that never went put up a way back")
        o.model.close()
    }

    @Test func aSearchThatNeverWentNeverSettlesOnItsMatch() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        try await make(.search, o)
        #expect(o.page.wordReads == 0, "a search that never went looked for its match on the page he never left")
        o.model.close()
    }

    @Test func aTurnOfHisAfterAJumpThatGaveUpTakesTheTryAgainAway() async throws {
        let o = try await open()
        o.page.outcomes = [.gaveUp]
        try await make(.scrubber, o)
        try #require(o.model.jumpGaveUp)
        o.model.userTurnedPage()
        #expect(!o.model.jumpGaveUp, "the pill still offers his old jump after he turned on")
        await o.model.pillTapped()
        #expect(o.page.paths == [.scrubber], "the old jump was sent after he turned on")
        o.model.close()
    }

    @Test func backDropsAJumpOfHisStillHeld() async throws {
        let o = try await open()
        try await make(.scrubber, o)
        try #require(o.model.backLocator != nil)
        await o.model.goBack()
        #expect(o.page.drops == [.hisMove], "Back left a held jump of his to land after it")
        o.model.close()
    }
}
