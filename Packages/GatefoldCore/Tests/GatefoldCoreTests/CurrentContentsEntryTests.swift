import Testing
@testable import GatefoldCore

@Suite("The contents entry the reader is in")
struct CurrentContentsEntryTests {
    // Pride and Prejudice's shape (Gutenberg): several chapters per file, each one an anchor, and a file of its own
    // with a sub-entry under it.
    let contents = CurrentContentsEntry(entries: [
        .init(id: 0, href: "OEBPS/part1.xhtml", fragment: "ch1", level: 0),
        .init(id: 1, href: "OEBPS/part1.xhtml", fragment: "ch2", level: 0),
        .init(id: 2, href: "OEBPS/part2.xhtml", fragment: "ch19", level: 0),
        .init(id: 3, href: "OEBPS/part2.xhtml", fragment: "ch20", level: 0),
        .init(id: 4, href: "OEBPS/appendix.xhtml", fragment: nil, level: 0),
        .init(id: 5, href: "OEBPS/appendix.xhtml", fragment: "notes", level: 1),
    ])

    @Test func theAnchorAboveTheFirstLineNamesIt() {
        #expect(contents.id(href: "OEBPS/part2.xhtml", fragment: "ch20") { nil } == 3)
        #expect(contents.id(href: "OEBPS/part1.xhtml", fragment: "ch1") { nil } == 0)
    }

    @Test func aSubEntrysAnchorWinsOverItsFilesOwnEntry() {
        #expect(contents.id(href: "OEBPS/appendix.xhtml", fragment: "notes") { nil } == 5)
    }

    @Test func withNoAnchorTheFilesOwnEntryNamesIt() {
        #expect(contents.id(href: "OEBPS/appendix.xhtml", fragment: nil) { nil } == 4)
        #expect(contents.id(href: "OEBPS/appendix.xhtml", fragment: "not-in-the-contents") { nil } == 4)
    }

    @Test func readiumsHrefsMatchWithASlashFragmentOrEscapes() {
        #expect(contents.id(href: "/OEBPS/part2.xhtml#x", fragment: "ch19") { nil } == 2)
        let escaped = CurrentContentsEntry(entries: [.init(id: 7, href: "OEBPS/chapter%201.xhtml", fragment: nil, level: 0)])
        #expect(escaped.id(href: "OEBPS/chapter 1.xhtml", fragment: nil) { nil } == 7)
    }

    @Test func otherwiseTheChapterByProgressionNamesIt() {
        // part1 has no entry of its own, so an anchor the contents don't list falls to the chapter by progression:
        // the second top-level entry.
        #expect(contents.id(href: "OEBPS/part1.xhtml", fragment: "unlisted") { 1 } == 1)
        #expect(contents.id(href: nil, fragment: nil) { 4 } == 4)
    }

    @Test func theChapterIndexCountsTopLevelEntriesOnly() {
        // Index 4 would be the sub-entry if every entry counted; there are only five top-level entries.
        #expect(contents.id(href: nil, fragment: nil) { 5 } == nil)
        #expect(contents.id(href: nil, fragment: nil) { -1 } == nil)
    }

    @Test func beforeTheFirstChapterNoEntryIsCurrent() {
        #expect(contents.id(href: "OEBPS/cover.xhtml", fragment: nil) { nil } == nil)
        #expect(CurrentContentsEntry(entries: []).id(href: "OEBPS/part1.xhtml", fragment: "ch1") { 0 } == nil)
    }

    @Test func theChapterIsAskedOnlyWhenThePageNamesNoEntry() {
        var asked = 0
        _ = contents.id(href: "OEBPS/part2.xhtml", fragment: "ch19") { asked += 1; return 0 }
        #expect(asked == 0)
        _ = contents.id(href: "OEBPS/cover.xhtml", fragment: nil) { asked += 1; return 0 }
        #expect(asked == 1)
    }
}
