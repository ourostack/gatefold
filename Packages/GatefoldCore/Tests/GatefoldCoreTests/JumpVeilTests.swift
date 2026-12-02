import Testing
@testable import GatefoldCore

/// A jump within the document on screen puts up no veil. Ten search jumps inside the chapter he was reading never
/// laid the chapter out again (probe run 46685892098: the page's width, columns and viewport the same before the ask
/// and after the lift, every time), yet each held the screen behind a veil for 1.0 to 1.5 s, most of it picturing the
/// old page and then the new one. A jump into another document still loads and lays it out, so it keeps its veil.
@MainActor
struct JumpVeilTests {
    @Test func aJumpWithinTheDocumentOnScreenPutsUpNoVeil() {
        #expect(!JumpLanding.veils(from: "OEBPS/1342-h-4.htm.html", to: "OEBPS/1342-h-4.htm.html"))
    }

    @Test func theSameDocumentNamedWithAFragmentOrALeadingSlashIsStillTheSame() {
        #expect(!JumpLanding.veils(from: "/OEBPS/1342-h-4.htm.html", to: "OEBPS/1342-h-4.htm.html#pgepubid00017"))
    }

    @Test func aJumpIntoAnotherDocumentKeepsItsVeil() {
        #expect(JumpLanding.veils(from: "OEBPS/1342-h-4.htm.html", to: "OEBPS/1342-h-5.htm.html"))
    }

    @Test func aJumpWithNoDocumentOnScreenKeepsItsVeil() {
        #expect(JumpLanding.veils(from: nil, to: "OEBPS/1342-h-4.htm.html"))
    }
}
