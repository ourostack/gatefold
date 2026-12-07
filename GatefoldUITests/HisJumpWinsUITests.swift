import XCTest

/// His newest move wins over the app's own work and over an older jump of his still on its way. Chapters are served late
/// once the page shows (`-GatefoldSlowChapterSeconds`), as on a slow device, and the app makes the moves itself
/// (`-GatefoldProbeJumps`), at set times a finger can't keep to.
@MainActor
final class HisJumpWinsUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    override func tearDown() { app?.terminate() }

    private func el(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func value(_ id: String) -> String { el(id).valueText() }

    /// Reads of the app until `done`, each at least 0.2 s apart; the hang guard only catches a hang.
    private func readsUntil(reads: Int, _ done: () -> Bool) -> Bool {
        let guardEnds = Date().addingTimeInterval(HangGuard.seconds(reads: reads))
        for _ in 0..<reads {
            if AppGone.ended(app, "readsUntil") { return false }
            if done() { return true }
            if Date() > guardEnds { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    /// Two quick scrubs into two slow chapters: the second is made while the first's veil still pictures the page, so
    /// it is sent first. Before, the first was sent after it, by a fresh page, and its late landing put the page back
    /// on the page he started from (run 47300904845: h-1@0.56667, neither jump's).
    func testTwoQuickJumpsIntoTwoSlowChaptersLandOnTheSecond() {
        let what = "two quick jumps into two chapters"
        launch(["-GatefoldProbeJumps", "0.3@0,0.7@0.15", "-GatefoldSlowChapterSeconds", "3"])
        _ = probeDone(what)
        let targets = self.targets(what, count: 2)
        stillOn(what, targets.last ?? "?", over: 6)
    }

    /// A scrub straight after the book opens, into a slow chapter, while the open's own work (its landing guard, its
    /// settle, its count) is still under way: the page goes where he scrubbed and stays there.
    func testAScrubStraightAfterOpeningIntoASlowChapterStays() {
        let what = "a scrub straight after opening"
        launch(["-GatefoldProbeJumps", "0.7@0", "-GatefoldSlowChapterSeconds", "3"])
        _ = probeDone(what)
        let targets = self.targets(what, count: 1)
        stillOn(what, targets.last ?? "?", over: 6)
    }

    /// Two quick scrubs into two slow chapters, the second made while the first's chapter is held (`@held`), so its page
    /// is hidden on its way and the second goes by a reload: a fresh page made at its place and swapped in. Readium's
    /// fresh navigator names its file's start while the page stands at the jump's place, as on main's iPad (App run
    /// 47455350788: the page at h-11 @0.41855, Readium at h-11 @0.0), where the file's start was written as his place. The
    /// page he sees, his saved place (a reopen's) and the head over it all stay on the second jump's page.
    func testASecondJumpByAReloadKeepsThePageHeSees() {
        let what = "a second jump by a reload"
        launch(["-GatefoldProbeJumps", "0.3@0,0.7@held", "-GatefoldSlowChapterSeconds", "3"])
        let probe = probeDone(what)
        XCTAssertTrue(probe.hasSuffix("by reload 909196632077550380_1342-h-11.htm.html"),
                      "\(what): the second jump didn't go by a reload, so this isn't the path it tests: \(probe)")
        let targets = self.targets(what, count: 2)
        stillOn(what, targets.last ?? "?", over: 6)
        savedOn(what, targets.last ?? "?")
    }

    /// His saved place, the one a reopen goes to, is near `target`; the running head and page number shown are printed.
    private func savedOn(_ what: String, _ target: String) {
        let saved = Self.place(value("reader.savedPlace"))
        let head = el("reader.runningHead"), number = el("reader.pageNumber")
        print("HISJUMPWINS \(what): saved \(saved.file)@\(saved.progression); head '\(head.exists ? head.label : "none")'; number '\(number.exists ? number.label : "none")'; the jump's \(target)")
        let want = Self.place(target)
        XCTAssertEqual(saved.file, want.file, "\(what): his saved place is \(saved), not the jump's \(target)")
        XCTAssertLessThan(abs(saved.progression - want.progression), 0.1, "\(what): his saved place is \(saved), not near \(target): a reopen goes there")
    }

    private func launch(_ arm: [String]) {
        app.launchArguments = [
            "-GatefoldUITest", "YES", "-GatefoldFakeCloud", "YES", "-GatefoldReset", "YES", "-GatefoldSkipWelcome", "YES",
            "-GatefoldSignedIn", "YES", "-GatefoldDownloadAll", "YES", "-GatefoldCounters", "0",
            "-GatefoldOpenBook", "gutenberg-pride-and-prejudice", "-GatefoldGoTo", "0.085", "-GatefoldForcePosture", "single",
        ] + arm
        app.launch()
        XCTAssertTrue(readsUntil(reads: 600) { value("reader.pageReady") == "1" }, "the page came up")
    }

    private func probeDone(_ what: String) -> String {
        XCTAssertTrue(readsUntil(reads: 600) { value("reader.jumpProbe").hasPrefix("done") },
                      "\(what): the probe's jumps came back; reader.jumpProbe reads \(value("reader.jumpProbe"))")
        let probe = value("reader.jumpProbe")
        print("HISJUMPWINS \(what): \(probe)")
        return probe
    }

    /// His jumps' targets, "<file>@<progression in the file>", in the order he made them.
    private func targets(_ what: String, count: Int) -> [String] {
        let read = { () -> [String] in
            let fields = self.value("reader.hisJumps").components(separatedBy: "; ")
            return fields.first { $0.hasPrefix("targets ") }.map { $0.dropFirst("targets ".count).split(separator: " ").map(String.init) } ?? []
        }
        XCTAssertTrue(readsUntil(reads: 100) { read().count >= count },
                      "\(what): \(count) jumps of his weren't made; reader.hisJumps reads \(value("reader.hisJumps"))")
        return read()
    }

    private static func place(_ s: String) -> (file: String, progression: Double) {
        let parts = s.split(separator: "@")
        return (parts.first.map(String.init) ?? s, parts.count > 1 ? Double(parts[1]) ?? -1 : -1)
    }

    /// Settled on `target`'s page, pictured, and still there `seconds` later: nothing of ours moves it after.
    private func stillOn(_ what: String, _ target: String, over seconds: Double) {
        _ = ReaderReads.settle(app, "\(what): the page") { print("HISJUMPWINS \($0)") }
        shoot("\(what): the page it landed on")
        let want = Self.place(target)
        let check = { (when: String) in
            let shown = Self.place(self.value("reader.shownPlace"))
            print("HISJUMPWINS \(what): \(when) shown \(shown.file)@\(shown.progression), the last jump's \(target)")
            XCTAssertEqual(shown.file, want.file, "\(what): \(when) the page shows \(shown), not the last jump's \(target)")
            XCTAssertLessThan(abs(shown.progression - want.progression), 0.1, "\(what): \(when) the page shows \(shown), not near \(target)")
        }
        check("landed:")
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        check("\(Int(seconds)) s on:")
        shoot("\(what): \(Int(seconds)) s on")
    }

    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "his-jump-wins \(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
