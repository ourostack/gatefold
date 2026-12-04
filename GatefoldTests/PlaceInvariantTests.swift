import Foundation
import GatefoldCore
import ReadiumShared
import Testing
@testable import Gatefold

/// The saved place moves only on a deliberate turn or a jump he chose, and every jump that is not a
/// turn can be undone with one tap, without opening the controls (build 20: "fucked my location with
/// accidental navigation").
@MainActor @Suite(.serialized) struct PlaceInvariantTests {
    private typealias S = ReaderSyncTests
    private var bookID: String { S.frankenstein.fastHash }

    private func saved(_ f: S.Fixture) -> String? { f.app.library.book(bookID)?.locatorJSON }

    /// Waits while `waiting` holds, for a place write or a step of the page the test expects. A write passes through
    /// real awaits (its own wait, the mapper's position), so how many yields it takes depends on the machine: one
    /// took 49 to 166 on a Mac, and a bare 200 failed 4 runs in 50 there, as on CI's Duo (merge_group run
    /// 44152627391: "no place kept"). Yields first, as before, then 5 ms beats, up to 600 looks in all.
    private func waitWhile(_ waiting: () -> Bool) async {
        for look in 0..<600 where waiting() {
            if look < 200 { await Task.yield() } else { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    /// A contents entry inside its file, once the open has placed it there. The open places its chapters in a
    /// task of its own that reads each file, so on a busy machine the test can reach its jump first; a jump
    /// to an entry not yet placed keeps nothing on leaving, by design (gatefold#254), and the test failed
    /// for that, not for the code it checks (CI run 43835558803).
    private func placedEntry(_ f: S.Fixture) async throws -> TOCEntry {
        for _ in 0..<500 where !f.model.toc.contains(where: { $0.placedInFile }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(f.model.toc.last(where: { $0.placedInFile && $0.progression > 0.3 && $0.link.url().fragment != nil }),
                            "the open placed no chapter inside its file")
    }

    /// A first open with nothing ahead in the Cloud shows the book's own page. When the InkPad's place
    /// turns up later (the app coming back to the foreground), it is offered, never landed on: build 20
    /// moved the page and the saved place under him while he read.
    @Test func aCloudPlaceFoundAfterThePageShowsIsOfferedNotLanded() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.02)
        await f.model.load()
        #expect(f.model.pageReady)
        let shown = try #require(f.page.currentLocation)
        let jumpsBefore = f.page.jumps.count
        let placeBefore = saved(f)

        // The InkPad reads on; the app comes back to the foreground and asks again.
        await f.sync.setRemote(try await S.inkPadPlace(f.publication, f.mapper, index: 12, percent: 40))
        await f.model.checkRemote()
        try await Task.sleep(for: .milliseconds(300))

        #expect(f.page.jumps.count == jumpsBefore, "the page jumped to the Cloud place without being asked")
        #expect(f.page.currentLocation?.href == shown.href, "the page he was reading moved")
        #expect(saved(f) == placeBefore, "the saved place moved without a turn or a chosen jump")
        #expect(f.model.suggestion != nil, "the Cloud place is offered instead")
        f.model.close()
    }

    /// A Cloud reply slower than the cover's patience: the page shows first (`forceReady`), he reads it
    /// without turning, and then the reply comes. It is offered; the page he is reading stays.
    @Test func aLateCloudReplyNeverMovesThePageHeIsReading() async throws {
        let f = try await S.make(remote: { pub, mapper in try await S.inkPadPlace(pub, mapper, index: 12, percent: 40) },
                                 book: { $0.remote = ReadingPosition(cfi: nil, totalProgression: 0.40, updated: Date(), source: .pocketBookNative) })
        await f.sync.setRemoteDelay(.milliseconds(1500))
        let loading = Task { await f.model.load() }
        for _ in 0..<200 where await f.sync.remoteReads == 0 { try await Task.sleep(for: .milliseconds(25)) }
        f.model.forceReady()
        for _ in 0..<200 where !f.model.pageReady { try await Task.sleep(for: .milliseconds(25)) }
        #expect(f.model.pageReady, "the page is showing while the Cloud is still answering")
        let reading = try #require(f.page.currentLocation)
        await loading.value
        #expect(f.page.jumps.isEmpty, "the late reply moved the page he was reading")
        #expect(f.page.currentLocation?.href == reading.href)
        #expect(saved(f) == nil, "the place was saved without a move of his")
        #expect(f.model.suggestion != nil, "the InkPad's place is offered instead")
        f.model.close()
    }

    /// A first open whose shelf still holds an older listing (no Cloud place ahead on the record): the
    /// cover isn't held for a landing, and the InkPad's place, found only by the reader's own fetch, is
    /// offered, never jumped to (integrator ruling on #46: the slip is the fallback here).
    @Test func aFirstOpenFromAnOldListingOffersTheInkPadsPlace() async throws {
        let f = try await S.make(remote: { pub, mapper in try await S.inkPadPlace(pub, mapper, index: 12, percent: 40) },
                                 listed: false)
        await f.model.load()
        #expect(f.model.pageReady)
        #expect(f.page.jumps.isEmpty, "the page jumped to a Cloud place he didn't choose")
        #expect(saved(f) == nil, "the place was saved without a move of his")
        #expect(f.model.suggestion != nil, "the InkPad's place is offered instead")
        f.model.close()
    }

    /// A book he has read here, read further on the InkPad: reopened, it shows his own page and offers
    /// the InkPad's. Never lands on it (integrator ruling on #46: build 20 lost his place this way).
    @Test func aReopenedBookOffersTheInkPadsFurtherPlaceAndNeverLands() async throws {
        let pub = try await S.publication()
        let early = try #require(await S.locate(pub, 0.05))
        let json = try #require(try early.jsonString())
        let f = try await S.make(remote: { pub, mapper in try await S.inkPadPlace(pub, mapper, index: 12, percent: 40) },
                                 book: { $0.locatorJSON = json; $0.totalProgression = 0.05; $0.lastOpened = Date().addingTimeInterval(-3600) })
        await f.model.load()
        #expect(f.model.pageReady)
        #expect(f.page.jumps.isEmpty, "a reopened book jumped to the Cloud's place")
        #expect(f.page.currentLocation?.href == early.href, "his own page isn't the one showing")
        #expect(f.model.suggestion != nil, "the InkPad's further place is offered instead")
        f.model.close()
    }

    /// Landing on the InkPad's place at a first open is a jump he didn't choose: the way back is on
    /// screen without the controls.
    @Test func theFirstOpenLandingCanBeUndone() async throws {
        let f = try await S.make(remote: { pub, mapper in try await S.inkPadPlace(pub, mapper, index: 12, percent: 40) })
        await f.model.load()
        #expect(!f.page.jumps.isEmpty, "the first open lands on the InkPad's place")
        #expect(f.model.backLocator != nil, "the Cloud landing has no way back")
        #expect(f.model.showJumpBack, "the way back needs the controls opened first")
        f.model.close()
    }

    enum Jump: String, CaseIterable, Sendable { case contents, link, highlight, bookmark, scrubber }

    /// Every jump that is not a turn shows the way back without the controls.
    @Test(arguments: Jump.allCases) func everyJumpShowsTheWayBackWithoutTheControls(_ jump: Jump) async throws {
        // Judged in reads: a contents jump inside its file reads for its place, and each beat only yields.
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        let start = try #require(f.page.currentLocation)
        await f.model.locationDidChange(start)
        #expect(!f.model.chromeVisible)
        switch jump {
        case .contents:
            let entry = try #require(f.model.toc.last(where: { $0.progression > 0.3 }))
            await f.model.go(to: entry)
        case .link:
            await f.model.follow(f.publication.readingOrder[14])
        case .highlight:
            let far = try #require(await S.locate(f.publication, 0.6))
            await f.model.go(to: far, rememberBack: true)
        case .bookmark:
            var marks = BookmarkList()
            let far = ReadingAnchor(href: f.publication.readingOrder[14].url().string, progression: 0, text: nil)
            _ = marks.toggle(at: far, visible: VisibleRange(href: far.href, start: 0, end: 0.03, text: nil), title: "a mark", totalProgression: 0.6)
            await f.model.go(to: try #require(marks.items.first))
        case .scrubber:
            await f.model.go(toProgression: 0.7, rememberBack: true)
        }
        #expect(f.model.backLocator != nil, "\(jump): no way back")
        #expect(f.model.showJumpBack, "\(jump): the way back is only in the controls")
        f.model.close()
    }

    /// A contents entry partway through its file lands on its own page, and that page is the place kept:
    /// never the file's first page, which a web view still laying out opens instead (gatefold#166: "Chapter
    /// XL", 0.80 into its file, was kept at the file's start, an earlier chapter).
    /// Also when the file's layout is still settling as it is first read (CI run 42852464361: one read
    /// gave 0 for a place 0.79 into the file, and the jump kept the file's start).
    @Test(arguments: [false, true]) func aContentsJumpLandsOnTheChapterInsideItsFile(settling: Bool) async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        f.page.fragmentAt[fragment] = 0.6
        if settling { f.page.fragmentFirstReads = [0] }

        await f.model.go(to: entry)
        // The write runs in its own task after the report: waited on as an event, counted.
        await waitWhile { (saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.progression ?? 0) < 0.5 }

        let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "the jump kept no place")
        #expect(ContentsIndex.sameResource(kept.href.string, fileStart.href.string), "the place is in another file")
        #expect((kept.locations.progression ?? 0) > 0.5, "the place kept is the file's start, not the chapter he chose")
        #expect((f.page.currentLocation?.locations.progression ?? 0) > 0.5, "the page stayed on the file's start")
        #expect(f.model.showJumpBack, "the jump has no way back")
        f.model.close()
    }

    /// A contents entry partway through its file whose page is already on screen when its place is read, while
    /// Readium still names the file's first page: the place kept is the page shown, never the file's start (main
    /// run 46178410452, ipad-place-loading: "Chapter XXX" landed on screen at 0.42308 of its file and was kept
    /// at 0.00000; 2 of 112 such landings in five runs' logs). `reportCatchesUp`: Readium's report names the page
    /// a few beats on (that run's came 270 ms after the page), and nothing is sent; otherwise the report never
    /// comes, and the jump is sent to the chapter's place, where Readium names it.
    /// The beats are counted from Readium's report of the file's start, as that run's were: other jumps' beats
    /// (the veil's watch) run while the jump is held, and a catch-up counted from them came before the file's
    /// start, which then stood as the last report (unit run 46255968926).
    @Test(arguments: [true, false]) func aContentsJumpAlreadyOnItsPageKeepsThatPageNotTheReportedFileStart(reportCatchesUp: Bool) async throws {
        // Called on each beat; true once Readium's report has caught up.
        nonisolated(unsafe) var catchUp: (() -> Bool)?
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            if let caught = catchUp, caught() { catchUp = nil }
            await Task.yield()
        })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        f.page.fragmentAt[fragment] = 0.6
        // A jump sent there lands on the page that holds the place, as Readium's does.
        f.page.pageStartsBefore = 0
        // Readium placed the fragment as the file loaded: its page is on screen, but its report is the file's start.
        f.page.holdsLinkJumps = true
        let jump = Task { await f.model.go(to: entry) }
        for _ in 0..<2000 where f.page.heldJumps == 0 { await Task.yield() }
        try #require(f.page.heldJumps == 1, "the Contents jump never went to its file")
        let shown = fileStart.copy(locations: { $0.progression = 0.6 })
        f.page.shownLocation = shown
        if reportCatchesUp {
            nonisolated(unsafe) var beatsSinceFileStart = 0
            catchUp = { [page = f.page, model = f.model] in
                guard let now = page.currentLocation, now.href == fileStart.href, now.locations.progression == 0 else { return false }
                beatsSinceFileStart += 1
                guard beatsSinceFileStart == 3 else { return false }
                page.currentLocation = shown
                Task { await model.locationDidChange(shown) }
                return true
            }
        }
        let sentBefore = f.page.jumps.count
        f.page.holdsLinkJumps = false
        f.page.releaseJumps()
        await jump.value
        await waitWhile { (saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.progression ?? 0) < 0.5 }

        let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "the jump kept no place")
        #expect(ContentsIndex.sameResource(kept.href.string, fileStart.href.string), "the place is in another file")
        #expect(abs((kept.locations.progression ?? -1) - 0.6) < 0.01, "the place kept isn't the page shown (Readium reported the file's start): \(kept.locations.progression ?? -1)")
        let sent = f.page.jumps.count - sentBefore
        if reportCatchesUp {
            #expect(sent == 0, "a jump already on its page was sent again \(sent) times")
        } else {
            #expect(sent >= 1, "a jump whose report never named its page was never sent there")
        }
        f.model.close()
    }

    /// The screen rule for contents jumps (the sweep after main run 46790996619): a contents entry partway through its
    /// file whose page the web view's own scroll view already shows, while Readium's report stays on the file's first
    /// page and never catches up, is landed: nothing is sent again, and the place kept is the page on screen. Before,
    /// the landing waited on Readium's report, resent the jump until its reads ran out, and kept the report's file start.
    @Test func aContentsJumpTheScreenShowsIsLandedThoughReadiumStaysOnTheFileStart() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        f.page.fragmentAt[fragment] = 0.6
        f.page.pageStartsBefore = 0
        // Readium placed the fragment as the file loaded: the page and the scroll view show it, its report is the file's
        // start, and no jump sent there brings a report.
        f.page.readiumStaysPut = true
        f.page.holdsLinkJumps = true
        let jump = Task { await f.model.go(to: entry) }
        for _ in 0..<2000 where f.page.heldJumps == 0 { await Task.yield() }
        try #require(f.page.heldJumps == 1, "the Contents jump never went to its file")
        let shown = fileStart.copy(locations: { $0.progression = 0.6 })
        f.page.shownLocation = shown
        f.page.screen = f.page.screenShowing(shown)
        f.page.anchorReadsAt = shown
        f.page.anchorText = "the first words on the entry's page"
        f.page.namesAnchorWords = true
        let sentBefore = f.page.jumps.count
        f.page.holdsLinkJumps = false
        f.page.releaseJumps()
        await jump.value
        await waitWhile { (saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.progression ?? 0) < 0.5 }

        let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "the jump kept no place")
        #expect(ContentsIndex.sameResource(kept.href.string, fileStart.href.string), "the place is in another file")
        #expect(abs((kept.locations.progression ?? -1) - 0.6) < 0.01,
                "the place kept isn't the page on screen (Readium stayed on the file's start): \(kept.locations.progression ?? -1)")
        let sent = f.page.jumps.count - sentBefore
        #expect(sent == 0, "a jump the screen already showed was sent again \(sent) times")
        f.model.close()
    }

    /// #913's head on ipad-place-rest (run 46848609081, job 143347297294): a contents jump the screen showed while
    /// Readium's report stayed on the file's start kept the entry's own place inside the page (CHAPTER XL at 0.779565),
    /// not the page on screen as Readium names a page (its start, 0.777778), so his first words were never kept with it
    /// (`place write: his move (Readium's boundary) @0.77956`) and the reopen restored a bare place, off screen at the
    /// file's start until a put-back. The place kept is the page on screen, at its start, with the screen's first words
    /// read at the same moment: a place write carries the screen's words or doesn't write.
    @Test func aContentsJumpTheScreenShowsKeepsTheScreensPageNotItsEntrysPlaceInsideIt() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        // The entry's heading partway down the page that starts at 0.6 (columns of 0.025).
        f.page.fragmentAt[fragment] = 0.612
        f.page.pageStartsBefore = 0
        f.page.readiumStaysPut = true
        f.page.holdsLinkJumps = true
        let jump = Task { await f.model.go(to: entry) }
        for _ in 0..<2000 where f.page.heldJumps == 0 { await Task.yield() }
        try #require(f.page.heldJumps == 1, "the Contents jump never went to its file")
        let pageStart = fileStart.copy(locations: { $0.progression = 0.6 })
        f.page.shownLocation = pageStart
        f.page.screen = f.page.screenShowing(pageStart)
        // The page's script reads the screen's first words on that page, as the host's read does.
        let firstWords = "the first words on the page the entry is on"
        f.page.anchorReadsAt = pageStart
        f.page.anchorText = firstWords
        f.page.namesAnchorWords = true
        try #require(ScriptedPage.shows(fileStart.copy(locations: { $0.progression = 0.612 }), on: try #require(f.page.screen)),
                     "the screen shows the entry's page")
        f.page.holdsLinkJumps = false
        f.page.releaseJumps()
        await jump.value
        await waitWhile { (saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.progression ?? 0) < 0.5 }

        let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "the jump kept no place")
        #expect(abs((kept.locations.progression ?? -1) - 0.6) < 0.001,
                "the place kept is the entry's place inside the page, not the page on screen at its start: \(kept.locations.progression ?? -1)")
        #expect(kept.text.highlight == firstWords,
                "the place kept doesn't carry the screen's first words, so a reopen restores a bare place: \(kept.text.highlight ?? "none")")
        f.model.close()
    }

    /// The other half of the rule: a contents jump the screen shows, whose first words can't be read there, writes no
    /// place from the screen. Readium's report (the file's start) isn't his page, and the page with no words would reopen
    /// as a bare place (#913's head on ipad-place-rest, run 46848609081).
    @Test func aContentsJumpTheScreenShowsWhoseWordsCantBeReadWritesNoPlace() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let before = saved(f)
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        f.page.fragmentAt[fragment] = 0.612
        f.page.pageStartsBefore = 0
        f.page.readiumStaysPut = true
        f.page.holdsLinkJumps = true
        let jump = Task { await f.model.go(to: entry) }
        for _ in 0..<2000 where f.page.heldJumps == 0 { await Task.yield() }
        try #require(f.page.heldJumps == 1, "the Contents jump never went to its file")
        let pageStart = fileStart.copy(locations: { $0.progression = 0.6 })
        f.page.shownLocation = pageStart
        f.page.screen = f.page.screenShowing(pageStart)
        f.page.anchorReadsAt = pageStart
        f.page.withholdAnchor = true
        f.page.holdsLinkJumps = false
        f.page.releaseJumps()
        await jump.value
        try await Task.sleep(for: .milliseconds(300))

        let kept = saved(f).flatMap { try? Locator(jsonString: $0) }
        #expect(saved(f) == before || kept.map { ContentsIndex.sameResource($0.href.string, fileStart.href.string) } == false,
                "a place with no words was written from the screen: \(kept.map(ReaderModel.placeTag) ?? "none") \(kept?.text.highlight ?? "no words")")
        f.model.close()
    }

    /// A file that never lays out in columns (every read of the anchor's place comes back empty): the
    /// jump ends within its reads, keeps Readium's landing in that file and lets its veil go, never a
    /// read loop that outlives its budget (gatefold#172 asked whether 1f50a36's empty reads could hang).
    @Test func aContentsJumpWhoseAnchorIsNeverReadEndsWithinItsReads() async throws {
        // Judged in reads: each beat only yields.
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        // The first two sends never reach the file (a web view still loading); then no place for the
        // anchor, ever: every read is empty.
        f.page.linkRefusals = 2
        f.page.fragmentAt = [:]
        // The opening's own write is settled first.
        for _ in 0..<20 { await Task.yield() }
        let before = saved(f)

        await f.model.go(to: entry)
        await waitWhile { saved(f) == before }
        let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "the jump kept no place")
        #expect(saved(f) != before, "the jump that found no anchor kept no place of its own")
        #expect(ContentsIndex.sameResource(kept.href.string, fileStart.href.string), "the place kept is in another file")
        #expect((kept.locations.progression ?? 1) < 0.001, "the place kept is not Readium's landing at the file's start")
        #expect(f.model.showJumpBack, "the jump has no way back")
        #expect(f.page.fragmentReads <= JumpLanding.reads, "\(f.page.fragmentReads) reads, past the budget of \(JumpLanding.reads)")
        #expect(f.page.linkJumps == 3, "sent \(f.page.linkJumps) times: the refused sends weren't sent again, or the reads kept sending")
        f.model.close()
    }

    /// A contents jump inside its file can be overtaken while its file is still laying out (another jump
    /// of his, from the veil's moment): the newer move's page is the place, never the file's first page the
    /// contents jump passed through.
    @Test func aMoveMadeWhileAContentsJumpIsOnItsWayKeepsItsOwnPlace() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        // The file never finishes laying out on its own: the fragment's place is not found.
        f.page.linkOpens = fileStart

        let jump = Task { await f.model.go(to: entry) }
        await waitWhile { f.page.currentLocation?.href != fileStart.href }
        let far = try #require(await S.locate(f.publication, 0.15))
        // The newer move is still on its way when the contents jump gives way: a write of the contents
        // jump's page then would stand, since the newer move's report counts as already kept.
        f.page.holdsJumps = true
        let newer = Task { await f.model.go(to: far, rememberBack: true) }
        await waitWhile { f.page.jumps.last != far }
        await jump.value
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await newer.value
        await waitWhile { !(saved(f).flatMap { try? Locator(jsonString: $0) }.map { ContentsIndex.sameResource($0.href.string, far.href.string) } ?? false) }

        let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "no place kept")
        #expect(ContentsIndex.sameResource(kept.href.string, far.href.string), "the place kept is the overtaken contents jump's, not his newer move's")
        f.model.close()
    }

    /// A contents jump still on its way with no veil over the page (one that let go, or a jump that ran
    /// unveiled) gives way to him: once he turns, touches the page or opens Contents, the chapter's place
    /// arriving later moves nothing, and his page stands (gatefold#254: a page that jumps once he's reading
    /// is the spazz). Judged in beats: his input comes on the second, the chapter's place right after.
    @Test(arguments: ["turn", "touch", "contents"]) func aContentsJumpWithNoVeilGivesWayToHim(_ input: String) async throws {
        final class Beats { var count = 0; var act: (@MainActor () -> Void)? }
        let beats = Beats()
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            beats.count += 1
            if beats.count == 2 { beats.act?() }
            await Task.yield()
        })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        // The file is still laying out: no place for the chapter until after his input.
        f.page.fragmentAt = [:]
        beats.act = {
            switch input {
            case "turn": f.model.userTurnedPage()
            case "touch": f.model.noteInteraction()
            default: f.model.contentsOpened()
            }
            f.page.fragmentAt[fragment] = 0.6
        }
        let sent = f.page.jumps.count

        await f.model.go(to: entry)

        #expect(beats.count >= 2, "his input never came: the jump ended first")
        #expect(f.page.jumps.count == sent, "the page was sent to the chapter after he took it (\(input))")
        #expect((f.page.currentLocation?.locations.progression ?? 1) < 0.5, "the page moved off where he was (\(input))")
        if input != "turn" {
            // The trip he took over keeps the page he is on, never the chapter it didn't reach.
            await waitWhile { !(saved(f).flatMap { try? Locator(jsonString: $0) }.map { ContentsIndex.sameResource($0.href.string, fileStart.href.string) } ?? false) }
            let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "no place kept")
            #expect(ContentsIndex.sameResource(kept.href.string, fileStart.href.string), "the place kept isn't the page he is on (\(input))")
            #expect((kept.locations.progression ?? 1) < 0.5, "the place kept is the chapter he never reached (\(input))")
        }
        f.model.close()
    }

    /// A chapter whose load outlasts the flat budget of reads (Back's #170 case, here for a contents jump,
    /// gatefold#254): the reads made while it loads come from their own count, so the jump still reaches
    /// the chapter, and keeps it, once the load comes in. Judged in beats.
    @Test func aContentsJumpWaitsOutASlowChapterLoad() async throws {
        final class Beats { var count = 0; var act: (@MainActor (Int) -> Void)? }
        let beats = Beats()
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            beats.count += 1
            beats.act?(beats.count)
            await Task.yield()
        })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        f.page.fragmentAt = [:]
        f.page.loadingChapter = true
        // The load comes in only after the landing has made more reads than the flat budget has. The veil's
        // own watch beats through the same closure until it lets go (`JumpLanding.reads` beats), so the
        // landing's share is counted past both.
        let loadsAt = 2 * JumpLanding.reads + 20
        beats.act = { beat in
            if beat == loadsAt {
                f.page.loadingChapter = false
                f.page.fragmentAt[fragment] = 0.6
            }
        }

        await f.model.go(to: entry)
        await waitWhile { (saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.progression ?? 0) < 0.5 }

        #expect(beats.count >= loadsAt, "the jump ended before the load came in, after \(beats.count) beats")
        #expect((f.page.currentLocation?.locations.progression ?? 0) > 0.5, "the page stayed on the file's start")
        let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "no place kept")
        #expect((kept.locations.progression ?? 0) > 0.5, "the place kept is the file's start, not the chapter he chose")
        f.model.close()
    }

    /// He leaves while a contents jump is still on its way (its chapter loading): the place kept is the
    /// chapter he chose, at the entry's placed total progression, never the place before the jump and
    /// never its file's first page (gatefold#259). Gone inactive, the jump goes on, and where it lands is
    /// the place once it does, also when it lands while the target is still being written ("inactive,
    /// landing at once"), and when the leave's write is held just before it is kept until after the landing
    /// ("inactive, landing before the leave's write returns": the held write once stood over the landed
    /// page). Judged in beats: he leaves on the second, the chapter's place comes later.
    @Test(arguments: ["close", "inactive", "inactive, landing at once", "inactive, landing before the leave's write returns"]) func aContentsJumpLeftOnItsWayKeepsTheChapterHeChose(_ how: String) async throws {
        final class Beats { var count = 0; var act: (@MainActor (Int) -> Void)? }
        let beats = Beats()
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            beats.count += 1
            beats.act?(beats.count)
            await Task.yield()
        })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        // The open's own reflow (the iPad turned on its side) has ended, leaving the page marked as the
        // layout's: the leave's write must still keep the chapter (CI run 43218442143 dropped it).
        f.model.keeper.reflowWillBegin(.rotation)
        f.model.reflowDidBegin()
        f.model.reflowDidFinish(visible: await f.page.visibleRange())
        // The restore's own end, as the host reports it: until then every report but a leave is the
        // reflow's, and the landing's write was dropped with them (CI run 43233772897).
        f.model.keeper.restoreDidComplete()
        for _ in 0..<20 { await Task.yield() }
        f.page.linkOpens = fileStart
        f.page.fragmentAt = [:]
        f.page.loadingChapter = true
        if how == "inactive, landing at once" {
            // The chapter comes in once the target is written, and the jump lands before the leave is done:
            // the leave's last step then finds a landing it didn't write.
            f.model.afterLeaveWrite = { @MainActor in
                f.model.afterLeaveWrite = nil
                f.page.loadingChapter = false
                f.page.fragmentAt[fragment] = 0.6
                await waitWhile { (f.page.currentLocation?.locations.progression ?? 0) < 0.5 }
                for _ in 0..<50 { await Task.yield() }
            }
        }
        final class Kept { var onLeaving: String?; var leave: Task<Void, Never>?; var heldBefore: Int?; var leaveDone = false; var gateOpen = false; var parkedWrite: CheckedContinuation<Void, Never>? }
        let kept = Kept()
        if how == "inactive" {
            // Readium's boundary a beat after the landing (#82), reported while the landing reads his words:
            // never written over them.
            f.model.beforeLandingWrite = { @MainActor in
                f.model.beforeLandingWrite = nil
                kept.heldBefore = f.model.reportsHeldByAClaim
                Task { await f.model.locationDidChange(fileStart) }
            }
        }
        for _ in 0..<20 { await Task.yield() }
        let before = saved(f)
        beats.act = { beat in
            if beat == 2 {
                if how == "close" { f.model.close() } else if let owed = f.model.owedPlaceOnLeaving() {
                    f.model.keepShownPageNow(owed)
                    // The page answers the leave's read only after the landing.
                    if how.hasPrefix("inactive, landing before") {
                        // The leave's write, if it makes one, is held just before it is kept, until after the
                        // landing: the landing's own write goes through.
                        f.model.placeWriteWait = { @MainActor in
                            guard !kept.gateOpen, !kept.leaveDone, kept.parkedWrite == nil else { return }
                            await withCheckedContinuation { kept.parkedWrite = $0 }
                        }
                    }
                    kept.leave = Task { await f.model.keepOwedPlace(owed); kept.leaveDone = true }
                }
            }
            // A leave that made no write leaves nothing to hold: the gate opens before the landing.
            if beat >= 3, kept.leaveDone || beat >= 29, kept.parkedWrite == nil { kept.gateOpen = true }
            // The first place written after he left is the leave's own: the chapter's place comes later.
            if kept.onLeaving == nil, saved(f) != before { kept.onLeaving = saved(f) }
            if beat == 30, how != "inactive, landing at once" {
                f.page.loadingChapter = false
                f.page.fragmentAt[fragment] = 0.6
            }
        }

        await f.model.go(to: entry)
        if how.hasPrefix("inactive, landing before") {
            // The landing is the first place written after the target, wherever the page settled on (the stub
            // lands on the page holding the chapter's 0.6, not on 0.6 itself: CI run 43245326863).
            await waitWhile { kept.onLeaving == nil || saved(f) == kept.onLeaving }
            let landedJSON = try #require(saved(f), "no place kept")
            let landed = try #require(try? Locator(jsonString: landedJSON), "no place kept")
            // The target and the landing must differ, or the target standing over the landing passes unseen.
            let leftAt = try #require(kept.onLeaving.flatMap { try? Locator(jsonString: $0) }, "leaving kept no place")
            try #require(abs((leftAt.locations.progression ?? -1) - (landed.locations.progression ?? -1)) > 0.01, "the target is the landed place itself")
            #expect(landed.locations.progression == f.page.currentLocation?.locations.progression && (landed.locations.progression ?? 0) > 0.5,
                    "the jump that went on after he left didn't keep where it landed")
            #expect(kept.leaveDone || kept.parkedWrite != nil, "the leave neither ended nor reached its write")
            // Now the leave's write, if it was held, goes on.
            kept.gateOpen = true
            kept.parkedWrite?.resume()
            kept.parkedWrite = nil
            await kept.leave?.value
            for _ in 0..<50 { await Task.yield() }
            let final = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "no place kept")
            #expect(saved(f) == landedJSON, "the leave's write, held past the landing, stood over the page the jump landed on (at \(final.locations.progression ?? -1))")
            f.model.close()
            return
        }
        await kept.leave?.value
        await waitWhile { saved(f) == before }

        if how == "inactive, landing at once" {
            await waitWhile { (saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.progression ?? 0) < 0.5 }
            for _ in 0..<50 { await Task.yield() }
            let landed = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "no place kept")
            #expect((landed.locations.progression ?? 0) > 0.5, "the target written as he left stood over the page the jump landed on")
            f.model.close()
            return
        }
        let leftAt = try #require((how == "close" ? saved(f) : kept.onLeaving).flatMap { try? Locator(jsonString: $0) }, "leaving kept no place")
        #expect((how == "close" ? saved(f) : kept.onLeaving) != before, "leaving kept the place from before the jump (\(how))")
        #expect(ContentsIndex.sameResource(leftAt.href.string, fileStart.href.string), "the place kept on leaving is in another file (\(how))")
        #expect(abs((leftAt.locations.totalProgression ?? -1) - entry.progression) < 0.001, "the place kept on leaving is not the entry's place (\(how))")
        #expect((leftAt.locations.progression ?? 0) > 0.01, "the place kept on leaving is the file's first page (\(how))")
        if how == "inactive" {
            await waitWhile { (saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.progression ?? 0) < 0.5 }
            let landed = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "no place kept")
            for _ in 0..<50 { await Task.yield() }
            let final = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "no place kept")
            #expect((landed.locations.progression ?? 0) > 0.5, "the jump that went on after he left didn't keep where it landed")
            #expect((final.locations.progression ?? 0) > 0.5, "a boundary report during the landing's write was kept over it")
            let heldBefore = try #require(kept.heldBefore, "the landing never started its write")
            // At least the boundary report: the stub page's own report of the landing (sent from its go) may
            // arrive inside the write too, and is held the same way.
            #expect(f.model.reportsHeldByAClaim >= heldBefore + 1, "the boundary report during the landing's write wasn't held by its claim (\(f.model.reportsHeldByAClaim - heldBefore) held)")
            f.model.close()
        }
    }

    /// He leaves while the chapter still loads and the web view answers no reads (CI run 43222781890: the
    /// leave's write waited on the page, the app was suspended and quit, and nothing was kept). The chapter
    /// he chose is kept before any read returns (gatefold#259). Judged with the read parked, never released
    /// until the end: the app quit first.
    @Test func aContentsJumpLeftWhileThePageAnswersNoReadsIsKeptAtOnce() async throws {
        final class Beats { var count = 0; var act: (@MainActor (Int) -> Void)? }
        let beats = Beats()
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            beats.count += 1
            beats.act?(beats.count)
            await Task.yield()
        })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        f.page.fragmentAt = [:]
        f.page.loadingChapter = true
        for _ in 0..<20 { await Task.yield() }
        let before = saved(f)
        final class Left { var leave: Task<Void, Never>?; var done = false }
        let left = Left()
        beats.act = { beat in
            guard beat == 2 else { return }
            // From now the web view answers no read of the page, however many are asked.
            f.page.holdsAnchors = true
            guard let owed = f.model.owedPlaceOnLeaving() else { return }
            f.model.keepShownPageNow(owed)
            left.leave = Task { await f.model.keepOwedPlace(owed); left.done = true }
            // The app is suspended and quits here: the jump goes no further.
            f.model.close()
        }

        // Not awaited: with no read answered, the jump itself never gets to its end until the page answers.
        let jump = Task { await f.model.go(to: entry) }
        for _ in 0..<2000 where !left.done && beats.count < 2 + 200 { await Task.yield() }

        let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "nothing kept while the page answered no reads")
        #expect(saved(f) != before, "the place from before the jump stands while the page answers no reads")
        #expect(abs((kept.locations.totalProgression ?? -1) - entry.progression) < 0.001, "the place kept is not the chapter he chose")
        f.page.holdsAnchors = false
        f.page.releaseAnchor()
        f.model.close()
        await left.leave?.value
        await jump.value
    }

    /// A contents anchor the file doesn't have: Readium's landing stands at once, without waiting out
    /// the reads behind the veil.
    @Test func aContentsAnchorTheFileLacksKeepsReadiumsLanding() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        f.page.fragmentAbsent = true
        let jumps = f.page.jumps.count

        await f.model.go(to: entry)
        await waitWhile { saved(f) == nil }

        #expect(f.page.jumps.count == jumps, "the page was sent on from Readium's landing")
        let kept = try #require(saved(f).flatMap { try? Locator(jsonString: $0) }, "no place kept")
        #expect(ContentsIndex.sameResource(kept.href.string, fileStart.href.string), "the jump's file isn't the place")
        f.model.close()
    }

    /// The way back stays until he reads on (a few turns), not for a few seconds: a jump he didn't
    /// notice is still one tap to undo when he does.
    @Test func theWayBackStaysUntilHeReadsOn() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.follow(f.publication.readingOrder[14])
        #expect(f.model.showJumpBack)
        for turn in 1...3 {
            let here = try #require(f.page.currentLocation)
            // An edge tap: a touch on the page, then the turn lands.
            f.model.noteInteraction()
            f.page.currentLocation = here.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.04 })
            f.model.userTurnedPage()
            try await Task.sleep(for: .milliseconds(100))
            #expect(f.model.showJumpBack == (turn < 3), "after \(turn) turns")
        }
        f.model.close()
    }

    /// Slide mode: Readium's own swipes never call `userTurnedPage`, so the pill counts his swipes from
    /// the reports they bring. The jump's own landing report and taps that only show or hide the
    /// controls are not reading on.
    @Test func swipesRetireTheWayBackButTapsAndTheLandingDoNot() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        f.model.setPreferences { $0.pageTurn = .slide }
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.6, rememberBack: true)
        // The jump's landing, reported with no touch.
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        #expect(f.model.showJumpBack, "the jump's own landing counted as reading on")
        // Taps that show and hide the controls: a touch each, then the layout reports the same page.
        for visible in [true, false, true, false] {
            f.model.noteInteraction()
            f.model.controlsTapped(visible: visible)
            await f.model.locationDidChange(try #require(f.page.currentLocation))
        }
        #expect(f.model.showJumpBack, "taps on the controls counted as reading on")
        for swipe in 1...3 {
            f.model.noteInteraction()
            let here = try #require(f.page.currentLocation)
            let next = here.copy(locations: { $0.progression = ($0.progression ?? 0) + 0.04; $0.totalProgression = ($0.totalProgression ?? 0) + 0.002 })
            f.page.currentLocation = next
            await f.model.locationDidChange(next)
            #expect(f.model.showJumpBack == (swipe < 3), "after \(swipe) swipes")
        }
        f.model.close()
    }

    /// Back is itself a jump: a stray tap on it is one tap to undo too.
    @Test func goingBackCanBeUndone() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        // Back tapped before Readium has reported the jump.
        f.page.reportsJumps = false
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let jumped = try #require(f.page.currentLocation)
        await f.model.goBack()
        let back = try #require(f.model.backLocator, "Back left no way to return")
        #expect(abs((back.locations.totalProgression ?? 0) - (jumped.locations.totalProgression ?? 1)) < 0.01)
        #expect(f.model.showJumpBack)
        f.model.close()
    }

    /// Back to a page partway through its chapter, taken by a web view still loading that opens the
    /// chapter's first page instead (CI's iPad at 8c5f294: Back after a Contents jump came back to the
    /// chapter's start, not his page). Back is sent again until his page is on screen.
    @Test func backReachesHisPageWhenTheFirstTryOpensTheChapterStart() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        let his = try #require(f.page.currentLocation)
        try #require((his.locations.progression ?? 0) > 0.05, "his page is partway through its chapter")
        await f.model.locationDidChange(his)
        await f.model.go(toProgression: 0.7, rememberBack: true)
        f.model.backBeat = { await Task.yield() }
        f.page.dropsPlaceInFile = 1
        await f.model.goBack()
        let want = his.locations.totalProgression ?? -1
        let at = f.page.currentLocation?.locations.totalProgression ?? -2
        #expect(f.page.currentLocation?.href == his.href, "Back went to another chapter")
        #expect(abs(at - want) < 0.005, "Back came back to \(at), not his page at \(want)")
        #expect(f.page.dropsPlaceInFile == 0, "the dropped jump was never tried")
        await Self.settle { abs((Self.kept(f) ?? -1) - want) < 0.001 }
        #expect(abs((Self.kept(f) ?? -1) - want) < 0.001, "the place kept is \(Self.kept(f) ?? -1), not his page at \(want)")
        f.model.close()
    }

    /// The cap on a landing's reads (`landingCap`, run 47221739074) is the launch jump's alone, a test's: Back keeps
    /// reading and sending past it. With a 50 ms cap and beats that take real time, Back's first go drops its place, and
    /// Back is sent again well after the cap and reaches his page.
    @Test func backIsSentAgainPastTheLaunchJumpsCap() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        f.model.landingCap = .milliseconds(50)
        await f.model.load()
        let his = try #require(f.page.currentLocation)
        await f.model.locationDidChange(his)
        await f.model.go(toProgression: 0.7, rememberBack: true)
        f.model.backBeat = { try? await Task.sleep(for: .milliseconds(30)) }
        f.page.dropsPlaceInFile = 1
        var sent: [ContinuousClock.Instant] = []
        f.page.onGo = { sent.append(.now) }
        let began = ContinuousClock.now
        await f.model.goBack()
        #expect(sent.count >= 2, "Back was never sent again after its go dropped the place (\(sent.count) sent)")
        #expect(sent.last.map { $0 - began > .milliseconds(50) } == true, "Back's last send came within the launch jump's cap")
        let want = his.locations.totalProgression ?? -1
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -2) - want) < 0.005, "Back didn't reach his page")
        f.model.close()
    }

    /// The same for a contents jump inside its file: its correction, dropped by the page, is sent again past the launch
    /// jump's cap, and the jump lands on its chapter.
    @Test func aContentsJumpInsideItsFileIsSentAgainPastTheLaunchJumpsCap() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { try? await Task.sleep(for: .milliseconds(30)) })
        f.model.landingCap = .milliseconds(50)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let located = await publication.locate(entry.link)
        let opened = try #require(located)
        let fileStart = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.linkOpens = fileStart
        f.page.fragmentAt[fragment] = 0.6
        f.page.dropsPlaceInFile = 1
        var sent: [ContinuousClock.Instant] = []
        f.page.onGo = { sent.append(.now) }
        let began = ContinuousClock.now
        await f.model.go(to: entry)
        await waitWhile { (saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.progression ?? 0) < 0.5 }
        #expect(f.page.dropsPlaceInFile == 0, "the dropped correction never happened")
        #expect(sent.count >= 2, "the correction was never sent again after the page dropped it (\(sent.count) sent)")
        #expect(sent.last.map { $0 - began > .milliseconds(50) } == true, "the last correction came within the launch jump's cap")
        #expect((f.page.currentLocation?.locations.progression ?? 0) > 0.5, "the page stayed on the file's start")
        f.model.close()
    }

    /// Back goes to the page he was reading, even when "where he is" still names the chapter's start
    /// (gatefold#143: on CI a slow opening landed on his page while `location` stayed at the chapter's
    /// first page, so Back remembered that start and took him there).
    @Test func backGoesToThePageOnScreenWhenWhereHeIsLagsAtTheChaptersStart() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        let his = try #require(f.page.currentLocation)
        try #require((his.locations.progression ?? 0) > 0.05, "his page is partway through its chapter")
        // "Where he is" is the chapter's start; the page has moved on to his, and its report hasn't come
        // in when he jumps (a report keeps `location` off words before the page, see the test below).
        let start = S.boundary(of: his)
        f.page.anchorText = "words-on-the-chapter-start"
        f.page.currentLocation = start
        await f.model.locationDidChange(start, hisMove: true)
        f.page.currentLocation = his
        let lagging = f.model.location?.locations.progression ?? -1
        try #require(lagging < 0.001, "where he is lags at the chapter's start (it reads \(lagging))")
        await f.model.go(toProgression: 0.7, rememberBack: true)
        f.model.backBeat = { await Task.yield() }
        await f.model.goBack()
        let want = his.locations.totalProgression ?? -1
        let at = f.page.currentLocation?.locations.totalProgression ?? -2
        #expect(f.page.currentLocation?.href == his.href, "Back went to another chapter")
        #expect((f.page.currentLocation?.locations.progression ?? 0) > 0.01, "Back landed on the chapter's start")
        #expect(abs(at - want) < 0.005, "Back came back to \(at), not his page at \(want)")
        f.model.close()
    }

    /// gatefold#143's root: after the slow launch landing, a report that isn't his move put "where he
    /// is" back on words read on the chapter's start while his page stayed on screen. The running head
    /// (its chapter), the scrubber and the Cloud's "here" (`JumpSuggestion.isAhead`) all read `location`,
    /// so all three named the chapter's start. They follow the page on screen.
    @Test func whereHeIsFollowsThePageOnScreenAfterTheSlowLaunchLanding() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        let his = try #require(f.page.currentLocation)
        try #require((his.locations.progression ?? 0) > 0.05, "his page is partway through its chapter")
        await f.model.locationDidChange(his)
        // Words read on the chapter's start and kept with a move (here a swipe; on CI, the launch landing),
        // then his page on screen with no move of his: the report is the move already kept, and the anchor
        // isn't read again. His page's own first words differ from the start's, as they do on a device
        // (the same words would be the layout's report, his words still first on screen).
        let start = S.boundary(of: his)
        f.page.anchorText = "words-on-the-chapter-start"
        f.page.currentLocation = start
        f.model.noteInteraction()
        await f.model.locationDidChange(start)
        let kept = try #require(saved(f), "the swipe kept no place")
        let keptAt = Self.kept(f) ?? -1, startAt = start.locations.totalProgression ?? -2
        try #require(abs(keptAt - startAt) < 0.001, "the place kept (\(keptAt)) isn't the swipe's (\(startAt))")
        f.page.anchorText = "words-on-his-page"
        f.page.currentLocation = his
        await f.model.locationDidChange(his)
        // The place moves only on his move: the report with none leaves it where the swipe put it.
        #expect(saved(f) == kept, "a report with no move of his moved the saved place")
        let want = his.locations.totalProgression ?? -1
        #expect(f.model.location?.href == his.href, "where he is names another chapter")
        #expect((f.model.location?.locations.progression ?? 0) > 0.01, "where he is lags at the chapter's start")
        #expect(abs(f.model.totalProgression - want) < 0.005, "the scrubber and the Cloud's here read \(f.model.totalProgression), not his page at \(want)")
        // His words are read again from his page, so a reflow's restore or the landing check can't take
        // the page back to the chapter's start.
        let anchor = f.model.keeper.anchor?.progression ?? -1
        #expect(anchor > 0.01, "his words stay those read on the chapter's start (\(anchor))")
        f.model.close()
    }

    /// A place write still on its way for an older move never lands over a newer move's place. On CI at
    /// c4c3b6a the Contents jump's write, slow to map its position, landed after Back's and kept the
    /// jump's page (0.6996) as his place once Back had brought him home.
    @Test func aSlowWriteForAnOlderMoveNeverLandsOverANewerOnesPlace() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        let his = try #require(f.page.currentLocation)
        await f.model.locationDidChange(his)
        // The next write (the jump's) is held inside, before it maps its position, until the test lets it go.
        final class Gate { var armed = true; var held: CheckedContinuation<Void, Never>? }
        let gate = Gate()
        f.model.placeWriteWait = {
            guard gate.armed else { return }
            gate.armed = false
            await withCheckedContinuation { gate.held = $0 }
        }
        await f.model.go(toProgression: 0.7, rememberBack: true)
        for _ in 0..<10_000 where gate.held == nil { await Task.yield() }
        try #require(gate.held != nil, "the jump's write was never on its way")
        f.model.backBeat = { await Task.yield() }
        f.page.dropsPlaceInFile = 1
        await f.model.goBack()
        let want = his.locations.totalProgression ?? -1
        await Self.settle { abs((Self.kept(f) ?? -1) - want) < 0.001 }
        #expect(abs((Self.kept(f) ?? -1) - want) < 0.001, "Back's own write never kept his page")
        // The jump's write lands now, after Back's.
        gate.held?.resume()
        gate.held = nil
        await Self.settle { abs((Self.kept(f) ?? -1) - want) >= 0.001 }
        #expect(abs((Self.kept(f) ?? -1) - want) < 0.001, "the place kept is \(Self.kept(f) ?? -1), not his page at \(want)")
        f.model.close()
    }

    /// A catch-up's landing whose record is still on its way (mapping its position) when he turns the page:
    /// his page is his place. The landing's late write kept its own page over his turn and marked his move kept,
    /// so his page was never written and the reopen came back on the landing.
    @Test func aLandingsLateRecordNeverLandsOverHisTurn() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.sync.setRemote(try await S.inkPadPlace(f.publication, f.mapper, index: 12, percent: 40))
        await f.model.checkRemote()
        for _ in 0..<200 where f.model.suggestion == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(f.model.suggestion != nil, "the InkPad's place was never offered")
        // The landing's record is held inside, before it maps its position, until the test lets it go.
        final class Gate { var armed = true; var held: CheckedContinuation<Void, Never>? }
        let gate = Gate()
        f.model.landingWriteWait = {
            guard gate.armed else { return }
            gate.armed = false
            await withCheckedContinuation { gate.held = $0 }
        }
        let taking = Task { await f.model.acceptSuggestion() }
        for _ in 0..<10_000 where gate.held == nil { await Task.yield() }
        try #require(gate.held != nil, "the landing's record was never on its way")
        let landedAt = try #require(f.page.currentLocation?.locations.totalProgression)
        // He turns to another page meanwhile: Readium moves itself and tells the reader.
        let next = try #require(await S.locate(f.publication, landedAt + 0.02))
        let want = try #require(next.locations.totalProgression)
        f.page.currentLocation = next
        f.model.userTurnedPage()
        await Self.settle { abs((Self.kept(f) ?? -1) - want) < 0.001 }
        #expect(abs((Self.kept(f) ?? -1) - want) < 0.001, "his turn was never kept: \(Self.kept(f) ?? -1), not \(want)")
        // The landing's record goes on now, after his turn.
        gate.held?.resume()
        gate.held = nil
        await taking.value
        await Self.settle { abs((Self.kept(f) ?? -1) - want) >= 0.001 }
        #expect(abs((Self.kept(f) ?? -1) - want) < 0.001, "the place kept is \(Self.kept(f) ?? -1), the landing's (\(landedAt)), not his turn at \(want)")
        f.model.close()
    }

    /// Back never takes its own pill down while it goes back: on the Duo, a pill taken down under his
    /// finger and put up again never showed, so going back could not be undone. A second tap meanwhile
    /// is not a second jump.
    @Test func theWayBackStaysUpWhileItGoesBack() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        #expect(f.model.showJumpBack)
        var midJump: [(shown: Bool, hasPlace: Bool)] = []
        f.page.onGo = { midJump.append((f.model.showJumpBack, f.model.backLocator != nil)) }
        // Reading the words after a jump takes a moment, as on a device: the second tap lands mid-way.
        f.page.anchorDelay = .milliseconds(150)
        let jumpsBefore = f.page.jumps.count
        async let first: Void = f.model.goBack()
        async let second: Void = f.model.goBack()
        _ = await (first, second)
        #expect(f.page.jumps.count == jumpsBefore + 1, "a second tap on Back made a second jump")
        #expect(!midJump.isEmpty && midJump.allSatisfy { $0.shown && $0.hasPlace }, "the pill went down while Back went back")
        #expect(f.model.showJumpBack && f.model.backLocator != nil)
        f.model.close()
    }

    /// A Back whose jump never comes back (a load that hangs) frees Back after its reads run out:
    /// the next tap goes back.
    @Test func aBackThatNeverLandsLeavesBackWorking() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        f.model.backBeat = { await Task.yield() }
        f.page.holdsJumps = true
        let before = f.page.jumps.count
        let hung = Task { await f.model.goBack() }
        for _ in 0..<100 where f.page.jumps.count == before { await Task.yield() }
        #expect(f.page.jumps.count == before + 1 && f.model.isGoingBack, "Back's jump never started")
        for _ in 0..<(JumpLanding.reads * 4) where f.model.isGoingBack { await Task.yield() }
        #expect(!f.model.isGoingBack, "a hung Back left Back dead")
        f.page.holdsJumps = false
        await f.model.goBack()
        #expect(f.page.jumps.count == before + 2, "the next Back made no jump")
        #expect(f.model.showJumpBack && f.model.backLocator != nil)
        let wayBack = f.model.backLocator
        f.page.releaseJumps()
        await hung.value
        // The hung trip coming back late changes nothing: the newer Back's way back stands.
        #expect(f.model.backLocator == wayBack && f.model.showJumpBack, "a late Back undid the newer one")
        #expect(!f.model.isGoingBack)
        f.model.close()
    }

    /// Back's trip keeps its own watch on its veil, on the clock too: beats of a second each let its veil
    /// go once `JumpLanding.veilLimit` has passed, not after 150 of them, and the trip goes on.
    @Test func aBackWhoseBeatsStretchLetsItsVeilGoOnTheClock() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let clock = StretchedBeats()
        f.model.veilClock = { clock.now }
        clock.hasLetGo = { [weak model = f.model] in (model?.tripsPastTheVeil ?? 0) > 0 }
        f.model.backBeat = { @MainActor in
            clock.tick()
            await Task.yield()
        }
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        // The clock as the trip starts its veil's watch: only the trip's beats move it.
        let before = clock.beats
        let trip = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack { await Task.yield() }
        for _ in 0..<(JumpLanding.reads * 20) where f.model.tripsPastTheVeil < 1 { await Task.yield() }
        let beats = clock.beatsToTheLetGo(from: before)
        try #require(f.model.tripsPastTheVeil == 1, "the trip never got past its veil's limit")
        #expect(f.model.isGoingBack, "Back gave up while its chapter was still loading")
        #expect(beats <= StretchedBeats.limit, "Back's veil held the screen \(beats) beats of a second each, past its \(JumpLanding.veilLimit)")
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await trip.value
        f.model.close()
    }

    /// The same with a chapter that never says it is loading (its jumps simply never come back): the trip
    /// still has plain reads left at 5 s of stretched beats, so its veil lets go on the clock then too,
    /// not only once those reads run out (at 150 stretched beats, 32 s or more).
    @Test func aBackWhoseBeatsStretchLetsItsVeilGoOnTheClockWithNoLoadShowing() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let clock = StretchedBeats()
        f.model.veilClock = { clock.now }
        clock.hasLetGo = { [weak model = f.model] in (model?.tripsPastTheVeil ?? 0) > 0 }
        f.model.backBeat = { @MainActor in
            clock.tick()
            await Task.yield()
        }
        f.page.holdsJumps = true
        // The clock as the trip starts its veil's watch: only the trip's beats move it.
        let before = clock.beats
        let trip = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack { await Task.yield() }
        for _ in 0..<(JumpLanding.reads * 20) where f.model.tripsPastTheVeil < 1 && f.model.isGoingBack { await Task.yield() }
        let beats = clock.beatsToTheLetGo(from: before)
        try #require(f.model.tripsPastTheVeil == 1, "Back's veil never let go before the trip gave up, after \(beats) beats of a second each")
        #expect(beats <= StretchedBeats.limit, "Back's veil held the screen \(beats) beats of a second each, past its \(JumpLanding.veilLimit)")
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await trip.value
        f.model.close()
    }

    /// A Back whose chapter is still loading waits for the load, not a fixed count of reads: a slow load
    /// (CI's iPad, job 129949744000, gatefold#170: Back gave up after 34 s and left him where he had
    /// jumped to) still takes him back, and his page is the place kept. The veil doesn't wait with it:
    /// at its limit it lets go (the chapter shows its own loading) while the trip goes on.
    @Test func aBackPastTheVeilsLimitLetsTheVeilGoAndStillLands() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let first = try #require(f.page.currentLocation?.locations.totalProgression)
        await f.model.go(toProgression: 0.7, rememberBack: true)
        f.model.backBeat = { await Task.yield() }
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let trip = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack { await Task.yield() }
        // Past the reads a trip may spend on a page that isn't loading: waited on as the event itself,
        // counted in yields as the trip's beats are (a fixed count raced them on a busy runner). Never
        // in sleeps: each beat is a yield, so a sleep spends the whole loading budget and Back rightly
        // gives up.
        for _ in 0..<(JumpLanding.reads * 20) where f.model.tripsPastTheVeil < 1 { await Task.yield() }
        try #require(f.model.tripsPastTheVeil >= 1, "the trip never got past its veil's limit")
        #expect(f.model.isGoingBack, "Back gave up while its chapter was still loading")
        #expect(f.model.tripsPastTheVeil == 1, "the veil held the screen past its limit")
        // The load comes in.
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await trip.value
        // The place is written on its own task after the landing's report: waited on as an event.
        await Self.settle { abs((Self.kept(f) ?? -1) - first) < 0.03 }
        let at = try #require(f.page.currentLocation?.locations.totalProgression)
        #expect(abs(at - first) < 0.03, "Back did not take him back")
        #expect(abs((Self.kept(f) ?? -1) - first) < 0.03, "his page is not the place kept")
        #expect(f.model.backLabel == "Back to where you were")
        f.model.close()
    }

    /// A move of his while Back is still on its way (past the veil's limit, the chapter still loading)
    /// ends the trip quietly: no "couldn't go back", and when the hung jump comes back at last his page
    /// stands and is the place kept (gatefold#170).
    @Test func aTurnWhileBackIsStillOnItsWayEndsItQuietly() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let wayBack = try #require(f.model.backLocator)
        f.model.backBeat = { await Task.yield() }
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let trip = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack { await Task.yield() }
        // Waited on as the event, in yields as the trip's beats are (a fixed count raced them).
        for _ in 0..<(JumpLanding.reads * 20) where f.model.tripsPastTheVeil < 1 { await Task.yield() }
        try #require(f.model.tripsPastTheVeil >= 1, "the trip never got past its veil's limit")
        #expect(f.model.isGoingBack && f.model.tripsPastTheVeil == 1, "the trip wasn't still on its way past the veil's limit")
        // He turns to the next page meanwhile: Readium moves itself and tells the reader.
        let next = try #require(await S.locate(f.publication, 0.72))
        f.page.currentLocation = next
        f.model.userTurnedPage()
        await Self.settle { abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001 }
        for _ in 0..<(JumpLanding.reads) where f.model.isGoingBack { await Task.yield() }
        #expect(!f.model.isGoingBack, "his turn didn't end the trip")
        #expect(f.model.backLabel != "Couldn't go back. Try again", "a trip he ended by turning said it couldn't go back")
        // The hung jump comes back at last: his page stands.
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.pageStartsBefore = 0
        f.page.releaseJumps()
        await trip.value
        await Self.settle { abs((f.page.currentLocation?.locations.totalProgression ?? -1) - (next.locations.totalProgression ?? 0)) < 0.00001 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - (next.locations.totalProgression ?? 0)) < 0.00001, "the late Back moved the page off his turn")
        #expect(abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001, "the place kept isn't his turn")
        #expect(f.model.backLocator == wayBack, "the ended trip's late jump put up a way back to a page he had left")
        f.model.close()
    }

    /// Any veiled jump, not only Back, under a chapter load that never ends: at the veil's limit
    /// (`JumpLanding.reads` beats) the veil lets go and the chapter shows its own loading, and the jump
    /// still lands when the load comes in (gatefold#173: a Contents jump held the screen 43 s and more).
    @Test func aJumpPastTheVeilsLimitLetsTheVeilGoAndStillLands() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let jump = Task { await f.model.go(toProgression: 0.7, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 1 }
        #expect(f.model.jumpsPastTheVeil == 1, "the veil held the screen past its limit")
        // The load comes in.
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await jump.value
        await Self.settle { abs((Self.kept(f) ?? -1) - 0.7) < 0.03 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - 0.7) < 0.03, "the jump never landed")
        #expect(abs((Self.kept(f) ?? -1) - 0.7) < 0.03, "the place kept isn't where the jump landed")
        #expect(f.model.showJumpBack, "the jump has no way back")
        f.model.close()
    }

    /// A veil's limit is on the clock, not in beats: a beat is a 200 ms sleep that stretches under load
    /// (CI's iPad at load 360, main run 46165507672: 150 beats took 31.9 s, and the UI test missed the
    /// veil). Beats of a second each let the veil go once `JumpLanding.veilLimit` has passed, never after
    /// 150 of them; the jump still lands when the load comes in.
    @Test func aVeilWhoseBeatsStretchLetsGoOnTheClock() async throws {
        let clock = StretchedBeats()
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            clock.tick()
            await Task.yield()
        })
        f.model.veilClock = { clock.now }
        clock.hasLetGo = { [weak model = f.model] in (model?.jumpsPastTheVeil ?? 0) > 0 }
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let before = clock.beats
        let jump = Task { await f.model.go(toProgression: 0.7, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 1 }
        let beats = clock.beatsToTheLetGo(from: before)
        try #require(f.model.jumpsPastTheVeil == 1, "the veil never let go")
        #expect(beats <= StretchedBeats.limit, "the veil held the screen \(beats) beats of a second each, past its \(JumpLanding.veilLimit)")
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await jump.value
        await Self.settle { abs((Self.kept(f) ?? -1) - 0.7) < 0.03 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - 0.7) < 0.03, "the jump never landed")
        f.model.close()
    }

    /// A Contents jump into a chapter's fragment takes its step before its veil (columns land it inside
    /// the file): under a load that never ends, its veil lets go at the limit too, and the jump still
    /// lands on the chapter when the load comes in (gatefold#173; CI on #195 after main's #269).
    @Test func aContentsJumpIntoAChaptersFragmentPastTheVeilsLimitLetsTheVeilGo() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        f.page.linkOpens = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.fragmentAt[fragment] = 0.6
        f.page.holdsLinkJumps = true
        f.page.loadingChapter = true
        let jump = Task { await f.model.go(to: entry) }
        await Self.settle { f.model.jumpsPastTheVeil == 1 }
        #expect(f.model.jumpsPastTheVeil == 1, "the Contents jump's veil held the screen past its limit")
        f.page.loadingChapter = false
        f.page.holdsLinkJumps = false
        f.page.releaseJumps()
        await jump.value
        await Self.settle { (f.page.currentLocation?.locations.progression ?? 0) > 0.5 }
        #expect((f.page.currentLocation?.locations.progression ?? 0) > 0.5, "the jump never landed on the chapter he chose")
        f.model.close()
    }

    /// A tap on a jump's veil lets it go at once, however long its limit has left: a veil he can't dismiss is the
    /// "panel I can't dismiss" Ari complained of. His page and his taps are his again within a beat or two (here
    /// beats take no time, so the limit alone would hold on to `JumpLanding.reads` of them), and the jump goes on
    /// and still lands when the load comes in.
    @Test func aTapOnAJumpsVeilLetsItGoAndTheJumpStillLands() async throws {
        let clock = StretchedBeats()
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            clock.beats += 1
            await Task.yield()
        })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let jump = Task { await f.model.go(toProgression: 0.7, rememberBack: true) }
        for _ in 0..<(JumpLanding.reads * 4) where clock.beats < 3 { await Task.yield() }
        try #require(clock.beats >= 3, "the jump's veil was never up")
        let tapped = clock.beats
        f.model.veilTapped()
        for _ in 0..<(JumpLanding.reads * 20) where f.model.jumpsPastTheVeil < 1 { await Task.yield() }
        try #require(f.model.jumpsPastTheVeil == 1, "the veil never let go")
        #expect(clock.beats - tapped < 20, "the veil held the screen \(clock.beats - tapped) beats after his tap")
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await jump.value
        await Self.settle { abs((Self.kept(f) ?? -1) - 0.7) < 0.03 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - 0.7) < 0.03, "the jump never landed")
        #expect(abs((Self.kept(f) ?? -1) - 0.7) < 0.03, "the place kept isn't where the jump landed")
        f.model.close()
    }

    /// A jump already back, its page still being pictured under the veil (the host waits on a chapter still loading
    /// before it lifts the veil: up to 1200 looks), still lets the veil go on his tap: the veil's watch runs until the
    /// veil lifts, not only until the jump is back. Ended at the jump's return, his taps did nothing and the 5 s limit
    /// stopped counting, so the screen stayed dimmed for as long as the chapter loaded (gatefold jank audit, after #704).
    @Test func aTapOnAVeilWhoseJumpIsBackLetsItGo() async throws {
        let clock = StretchedBeats()
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            clock.beats += 1
            await Task.yield()
        })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let picturing = PictureGate()
        f.model.landedPageBeingPictured = { await picturing.wait() }
        let jump = Task { await f.model.go(toProgression: 0.7, rememberBack: true) }
        for _ in 0..<(JumpLanding.reads * 4) where !picturing.waiting { await Task.yield() }
        try #require(picturing.waiting, "the jump never came back to have its page pictured")
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - 0.7) < 0.03, "the jump isn't back")
        let tapped = clock.beats
        f.model.veilTapped()
        for _ in 0..<(JumpLanding.reads * 20) where f.model.veilsLetGoWithTheirJumpBack < 1 { await Task.yield() }
        #expect(f.model.veilsLetGoWithTheirJumpBack == 1, "his tap didn't let go of a veil whose jump was back")
        #expect(clock.beats - tapped < 20, "the veil held the screen \(clock.beats - tapped) beats after his tap")
        #expect(f.model.jumpsPastTheVeil == 0, "a jump already back was counted as still on its way")
        picturing.open()
        await jump.value
        await Self.settle { abs((Self.kept(f) ?? -1) - 0.7) < 0.03 }
        #expect(abs((Self.kept(f) ?? -1) - 0.7) < 0.03, "the place kept isn't where the jump landed")
        f.model.close()
    }

    /// A search whose veil let go before its page was pictured (his tap, or its limit: every search on CI's Duo took
    /// 5.4 to 12 s to arrive) still goes back to its match if the page slips off it before standing still. On the
    /// folded Duo the page moves on by one after the jump is back, as the chapter finishes laying out. Under a veil
    /// the match is looked for again once the page is pictured; let go, it was looked for the moment the jump came
    /// back, which raced the slip (#682's run 46214445306: three searches lost, their mark off screen). The page can
    /// move on again under the move back (probe 46224913087), so it is let stand still and looked at again. The way
    /// back still comes up on arrival, before the page stands still.
    @Test func aSearchWhoseVeilLetGoGoesBackToItsMatchOnceThePageStandsStill() async throws {
        let clock = StretchedBeats()
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            clock.beats += 1
            await Task.yield()
        })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let words = "the words of the match he searched for"
        let found = try #require(await S.locate(f.publication, 0.7))
        let match = found.copy(text: { $0 = Locator.Text(highlight: words) })
        let still = PictureGate()
        final class Waits { var count = 0 }
        let waits = Waits()
        let slipped = "the next page, the match gone off the one before"
        f.model.landedPageStandsStill = {
            waits.count += 1
            if waits.count == 1 { await still.wait() }
            // The layout still moving under the move back: the page slips on again before it stands still.
            if waits.count == 2 { f.page.setWords(slipped) }
        }
        f.page.holdsJumps = true
        let search = Task { await f.model.go(to: match, rememberBack: true, markingTheMatch: true) }
        for _ in 0..<(JumpLanding.reads * 4) where clock.beats < 3 { await Task.yield() }
        try #require(clock.beats >= 3, "the search's veil was never up")
        f.model.veilTapped()
        for _ in 0..<(JumpLanding.reads * 20) where f.model.jumpsPastTheVeil < 1 { await Task.yield() }
        try #require(f.model.jumpsPastTheVeil == 1, "the search's veil never let go")
        f.page.holdsJumps = false
        f.page.releaseJumps()
        // The jump is back on its match; the page has yet to stand still.
        for _ in 0..<200 where !still.waiting { try await Task.sleep(for: .milliseconds(25)) }
        try #require(still.waiting, "the search never waited for its page to stand still")
        #expect(f.model.backLocator != nil, "the way back waited on the page standing still, not on the jump's arrival")
        // The page slips on by one; going back to the match lays its words out again.
        let sent = f.page.jumps.count
        f.page.setWords(slipped)
        f.page.onGo = { f.page.setWords("the lines above the place. " + words + " and on down the page") }
        still.open()
        await search.value
        #expect(f.page.jumps.count == sent + 2, "the page slipped off the match twice before it stood still; \(f.page.jumps.count - sent) moves went back to it")
        let shown = await f.page.visibleRange()?.text ?? ""
        #expect(shown.contains(words), "the match isn't on the page he was left on: \(shown)")
        f.model.close()
    }

    /// The same for a Contents jump into a chapter's fragment, parked before its own reads begin (the chapter's file
    /// never opens): its veil watch lets go on a tap within a beat or two, and the jump still lands on the chapter
    /// he chose.
    @Test func aTapOnAContentsJumpsVeilLetsItGoAndTheJumpStillLands() async throws {
        let clock = StretchedBeats()
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { @MainActor in
            clock.beats += 1
            await Task.yield()
        })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let entry = try await placedEntry(f)
        let fragment = try #require(entry.link.url().fragment)
        nonisolated(unsafe) let publication = f.publication
        let opened = try #require(await publication.locate(entry.link))
        f.page.linkOpens = opened.copy(locations: { $0.fragments = []; $0.progression = 0 }, text: { $0 = Locator.Text() })
        f.page.fragmentAt[fragment] = 0.6
        f.page.holdsLinkJumps = true
        f.page.loadingChapter = true
        let jump = Task { await f.model.go(to: entry) }
        for _ in 0..<(JumpLanding.reads * 4) where clock.beats < 3 { await Task.yield() }
        try #require(clock.beats >= 3, "the Contents jump's veil was never up")
        let tapped = clock.beats
        f.model.veilTapped()
        for _ in 0..<(JumpLanding.reads * 20) where f.model.jumpsPastTheVeil < 1 { await Task.yield() }
        try #require(f.model.jumpsPastTheVeil == 1, "the Contents jump's veil never let go")
        #expect(clock.beats - tapped < 20, "the Contents jump's veil held the screen \(clock.beats - tapped) beats after his tap")
        f.page.loadingChapter = false
        f.page.holdsLinkJumps = false
        f.page.releaseJumps()
        await jump.value
        await Self.settle { (f.page.currentLocation?.locations.progression ?? 0) > 0.5 }
        #expect((f.page.currentLocation?.locations.progression ?? 0) > 0.5, "the jump never landed on the chapter he chose")
        f.model.close()
    }

    /// Back's veil too: a tap lets it go within a beat or two, and the trip goes on and takes him back.
    @Test func aTapOnBacksVeilLetsItGoAndTheTripStillLands() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let first = try #require(f.page.currentLocation?.locations.totalProgression)
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let clock = StretchedBeats()
        f.model.backBeat = { @MainActor in
            clock.beats += 1
            await Task.yield()
        }
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let trip = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack || clock.beats < 3 { await Task.yield() }
        try #require(f.model.isGoingBack && clock.beats >= 3, "Back's veil was never up")
        let tapped = clock.beats
        f.model.veilTapped()
        for _ in 0..<(JumpLanding.reads * 20) where f.model.tripsPastTheVeil < 1 { await Task.yield() }
        try #require(f.model.tripsPastTheVeil == 1, "Back's veil never let go")
        #expect(clock.beats - tapped < 20, "Back's veil held the screen \(clock.beats - tapped) beats after his tap")
        #expect(f.model.isGoingBack, "his tap on the veil ended the trip")
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await trip.value
        await Self.settle { abs((Self.kept(f) ?? -1) - first) < 0.03 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - first) < 0.03, "Back did not take him back")
        f.model.close()
    }

    /// A turn or a swipe of his while a jump is still on its way past the veil's limit ends it quietly:
    /// when the hung jump comes back at last, his page stands and is the place kept, and no way back
    /// is offered for a jump he never saw land (gatefold#173).
    /// "tap, then swipe": a report with no touch (the layout one the controls bring) comes first, so the
    /// swipe has no jump of ours since that report; it still ends the jump (gatefold#173 re-review).
    @Test(arguments: ["turn", "swipe", "tap, then swipe"]) func aMoveWhileAJumpIsPastTheVeilsLimitEndsItQuietly(how: String) async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let jump = Task { await f.model.go(toProgression: 0.7, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 1 }
        #expect(f.model.jumpsPastTheVeil == 1, "the jump wasn't still on its way past the veil's limit")
        // He moves on meanwhile: Readium moves itself and tells the reader. A tap first reports the page
        // he is still on (it moves nothing).
        let next = try #require(await S.locate(f.publication, 0.06))
        if how == "tap, then swipe" {
            f.model.controlsTapped(visible: true)
            await f.model.locationDidChange(try #require(f.page.currentLocation))
        }
        f.page.currentLocation = next
        if how == "turn" {
            f.model.userTurnedPage()
        } else {
            f.model.noteInteraction()
            await f.model.locationDidChange(next)
        }
        await Self.settle { abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001 }
        // The hung jump comes back at last: his page stands.
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.pageStartsBefore = 0
        f.page.releaseJumps()
        await jump.value
        await Self.settle { abs((f.page.currentLocation?.locations.totalProgression ?? -1) - (next.locations.totalProgression ?? 0)) < 0.00001 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - (next.locations.totalProgression ?? 0)) < 0.00001, "the late jump moved the page off his \(how)")
        #expect(abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001, "the place kept isn't his \(how)")
        #expect(!f.model.showJumpBack, "a way back is offered for a jump he never saw land")
        f.model.close()
    }

    /// A slow catch-up to the Cloud's place (a percent, so the landing's own percent step runs inside its
    /// veil) that outlives the veil, with no move of his, counts once and is not put back: it is where the
    /// page belongs (gatefold#173 review).
    @Test func aSlowLandingOfOursPastTheVeilIsNotPutBack() async throws {
        let f = try await S.make(remote: { _, _ in ReadingPosition(cfi: nil, totalProgression: 0.7, updated: Date(), source: .pocketBookNative) },
                                 book: { $0.totalProgression = 0.05; $0.lastOpened = Date().addingTimeInterval(-600) },
                                 startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.checkRemote()
        try #require(f.model.suggestion != nil, "the Cloud's place is offered")
        // The first page shown, as the host's reveal does (no host here). This only bounds the reveal: it
        // never kept these catch-ups from going (the loaded standby did, below).
        f.model.forceReady()
        for _ in 0..<1_000 where !f.model.pageReady { try? await Task.sleep(for: .milliseconds(10)) }
        try #require(f.model.pageReady, "the first page never showed")
        // The Cloud place's page loading behind this one never loads either: the host drops it 1.5 s
        // after the tap and jumps the plain way. Left in place, the catch-up swaps it in, sends no jump
        // and never meets the hung load (every run of these tests before this line).
        f.page.dropStandby()
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let taking = Task { await f.model.acceptSuggestion() }
        await Self.settle { f.model.jumpsPastTheVeil >= 1 }
        #expect(f.model.jumpsPastTheVeil == 1, "the catch-up wasn't on its way past the veil's limit (jumps sent \(f.page.jumps.count), page ready \(f.model.pageReady))")
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await taking.value
        #expect(f.model.jumpsPastTheVeil == 1, "one catch-up counted \(f.model.jumpsPastTheVeil) times past the veil")
        #expect(f.model.jumpsPutBack == 0, "a landing nobody overtook was put back")
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - 0.7) < 0.03, "the landing didn't stand")
        f.model.close()
    }

    /// A touch that went nowhere while a catch-up is past its veil (no tap, no swipe) leaves the landing's
    /// own report looking touched. Readium reporting the landed page before the jump returns is still the
    /// landing's, not a swipe of his: nothing is put back and its way back is offered (gatefold#173 re-review).
    /// "exact, two steps": the jump first names its file's first page (Readium on a loading web view), then
    /// the place; both reports are the landing's.
    /// `counted`: the book's screen pages are counted, as on a real iPad once the count is done, so the
    /// screen page decides what is the landing's own page; else Readium's positions do.
    @Test(arguments: ["percent", "exact, two steps"], [false, true]) func aStrayTouchPastTheVeilLeavesTheCatchUpItsOwnReport(place: String, counted: Bool) async throws {
        let f = try await S.make(remote: { pub, mapper in
            place == "percent" ? ReadingPosition(cfi: nil, totalProgression: 0.7, updated: Date(), source: .pocketBookNative)
                : try await S.inkPadPlace(pub, mapper, index: 12, percent: 40)
        }, book: { $0.totalProgression = 0.05; $0.lastOpened = Date().addingTimeInterval(-600) },
           startAt: 0.05, jumpBeat: { await Task.yield() })
        defer { f.model.close() }
        // Before the open loads its counts.
        if counted { try await Self.countsLikeADevice(f) }
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.checkRemote()
        try #require(f.model.suggestion != nil, "the Cloud's place is offered")
        f.model.forceReady()
        for _ in 0..<1_000 where !f.model.pageReady { try? await Task.sleep(for: .milliseconds(10)) }
        try #require(f.model.pageReady, "the first page never showed")
        if counted { try await Self.countScreens(f) }
        f.page.dropStandby()
        f.page.reportsBeforeReturn = true
        // Readium reports the start of the page it lands on: here, the place itself.
        f.page.pageStartsBefore = 0
        if place != "percent" { f.page.dropsPlaceInFile = 1 }
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let taking = Task { await f.model.acceptSuggestion() }
        await Self.settle { f.model.jumpsPastTheVeil >= 1 }
        try #require(f.model.jumpsPastTheVeil == 1, "the catch-up wasn't on its way past the veil's limit")
        // A touch that began and went nowhere: no tap clears it, no swipe reports it.
        f.model.noteInteraction()
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await taking.value
        let aim = try #require(f.page.jumps.last?.locations.totalProgression, "the catch-up sent no jump")
        await Self.settle { abs((Self.kept(f) ?? -1) - aim) < 0.03 }
        #expect(f.model.jumpsPutBack == 0, "the catch-up's own report was taken for a swipe of his and the page put back (\(place))")
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - aim) < 0.03, "the catch-up didn't stand (\(place))")
        #expect(abs((Self.kept(f) ?? -1) - aim) < 0.03, "the place kept isn't the catch-up's: \(Self.kept(f) ?? -1) (\(place))")
        #expect(f.model.showJumpBack, "the catch-up landed but offers no way back (\(place))")
    }

    /// The common catch-up: the Cloud's place three pages on in the file he is reading. Past its veil, a
    /// swipe of his one page on is his move, not the landing's own report: his page stands and is kept,
    /// and no way back is offered (gatefold#173 re-review: a bound in fractions of the book swallowed it).
    @Test(arguments: [false, true]) func aSwipeAPageOnPastACatchUpThreePagesAheadIsHis(counted: Bool) async throws {
        let start = try await Self.midFileStart(evenCount: counted)
        let f = try await S.make(remote: { pub, mapper in
            nonisolated(unsafe) let p = pub
            let positions = try await p.positions().get()
            let k = try #require(positions.firstIndex { ($0.locations.totalProgression ?? 0) > start })
            let aim = positions[k + 2]
            let made = try #require(await mapper.position(for: BookLocation(href: aim.href.string, progression: aim.locations.progression ?? 0), at: Date()))
            return ReadingPosition(cfi: try #require(made.cfi), pointer: "pbr:/external##" + (made.cfi ?? ""),
                                   totalProgression: aim.locations.totalProgression ?? 0, updated: Date(), source: .pocketBookNative)
        }, book: { $0.totalProgression = start; $0.lastOpened = Date().addingTimeInterval(-600) },
           startAt: start, jumpBeat: { await Task.yield() })
        defer { f.model.close() }
        // Before the open loads its counts.
        if counted { try await Self.countsLikeADevice(f) }
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.checkRemote()
        try #require(f.model.suggestion != nil, "the Cloud's place is offered")
        nonisolated(unsafe) let p = f.publication
        let positions = try await p.positions().get()
        let here = try #require(f.page.currentLocation)
        let at = try #require(positions.lastIndex { ($0.locations.totalProgression ?? 0) <= (here.locations.totalProgression ?? 0) })
        let next = positions[at + 1]
        let aim = positions[at + 3]
        try #require(next.href == here.href && aim.href == here.href, "his page, the next and the Cloud's aren't one file")
        // At two positions a column, an even count keeps his next page and the Cloud's a whole column apart.
        if counted { try #require(positions.filter { $0.href == here.href }.count % 2 == 0, "an odd count can put his next page on the Cloud's") }
        f.model.forceReady()
        for _ in 0..<1_000 where !f.model.pageReady { try? await Task.sleep(for: .milliseconds(10)) }
        try #require(f.model.pageReady, "the first page never showed")
        if counted { try await Self.countScreens(f) }
        f.page.dropStandby()
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let taking = Task { await f.model.acceptSuggestion() }
        await Self.settle { f.model.jumpsPastTheVeil >= 1 }
        try #require(f.model.jumpsPastTheVeil == 1, "the catch-up wasn't on its way past the veil's limit")
        // He swipes a page on: Readium moves itself and tells the reader.
        f.page.currentLocation = next
        f.model.noteInteraction()
        await f.model.locationDidChange(next)
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.pageStartsBefore = 0
        f.page.releaseJumps()
        await taking.value
        let mine = next.locations.totalProgression ?? 0
        await Self.settle { abs((f.page.currentLocation?.locations.totalProgression ?? -1) - mine) < 0.00001 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - mine) < 0.00001, "the late catch-up moved the page off his swipe")
        #expect(abs((Self.kept(f) ?? -1) - mine) < 0.001, "the place kept isn't his swipe: \(Self.kept(f) ?? -1), his \(mine), the Cloud's \(aim.locations.totalProgression ?? -1)")
        #expect(!f.model.showJumpBack, "a way back is offered for a catch-up he never saw land")
    }

    /// The same past a file's end: the Cloud's place a few pages into the next chapter, and his swipe from
    /// this file's last page onto the next file's first page. That first page is not the landing's first
    /// step (a jump names its file's first page first): his page before it was the file just before, so
    /// the swipe is his (gatefold#173 re-review).
    @Test func aSwipeOntoTheNextChapterPastACatchUpThereIsHis() async throws {
        let f = try await S.make(remote: { pub, mapper in
            nonisolated(unsafe) let p = pub
            let positions = try await p.positions().get()
            let j = try #require(positions.indices.first { $0 > 0 && $0 + 2 < positions.count && (positions[$0].locations.totalProgression ?? 0) > 0.05 && positions[$0].href != positions[$0 - 1].href && positions[$0 + 2].href == positions[$0].href })
            let aim = positions[j + 2]
            let made = try #require(await mapper.position(for: BookLocation(href: aim.href.string, progression: aim.locations.progression ?? 0), at: Date()))
            return ReadingPosition(cfi: try #require(made.cfi), pointer: "pbr:/external##" + (made.cfi ?? ""),
                                   totalProgression: aim.locations.totalProgression ?? 0, updated: Date(), source: .pocketBookNative)
        }, book: { $0.totalProgression = 0.05; $0.lastOpened = Date().addingTimeInterval(-600) },
           startAt: 0.05, jumpBeat: { await Task.yield() })
        defer { f.model.close() }
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        nonisolated(unsafe) let p = f.publication
        let positions = try await p.positions().get()
        let j = try #require(positions.indices.first { $0 > 0 && $0 + 2 < positions.count && (positions[$0].locations.totalProgression ?? 0) > 0.05 && positions[$0].href != positions[$0 - 1].href && positions[$0 + 2].href == positions[$0].href })
        let last = positions[j - 1], first = positions[j]
        try #require((first.locations.progression ?? 1) == 0 && positions[j + 2].href == first.href, "the next file's first page and the Cloud's place aren't one file")
        // He has read on to this file's last page.
        f.page.currentLocation = last
        f.model.noteInteraction()
        await f.model.locationDidChange(last)
        await f.model.checkRemote()
        try #require(f.model.suggestion != nil, "the Cloud's place is offered")
        f.model.forceReady()
        for _ in 0..<1_000 where !f.model.pageReady { try? await Task.sleep(for: .milliseconds(10)) }
        try #require(f.model.pageReady, "the first page never showed")
        f.page.dropStandby()
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let taking = Task { await f.model.acceptSuggestion() }
        await Self.settle { f.model.jumpsPastTheVeil >= 1 }
        try #require(f.model.jumpsPastTheVeil == 1, "the catch-up wasn't on its way past the veil's limit")
        // He swipes on, onto the next chapter's first page.
        f.page.currentLocation = first
        f.model.noteInteraction()
        await f.model.locationDidChange(first)
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.pageStartsBefore = 0
        f.page.releaseJumps()
        await taking.value
        let mine = first.locations.totalProgression ?? 0
        await Self.settle { abs((f.page.currentLocation?.locations.totalProgression ?? -1) - mine) < 0.00001 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - mine) < 0.00001, "the late catch-up moved the page off his swipe onto the next chapter")
        #expect(abs((Self.kept(f) ?? -1) - mine) < 0.001, "the place kept isn't his swipe: \(Self.kept(f) ?? -1), his \(mine)")
        #expect(!f.model.showJumpBack, "a way back is offered for a catch-up he never saw land")
    }

    /// A catch-up overtaken by a turn or a swipe of his while it is past the veil's limit offers no way
    /// back (he never saw it land) and writes nothing of the Cloud's when it comes back late: no Cloud
    /// place kept, no Cloud scale noted (gatefold#173 re-review). A swipe counts no move, so the landing
    /// must give way to his steps too. The Cloud's place as a percent and as exact words.
    @Test(arguments: ["percent", "exact"], ["turn", "swipe"]) func aCatchUpEndedQuietlyOffersNoWayBack(place: String, how: String) async throws {
        let f = try await S.make(remote: { pub, mapper in
            place == "percent" ? ReadingPosition(cfi: nil, totalProgression: 0.7, updated: Date(), source: .pocketBookNative)
                : try await S.inkPadPlace(pub, mapper, index: 12, percent: 40)
        }, book: { $0.totalProgression = 0.05; $0.lastOpened = Date().addingTimeInterval(-600) },
           startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.checkRemote()
        try #require(f.model.suggestion != nil, "the Cloud's place is offered")
        // The first page shown, as the host's reveal does (no host here). This only bounds the reveal: it
        // never kept these catch-ups from going (the loaded standby did, below).
        f.model.forceReady()
        for _ in 0..<1_000 where !f.model.pageReady { try? await Task.sleep(for: .milliseconds(10)) }
        try #require(f.model.pageReady, "the first page never showed")
        // The Cloud place's page loading behind this one never loads either: the host drops it 1.5 s
        // after the tap and jumps the plain way. Left in place, the catch-up swaps it in, sends no jump
        // and never meets the hung load (every run of these tests before this line).
        f.page.dropStandby()
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let taking = Task { await f.model.acceptSuggestion() }
        await Self.settle { f.model.jumpsPastTheVeil >= 1 }
        #expect(f.model.jumpsPastTheVeil == 1, "the catch-up wasn't on its way past the veil's limit (jumps sent \(f.page.jumps.count), page ready \(f.model.pageReady))")
        let next = try #require(await S.locate(f.publication, 0.06))
        f.page.currentLocation = next
        if how == "turn" {
            f.model.userTurnedPage()
        } else {
            f.model.noteInteraction()
            await f.model.locationDidChange(next)
        }
        await Self.settle { abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001 }
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.pageStartsBefore = 0
        f.page.releaseJumps()
        await taking.value
        #expect(f.app.library.book(bookID)?.cloudScale == nil, "the late catch-up noted the Cloud's scale over his \(how)")
        await Self.settle { abs((f.page.currentLocation?.locations.totalProgression ?? -1) - (next.locations.totalProgression ?? 0)) < 0.00001 }
        #expect(abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001, "the place kept isn't his turn")
        #expect(!f.model.showJumpBack, "a way back is offered for a catch-up he never saw land (\(how))")
        f.model.close()
    }

    /// A jump of his made while another is still on its way past the veil's limit gets a limit of its
    /// own: a second load that never ends doesn't hold the screen either (gatefold#173 re-review).
    /// `reportsFirst`: Readium reports each jump's page before the jump returns, so the first jump's late
    /// report comes before anything knows it was overtaken.
    @Test(arguments: [false, true]) func aSecondJumpWhileOneIsPastTheVeilsLimitHasItsOwnLimit(reportsFirst: Bool) async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        f.page.reportsBeforeReturn = reportsFirst
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let first = Task { await f.model.go(toProgression: 0.7, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 1 }
        #expect(f.model.jumpsPastTheVeil == 1, "the first jump wasn't past the veil's limit")
        let second = Task { await f.model.go(toProgression: 0.5, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 2 }
        #expect(f.model.jumpsPastTheVeil == 2, "the second hung jump held the screen with no limit")
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.releaseJumps()
        await first.value
        await second.value
        // The newer jump's page stands and is kept; the first, overtaken, leaves no way back of its own.
        await Self.settle { abs((Self.kept(f) ?? -1) - 0.5) < 0.03 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - 0.5) < 0.03, "the second jump's page didn't stand")
        #expect(abs((Self.kept(f) ?? -1) - 0.5) < 0.03, "the place kept isn't the second jump's")
        #expect(f.model.showJumpBack && abs((f.model.backLocator?.locations.totalProgression ?? -1) - 0.05) < 0.03,
                "the way back isn't to the page he left")
        f.model.close()
    }

    /// Readium reports each jump's page before it returns, and the overtaken first jump's report is slow
    /// to write: the newest jump, back past its veil, keeps its page, and the slow write yields to it.
    @Test func aSlowLateReportWriteYieldsToTheNewestJumpPastTheVeil() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        f.page.reportsBeforeReturn = true
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let first = Task { await f.model.go(toProgression: 0.7, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 1 }
        let second = Task { await f.model.go(toProgression: 0.5, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 2 }
        try #require(f.model.jumpsPastTheVeil == 2, "the jumps weren't both past the veil's limit")
        // The next write (the first jump's late report) is held before it maps its position. It keeps its
        // own report (0.7): nothing contests it yet, and the page can't be measured, so it never takes the
        // second jump's page as the one on screen. Only the write order can stop it.
        f.page.pageUnmeasured = true
        final class Gate { var armed = true; var calls = 0; var held: CheckedContinuation<Void, Never>? }
        let gate = Gate()
        defer { gate.held?.resume(); f.model.close() }
        f.model.placeWriteWait = {
            gate.calls += 1
            guard gate.armed else { return }
            gate.armed = false
            await withCheckedContinuation { gate.held = $0 }
        }
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        // Only the first jump's load comes in, so the write held is its late report's: the second is still
        // out. Released together, either can resume first (the newest first is the next test's order).
        try #require(f.page.heldJumps == 2, "both jumps weren't still out (\(f.page.heldJumps) held)")
        f.page.releaseOldestJump()
        for _ in 0..<10_000 where gate.held == nil { await Task.yield() }
        try #require(gate.held != nil, "the late report's write was never on its way")
        try #require(gate.calls == 1 && f.page.heldJumps == 1, "the held write isn't the late report's (\(gate.calls) writes, \(f.page.heldJumps) jumps out)")
        f.page.releaseJumps()
        // Bounded, never awaited: if the held write were the newest jump's own, waiting on it would hang.
        await Self.settle { abs((Self.kept(f) ?? -1) - 0.5) < 0.03 }
        let keptBeforeRelease = Self.kept(f) ?? -1
        // A later report's write follows and keeps the second jump's page again, so the end state alone
        // can't tell whether the late write landed: the next write waits at the gate while the late one runs.
        // Through the gate so far: the late write (held) and the second jump's own write (its keep above).
        // A third would be the later report's, gone by unheld: it could put 0.5 back before the look below.
        try #require(gate.calls == 2, "a later write passed the gate before it was re-armed (\(gate.calls) writes)")
        gate.armed = true
        gate.held?.resume()
        gate.held = nil
        for _ in 0..<10_000 where gate.held == nil { await Task.yield() }
        await Self.settle { abs((Self.kept(f) ?? -1) - 0.5) >= 0.03 }
        let keptAfterLateWrite = Self.kept(f) ?? -1
        gate.armed = false
        gate.held?.resume()
        gate.held = nil
        #expect(abs(keptAfterLateWrite - 0.5) < 0.03, "the slow late write kept \(keptAfterLateWrite) over the second jump before any later write")
        await second.value
        await first.value
        #expect(abs(keptBeforeRelease - 0.5) < 0.03, "the newest jump's keep didn't land while the late write was held: \(keptBeforeRelease)")
        await Self.settle { abs((Self.kept(f) ?? -1) - 0.5) >= 0.03 }
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - 0.5) < 0.03, "the second jump's page didn't stand")
        #expect(abs((Self.kept(f) ?? -1) - 0.5) < 0.03, "the slow late write kept \(Self.kept(f) ?? -1) over the second jump")
    }

    /// The same two jumps, the newest one's load back first: its report's write is slow, and the overtaken
    /// jump lands meanwhile, before the newest is back. The newest jump, back onto that late page, sends its
    /// own again and that is kept (at bc8243d the late page stood and was kept as his place). `late` 0.5003:
    /// the overtaken jump lands on the newest one's page, which is his as it is, and nothing is sent again.
    @Test(arguments: [0.7, 0.5003]) func aLateLandingWhileTheNewestJumpsWriteIsSlowGoesBackToTheNewestPage(late: Double) async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        f.page.reportsBeforeReturn = true
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let first = Task { await f.model.go(toProgression: late, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 1 }
        let second = Task { await f.model.go(toProgression: 0.5, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 2 }
        try #require(f.model.jumpsPastTheVeil == 2, "the jumps weren't both past the veil's limit")
        final class Gate { var armed = true; var calls = 0; var held: CheckedContinuation<Void, Never>? }
        let gate = Gate()
        defer { gate.held?.resume(); f.model.close() }
        f.model.placeWriteWait = {
            gate.calls += 1
            guard gate.armed else { return }
            gate.armed = false
            await withCheckedContinuation { gate.held = $0 }
        }
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        try #require(f.page.heldJumps == 2, "both jumps weren't still out (\(f.page.heldJumps) held)")
        // The newest jump's load comes in alone: its report's write is the one held.
        f.page.releaseNewestJump()
        for _ in 0..<10_000 where gate.held == nil { await Task.yield() }
        try #require(gate.held != nil && gate.calls == 1 && f.page.heldJumps == 1, "the newest jump's report's write was never held (\(gate.calls) writes, \(f.page.heldJumps) jumps out)")
        // The overtaken jump lands while that write is held, the newest jump not yet back: it is done before
        // the newest one returns, and its late page is on screen.
        f.page.releaseJumps()
        await first.value
        try #require(gate.held != nil && gate.calls == 1, "the newest jump's write wasn't still held when the overtaken one was done (\(gate.calls) writes)")
        try #require(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - late) < 0.001, "the overtaken jump's late page isn't on screen")
        let putBackBefore = f.model.jumpsPutBack
        gate.held?.resume()
        gate.held = nil
        await second.value
        #expect(f.model.jumpsPutBack == putBackBefore + (late > 0.6 ? 1 : 0), "the newest jump's own page was sent again \(f.model.jumpsPutBack - putBackBefore) times")
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - 0.5) < 0.03, "the overtaken jump's late page stood over the newest jump's")
        #expect(abs((Self.kept(f) ?? -1) - 0.5) < 0.03, "the place kept isn't the newest jump's: \(Self.kept(f) ?? -1)")
    }

    /// Three jumps past the veil's limit, the oldest one's late report written slowly while the newest is
    /// still out, and the middle one back before the newest: the newest jump's page stands and is kept,
    /// never the oldest's late report (gatefold#195 review).
    @Test func threeJumpsPastTheVeilKeepTheNewestOverAnOldLateReport() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        f.page.reportsBeforeReturn = true
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let a = Task { await f.model.go(toProgression: 0.7, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 1 }
        let b = Task { await f.model.go(toProgression: 0.3, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 2 }
        let c = Task { await f.model.go(toProgression: 0.5, rememberBack: true) }
        await Self.settle { f.model.jumpsPastTheVeil == 3 }
        try #require(f.model.jumpsPastTheVeil == 3 && f.page.heldJumps == 3, "the jumps weren't all past the veil's limit")
        final class Gate { var armed = true; var calls = 0; var held: CheckedContinuation<Void, Never>? }
        let gate = Gate()
        defer { gate.held?.resume(); f.model.close() }
        f.model.placeWriteWait = {
            gate.calls += 1
            guard gate.armed else { return }
            gate.armed = false
            await withCheckedContinuation { gate.held = $0 }
        }
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        // The oldest jump's load comes in: its late report's write is held.
        f.page.releaseOldestJump()
        for _ in 0..<10_000 where gate.held == nil { await Task.yield() }
        try #require(gate.held != nil && gate.calls == 1 && f.page.heldJumps == 2, "the oldest jump's late write wasn't held (\(gate.calls) writes)")
        // The middle one comes back while the newest is still out.
        f.page.releaseOldestJump()
        await b.value
        try #require(f.page.heldJumps == 1, "the newest jump wasn't still out")
        f.page.releaseJumps()
        await c.value
        gate.held?.resume()
        gate.held = nil
        await a.value
        #expect(abs((f.page.currentLocation?.locations.totalProgression ?? -1) - 0.5) < 0.03, "the newest jump's page didn't stand")
        #expect(abs((Self.kept(f) ?? -1) - 0.5) < 0.03, "the place kept isn't the newest jump's: \(Self.kept(f) ?? -1)")
    }

    /// A bookmark's jump ended quietly by a move of his offers no way back, as any other jump
    /// (gatefold#173 re-review).
    @Test func aBookmarkJumpEndedQuietlyOffersNoWayBack() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05, jumpBeat: { await Task.yield() })
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        let mark = try JSONDecoder().decode(Bookmark.self, from: Data("""
            {"id":"\(UUID().uuidString)","anchor":{"href":"x","progression":0.5},"title":"t","totalProgression":0.7,"created":0}
            """.utf8))
        f.page.holdsJumps = true
        f.page.loadingChapter = true
        let jump = Task { await f.model.go(to: mark) }
        await Self.settle { f.model.jumpsPastTheVeil == 1 }
        #expect(f.model.jumpsPastTheVeil == 1, "the bookmark's jump wasn't past the veil's limit")
        let next = try #require(await S.locate(f.publication, 0.06))
        f.page.currentLocation = next
        f.model.userTurnedPage()
        await Self.settle { abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001 }
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        f.page.pageStartsBefore = 0
        f.page.releaseJumps()
        await jump.value
        await Self.settle { abs((f.page.currentLocation?.locations.totalProgression ?? -1) - (next.locations.totalProgression ?? 0)) < 0.00001 }
        #expect(abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001, "the place kept isn't his turn")
        #expect(!f.model.showJumpBack, "a way back is offered for a bookmark jump he never saw land")
        f.model.close()
    }

    /// A Back that does give up (a load that died: no load under way, or one that never ends, or a jump
    /// that comes back but never shows his page) says so on the pill and leaves it up, pointing at his
    /// page, so one more tap tries again; it never just stops (gatefold#170).
    @Test(arguments: ["hung, not loading", "loading forever", "came back short"]) func aBackThatGivesUpSaysSoAndStaysUp(how: String) async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let wayBack = try #require(f.model.backLocator)
        f.model.backBeat = { await Task.yield() }
        // Came back short: every jump opens its file's first page, never his page in it.
        if how == "came back short" { f.page.dropsPlaceInFile = 100_000 } else { f.page.holdsJumps = true }
        f.page.loadingChapter = how == "loading forever"
        let hung = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack { await Task.yield() }
        for _ in 0..<(JumpLanding.reads * 20) where f.model.isGoingBack { await Task.yield() }
        #expect(!f.model.isGoingBack, "a Back whose load died was never given up")
        #expect(f.model.backLabel == "Couldn't go back. Try again", "Back gave up without saying so")
        #expect(f.model.showJumpBack && f.model.backLocator == wayBack, "the way back went away when Back gave up")
        if how == "came back short" {
            await hung.value
            #expect(f.model.backLabel == "Couldn't go back. Try again", "a Back that never showed his page said it got there")
            #expect(f.model.backLocator == wayBack, "the way back now points at the page Back was left on")
            f.page.dropsPlaceInFile = 0
        }
        // One more tap tries again, and the pill says where it goes once more.
        f.page.loadingChapter = false
        f.page.holdsJumps = false
        let before = f.page.jumps.count
        await f.model.goBack()
        #expect(f.page.jumps.count == before + 1, "the next Back made no jump")
        #expect(f.model.backLabel != "Couldn't go back. Try again")
        f.page.releaseJumps()
        await hung.value
        f.model.close()
    }

    /// The pill's "didn't go" clears once it is out of date: on a new jump of his, and when the given-up
    /// trip lands late with no move of his since (the next Back is `aBackThatGivesUpSaysSoAndStaysUp`).
    @Test(arguments: ["a new jump", "the late landing"]) func aGivenUpBacksWordsClear(on what: String) async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        f.model.backBeat = { await Task.yield() }
        f.page.holdsJumps = true
        let hung = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack { await Task.yield() }
        for _ in 0..<(JumpLanding.reads * 20) where f.model.isGoingBack { await Task.yield() }
        #expect(f.model.backLabel == "Couldn't go back. Try again", "Back gave up without saying so")
        f.page.holdsJumps = false
        if what == "a new jump" {
            await f.model.go(toProgression: 0.4, rememberBack: true)
            #expect(f.model.backLabel != "Couldn't go back. Try again", "a new jump's way back still said Back didn't go")
            f.page.releaseJumps()
            await hung.value
        } else {
            f.page.releaseJumps()
            await hung.value
            #expect(f.model.backLabel != "Couldn't go back. Try again", "Back got there late and still said it didn't")
        }
        #expect(f.model.backLabel != "Couldn't go back. Try again")
        f.model.close()
    }

    /// A Back freed by its count, then a jump somewhere else, then the hung Back landing at last: the
    /// page ends where the newer jump took it, not on the stale Back's place.
    @Test func aBackThatLandsLateAfterAnotherJumpLeavesThatJumpsPage() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        f.model.backBeat = { await Task.yield() }
        f.page.holdsJumps = true
        let hung = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack { await Task.yield() }
        for _ in 0..<(JumpLanding.reads * 4) where f.model.isGoingBack { await Task.yield() }
        #expect(!f.model.isGoingBack, "the hung Back was never freed")
        f.page.holdsJumps = false
        // He jumps somewhere else meanwhile (Back would go to the same place as the hung one).
        await f.model.go(toProgression: 0.4, rememberBack: true)
        let chosen = try #require(f.page.currentLocation)
        // Readium lands on the very place it is sent (the put-back is exact, not one page boundary off).
        f.page.pageStartsBefore = 0
        f.page.releaseJumps()
        await hung.value
        let at = f.page.currentLocation?.locations.totalProgression ?? -1
        #expect(abs(at - (chosen.locations.totalProgression ?? 0)) < 0.00001, "the late Back left the page on its own place")
        f.model.close()
    }

    /// A Back freed by its count, then a turn or a swipe of his (no jump of ours), then the hung Back
    /// landing at last: the page ends on the page he turned to, and that is the place kept. Also with
    /// a tap meanwhile that brought no report (swallowed under a veil): the late report is no swipe,
    /// even when Readium reports the page before the jump returns.
    @Test(arguments: ["turn", "swipe", "turn, then a swallowed tap", "turn, then a swallowed tap, reported early",
                      "turn, then a swallowed tap, put back slowly"]) func aBackThatLandsLateAfterHisTurnLeavesHisPage(move: String) async throws {
        let swipe = move == "swipe"
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        f.model.backBeat = { await Task.yield() }
        f.page.holdsJumps = true
        let hung = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack { await Task.yield() }
        for _ in 0..<(JumpLanding.reads * 4) where f.model.isGoingBack { await Task.yield() }
        #expect(!f.model.isGoingBack, "the hung Back was never freed")
        // He turns (or swipes) to the next page meanwhile: Readium moves itself and tells the reader.
        let next = try #require(await S.locate(f.publication, 0.72))
        f.page.currentLocation = next
        if swipe {
            f.model.noteInteraction()
            await f.model.locationDidChange(next)
        } else {
            f.model.userTurnedPage()
            // The turn records its place on its own task: wait for that write, in bounded reads.
            await Self.settle { abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001 }
        }
        if move.contains("tap") { f.model.noteInteraction() }
        f.page.reportsBeforeReturn = move.hasSuffix("early")
        f.page.pageStartsBefore = 0
        // Put back slowly: the late Back's report comes while the page is still being put back.
        f.page.holdsJumps = move.hasSuffix("slowly")
        f.page.releaseJumps()
        if move.hasSuffix("slowly") {
            for _ in 0..<200 { await Task.yield() }
            f.page.holdsJumps = false
            f.page.releaseJumps()
        }
        await hung.value
        await Self.settle {
            abs((f.page.currentLocation?.locations.totalProgression ?? -1) - (next.locations.totalProgression ?? 0)) < 0.00001
                && abs((Self.kept(f) ?? -1) - (next.locations.totalProgression ?? 0)) < 0.001
        }
        let at = f.page.currentLocation?.locations.totalProgression ?? -1
        #expect(abs(at - (next.locations.totalProgression ?? 0)) < 0.00001, "the late Back left the page on its own place")
        let kept = saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.totalProgression ?? -1
        #expect(abs(kept - (next.locations.totalProgression ?? 0)) < 0.001, "the late Back's place was kept")
        f.model.close()
    }

    /// A Back freed by its count that lands late with nothing done since is just his Back, late: the
    /// page and the place kept are where it went, even when Readium reported it before the jump returned.
    @Test func aFreedBackWithNothingSinceKeepsItsPlace() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        await f.model.locationDidChange(try #require(f.page.currentLocation))
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let target = try #require(f.model.backLocator)
        f.model.backBeat = { await Task.yield() }
        f.page.holdsJumps = true
        let hung = Task { await f.model.goBack() }
        for _ in 0..<(JumpLanding.reads * 4) where !f.model.isGoingBack { await Task.yield() }
        for _ in 0..<(JumpLanding.reads * 4) where f.model.isGoingBack { await Task.yield() }
        #expect(!f.model.isGoingBack, "the hung Back was never freed")
        f.page.holdsJumps = false
        f.page.reportsBeforeReturn = true
        f.page.pageStartsBefore = 0
        f.page.releaseJumps()
        await hung.value
        let want = target.locations.totalProgression ?? -1
        await Self.settle {
            abs((f.page.currentLocation?.locations.totalProgression ?? -2) - want) < 0.00001 && abs((Self.kept(f) ?? -1) - want) < 0.001
        }
        let at = f.page.currentLocation?.locations.totalProgression ?? -2
        #expect(abs(at - want) < 0.00001, "the page is not where Back went")
        let kept = saved(f).flatMap { try? Locator(jsonString: $0) }?.locations.totalProgression ?? -1
        #expect(abs(kept - want) < 0.001, "the late Back's place was not kept")
        f.model.close()
    }

    /// A report of the page he has left, delivered late (after his jump's page is on screen, before the
    /// jump's own report), is not his move: his jump's page is the place kept. On CI's iPad (job
    /// 130027739780) a report of the book's first file came 36 ms after a jump landed at 0.309 and was
    /// written as his move; the jump's own report then found the move kept, and the place stayed at 0.
    @Test func aLateReportOfThePageHeLeftIsNotKeptOverHisJump() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        let left = try #require(f.page.currentLocation)
        await f.model.locationDidChange(left)
        f.page.reportsOnGo = false
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let landed = try #require(f.page.currentLocation)
        try #require(abs((landed.locations.totalProgression ?? -1) - 0.7) < 0.03, "the jump didn't land")
        // Readium's report of the page he left comes late, then the jump's own.
        await f.model.locationDidChange(left)
        await f.model.locationDidChange(landed)
        await Self.settle { abs((Self.kept(f) ?? -1) - 0.7) < 0.03 }
        #expect(abs((Self.kept(f) ?? -1) - 0.7) < 0.03, "a late report of the page he left was kept over his jump, at \(Self.kept(f) ?? -1)")
        f.model.close()
    }

    /// Two jumps before the first is kept: a late report of the first page he left still isn't his move.
    @Test func aLateReportOfThePageLeftBeforeTwoJumpsIsNotKept() async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        await f.model.load()
        let left = try #require(f.page.currentLocation)
        await f.model.locationDidChange(left)
        f.page.reportsOnGo = false
        await f.model.go(toProgression: 0.4, rememberBack: true)
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let landed = try #require(f.page.currentLocation)
        await f.model.locationDidChange(left)
        await f.model.locationDidChange(landed)
        let at = landed.locations.totalProgression ?? -1
        await Self.settle { abs((Self.kept(f) ?? -1) - at) < 0.001 }
        #expect(abs((Self.kept(f) ?? -1) - at) < 0.001, "a late report of the first page left was kept, at \(Self.kept(f) ?? -1)")
        f.model.close()
    }

    /// The late-report rule (gatefold#174) never drops a real move of his. It names only an exact page a
    /// jump left, while Readium names another, before the jump is kept, with no touch. Each case has the
    /// page's own geometry (`pageRange`) lagging on the page he left:
    /// - "turn": a turn of his right after the jump, reported before the geometry caught up;
    /// - "new file": the jump's first report is its new file;
    /// - "scroll": scroll mode, two scrolls of his, each touch with its report;
    /// - "scroll back": scroll mode, his scroll straight back to the exact page the jump left;
    /// - "Readium names it": no touch, and Readium itself names the page left (a jump that stayed on it),
    ///   so only the rule's own check on Readium's page keeps it.
    @Test(arguments: ["turn", "new file", "scroll", "scroll back", "Readium names it"])
    func aMoveOfHisAfterAJumpIsStillKept(how: String) async throws {
        let f = try await S.make(remote: { _, _ in nil }, startAt: 0.05)
        if how.hasPrefix("scroll") { f.model.setPreferences { $0.pageTurn = .scroll } }
        await f.model.load()
        let left = try #require(f.page.currentLocation)
        await f.model.locationDidChange(left)
        f.page.reportsOnGo = false
        await f.model.go(toProgression: 0.7, rememberBack: true)
        let landed = try #require(f.page.currentLocation)
        f.page.shownLocation = left
        let want: Locator
        switch how {
        case "turn":
            want = try #require(await S.locate(f.publication, 0.71))
            f.page.currentLocation = want
            f.model.userTurnedPage()
            await f.model.locationDidChange(want)
        case "new file":
            #expect(landed.href != left.href, "the jump stayed in the file he left")
            want = landed
            await f.model.locationDidChange(landed)
        case "scroll":
            let first = try #require(await S.locate(f.publication, 0.72))
            want = try #require(await S.locate(f.publication, 0.73))
            f.page.currentLocation = first
            f.model.noteInteraction()
            await f.model.locationDidChange(first)
            f.page.currentLocation = want
            f.model.noteInteraction()
            await f.model.locationDidChange(want)
        case "scroll back":
            want = left
            f.page.currentLocation = left
            f.model.noteInteraction()
            await f.model.locationDidChange(left)
        default:
            want = left
            f.page.currentLocation = left
            await f.model.locationDidChange(left)
        }
        let at = want.locations.totalProgression ?? -1
        await Self.settle { abs((Self.kept(f) ?? -1) - at) < 0.001 }
        #expect(abs((Self.kept(f) ?? -1) - at) < 0.001, "his \(how) wasn't kept: \(Self.kept(f) ?? -1), not \(at)")
        f.model.close()
    }

    /// The place kept for the book, as a total progression.
    private static func kept(_ f: S.Fixture) -> Double? {
        f.app.library.book(S.frankenstein.fastHash)?.locatorJSON.flatMap { try? Locator(jsonString: $0) }?.locations.totalProgression
    }

    /// A screen page holding two of Readium's positions, as on a device (one to two each), counted into a
    /// store of this reader's own: counts saved to the shared one would reach every other fixture.
    /// A place past the book's first pages with three more positions after it in its own file, so his next
    /// page and a Cloud place three on are one file: 0.05 sits near a file's end in this book. `evenCount`:
    /// a file of an even number of positions (two to a column when counted).
    private static func midFileStart(evenCount: Bool) async throws -> Double {
        nonisolated(unsafe) let p = try await S.publication()
        let positions = try await p.positions().get()
        let counts = Dictionary(grouping: positions, by: { $0.href.string }).mapValues(\.count)
        let i = try #require(positions.indices.first { i in
            i > 0 && i + 3 < positions.count && (positions[i].locations.totalProgression ?? 0) > 0.05
                && positions[i - 1].href == positions[i].href && positions[i + 3].href == positions[i].href
                && (!evenCount || (counts[positions[i].href.string] ?? 1) % 2 == 0)
        }, "no file with room for his page, the next and the Cloud's")
        return try #require(positions[i].locations.totalProgression)
    }

    private static func countsLikeADevice(_ f: ReaderSyncTests.Fixture) async throws {
        nonisolated(unsafe) let p = f.publication
        let positions = try await p.positions().get()
        let perFile = Dictionary(grouping: positions, by: { $0.href.string }).mapValues { max(1, $0.count / 2) }
        f.page.countsColumns = { perFile[$0] ?? 1 }
    }

    /// The book's screen pages counted (the page counts each chapter at once): waited on in reads.
    private static func countScreens(_ f: ReaderSyncTests.Fixture) async throws {
        for _ in 0..<500 where f.model.screenPages?.isComplete != true { try? await Task.sleep(for: .milliseconds(10)) }
        try #require(f.model.screenPages?.isComplete == true, "the screen pages were never counted")
        let here = try #require(f.page.currentLocation?.locations.totalProgression)
        try #require(f.model.screenPage(atTotal: here) != nil, "no screen page for his page")
    }

    /// Work that runs on its own tasks (a turn's write, a late Back's report) lands in its own time: wait
    /// until `done` holds, in reads 10 ms apart for at most 2 s, then a quiet 100 ms more so a late
    /// wrong write still shows in the checks that follow.
    private static func settle(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(100))
    }
}

/// Holds whoever waits on it until it is opened, and says whether anyone is waiting.
@MainActor private final class PictureGate {
    private(set) var waiting = false
    private var opened = false
    func wait() async {
        waiting = true
        while !opened { await Task.yield() }
        waiting = false
    }
    func open() { opened = true }
}

/// Beats a second long on a clock of their own: what a device under load does to a 200 ms sleep, stretched
/// further so a limit kept in beats shows at once.
@MainActor private final class StretchedBeats {
    /// The veil's limit in these beats, and the one beat it may take to notice.
    static let limit = Int(JumpLanding.veilLimit.components.seconds) + 1
    var beats = 0
    private let start = ContinuousClock.now
    var now: ContinuousClock.Instant { start + .seconds(beats) }
    /// Whether the veil has let go. Read at each beat: the first beat after the let-go marks the clock as it
    /// was at the let-go, before that beat counts.
    var hasLetGo: @MainActor () -> Bool = { false }
    /// The beats on the clock when the veil let go. Read after the let-go instead, the count takes in the
    /// beats the trip goes on making until the test's own turn comes: #816's Unit run 46584578681 read 7
    /// while the reader logged its veil letting go after 5 beats (5.0 s).
    private(set) var atLetGo: Int?
    /// One beat a second long.
    func tick() {
        if atLetGo == nil, hasLetGo() { atLetGo = beats }
        beats += 1
    }
    /// The beats from `before` to the let-go (to now, when no beat has come since the let-go).
    func beatsToTheLetGo(from before: Int) -> Int { (atLetGo ?? beats) - before }
}
