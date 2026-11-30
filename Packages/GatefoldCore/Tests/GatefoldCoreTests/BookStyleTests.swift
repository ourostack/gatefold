import Testing
@testable import GatefoldCore

@Suite struct BookStyleTests {
    @Test func goesAtTheEndOfTheHead() {
        let html = "<html><head><link rel=\"stylesheet\" href=\"0.css\"/></head><body><p>Hi</p></body></html>"
        let out = BookStyle.inject(into: html)
        let style = out.range(of: "gatefold-book-style")!
        #expect(out.range(of: "0.css")!.lowerBound < style.lowerBound)
        #expect(style.lowerBound < out.range(of: "</head>")!.lowerBound)
        #expect(out.hasSuffix("<body><p>Hi</p></body></html>"))
    }

    @Test func onlyOnce() {
        let once = BookStyle.inject(into: "<head></head>")
        #expect(BookStyle.inject(into: once) == once)
    }

    @Test func leavesAHeadlessDocumentAlone() {
        #expect(BookStyle.inject(into: "<p>no head</p>") == "<p>no head</p>")
    }

    @Test func hidesOnlyFiguresWithoutAPicture() {
        #expect(BookStyle.css.contains(":not(:has(img"))
    }

    @Test func aLateLayoutHidesTheBodyUntilItsTimeAfterTheLoad() {
        let out = BookStyle.layingOutLate("<html><head></head><body><p>Hi</p></body></html>", seconds: 1.5)
        let late = out.range(of: "gatefold-late-layout")!
        #expect(late.lowerBound < out.range(of: "</head>")!.lowerBound)
        #expect(out.contains("body { display: none !important; }"))
        #expect(out.contains("addEventListener('load'"))
        #expect(out.contains("}, 1500); });"))
        #expect(out.hasSuffix("<body><p>Hi</p></body></html>"))
        // XHTML: nothing an XML parser would take for markup or an entity.
        let script = out[out.range(of: "<script>")!.upperBound ..< out.range(of: "</script>")!.lowerBound]
        #expect(!script.contains("&") && !script.contains("<"))
    }

    @Test func lateParagraphsKeepTheFirstHalfAndShowTheRestAfterTheirTime() {
        let out = BookStyle.layingOutParagraphsLate("<html><head></head><body><p>Hi</p></body></html>", seconds: 6)
        #expect(out.range(of: "gatefold-late-paragraphs")!.lowerBound < out.range(of: "</head>")!.lowerBound)
        #expect(out.contains("for (var i = Math.ceil(ps.length / 2); ps.length > i; i++)"))
        #expect(out.contains("}, 6000); });"))
        #expect(out.hasSuffix("<body><p>Hi</p></body></html>"))
        let script = out[out.range(of: "<script>")!.upperBound ..< out.range(of: "</script>")!.lowerBound]
        #expect(!script.contains("&") && !script.contains("<"))
        #expect(BookStyle.layingOutParagraphsLate(out, seconds: 6) == out)
    }

    @Test func aLateLayoutOnlyOnceAndNeverWithoutAHead() {
        let once = BookStyle.layingOutLate("<head></head>", seconds: 1)
        #expect(BookStyle.layingOutLate(once, seconds: 1) == once)
        #expect(BookStyle.layingOutLate("<p>no head</p>", seconds: 1) == "<p>no head</p>")
    }

    @Test func chaptersOnly() {
        #expect(BookStyle.applies(toPath: "OEBPS/ch1.xhtml"))
        #expect(BookStyle.applies(toPath: "OEBPS/1342-h-13.htm.html"))
        #expect(!BookStyle.applies(toPath: "OEBPS/0.css"))
        #expect(!BookStyle.applies(toPath: "OEBPS/cover.jpg"))
    }
}
