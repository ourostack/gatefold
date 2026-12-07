import Foundation
import GatefoldCloud
import GatefoldCore
import os
import UIKit

/// Counts-only telemetry for book downloads and reading-place sync, so a download that fails or a place
/// that never reaches the e-reader tells us where and why (P0, 2026-11-13: "can you see the error? if not,
/// you gotta add telemetry"; 2026-11-20: the InkPad didn't pick up where Gatefold left off).
///
/// It sends stages, status codes, error domains and codes, and yes/no facts, and whether a phone, an iPad or a
/// foldable sent it. Never a title, author, file name, hash, link, email, error message or device model. Every copy of Gatefold sends the same client ID, so no report can be
/// told apart by phone (App Privacy then has no Device ID, as for Drift Remote), and PostHog is told not to place the
/// event by IP or build a profile.
/// Off in DEBUG builds, UI tests and the fake Cloud; on in TestFlight and release builds.
final class GatefoldTelemetry: @unchecked Sendable {
    static let shared = GatefoldTelemetry()
    /// The one ID every copy sends as PostHog's `distinct_id`. It names the app, never a phone or a person.
    static let sharedClientID = "gatefold-app"
    /// Where TestFlight builds before 1.0 kept a random install ID. Removed at launch so none lingers.
    static let retiredInstallIDKey = "GatefoldTelemetryInstallID"
    /// Events from a moment the app can't send in (iOS ending its background time), sent at the next launch or return.
    static let deferredKey = "GatefoldTelemetryDeferred"
    static let deferredLimit = 20

    struct Configuration: Equatable {
        var apiKey: String
        var captureURL: URL
    }

    let configuration: Configuration?
    private let defaults: UserDefaults
    private let send: @Sendable (URLRequest) -> Void
    private let log = Logger(subsystem: "bot.ouro.gatefold", category: "telemetry")
    private let lock = NSLock()
    private var _appPhase = "active"

    /// The scene's phase (`active`, `inactive`, `background`), sent with each place event.
    var appPhase: String {
        get { lock.withLock { _appPhase } }
        set { lock.withLock { _appPhase = newValue } }
    }

    /// Set once this device's screen has shown a hinge or a fold (`noteFold`).
    static let hasFoldKey = "GatefoldDeviceHasFold"
    private var _deviceClass = DeviceClass.phone

    /// What kind of device sends the reports (phone, pad or foldable, never a model): learned on main at launch
    /// (`learnDeviceClass`) and sent with every report.
    var deviceClass: DeviceClass {
        get { lock.withLock { _deviceClass } }
        set { lock.withLock { _deviceClass = newValue } }
    }

    /// The class at launch: the interface idiom, and whether this device's screen has ever shown a fold.
    @MainActor func learnDeviceClass() {
        deviceClass = .of(pad: UIDevice.current.userInterfaceIdiom == .pad, hasFold: defaults.bool(forKey: Self.hasFoldKey))
    }

    /// The screen showed a hinge or a fold: this device is a foldable, at this launch and the next.
    @MainActor func noteFold() {
        if !defaults.bool(forKey: Self.hasFoldKey) { defaults.set(true, forKey: Self.hasFoldKey) }
        learnDeviceClass()
    }

    init(configuration: Configuration? = GatefoldTelemetry.loadConfiguration(),
         defaults: UserDefaults = .standard,
         send: @escaping @Sendable (URLRequest) -> Void = GatefoldTelemetry.sendWithBackgroundTime) {
        self.configuration = configuration
        self.defaults = defaults
        self.send = send
        defaults.removeObject(forKey: Self.retiredInstallIDKey)
    }

    static func loadConfiguration(bundle: Bundle = .main) -> Configuration? {
        #if DEBUG
        return nil
        #else
        if LaunchOptions.isUITest || LaunchOptions.fakeCloud { return nil }
        guard let key = (bundle.object(forInfoDictionaryKey: "GatefoldPostHogKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        return Configuration(apiKey: key, captureURL: URL(string: "https://us.i.posthog.com/i/v0/e/")!)
        #endif
    }

    /// Sends a request with its own background time: a place sent as the app leaves reports from the
    /// background, and iOS would otherwise suspend the app before the report goes out.
    static let sendWithBackgroundTime: @Sendable (URLRequest) -> Void = { request in
        Task { @MainActor in
            let finish = BackgroundTaskEnd()
            finish.task = UIApplication.shared.beginBackgroundTask(withName: "Telemetry") { finish.end() }
            _ = try? await URLSession.shared.data(for: request)
            finish.end()
        }
    }

    /// Hands every download and place report to PostHog, and sends what was kept for later. Call once at launch.
    func start() {
        guard configuration != nil else { return }
        DownloadReports.shared.sink = { [weak self] report in self?.capture(report) }
        PlaceReports.shared.sink = { [weak self] report in self?.capture(report) }
        TurnHitchReports.shared.start { [weak self] hitches in self?.capture(hitches) }
        sendDeferred()
    }

    func capture(_ report: PlaceReport) {
        capture(Self.eventName(of: report), properties: Self.properties(of: report, phase: appPhase))
    }

    static func eventName(of report: PlaceReport) -> String {
        report.direction == .push ? "gatefold_place_push" : "gatefold_place_pull"
    }

    /// The properties sent for one place send or fetch. Only fixed names, numbers and booleans: never a
    /// title, hash, pointer, CFI, email or text.
    static func properties(of report: PlaceReport, phase: String) -> [String: Value] {
        var p: [String: Value] = [
            "result": .string(report.result.rawValue),
            "app_phase": .string(phase),
            "has_cfi": .bool(report.hasCFI),
        ]
        if let v = report.reason { p["reason"] = .string(v.rawValue) }
        if let v = report.httpStatus { p["http_status"] = .int(v) }
        if let v = report.errorDomain { p["error_domain"] = .string(v) }
        if let v = report.errorCode { p["error_code"] = .int(v) }
        if let v = report.errorKind { p["error_kind"] = .string(v) }
        if let v = report.remoteSource { p["remote_source"] = .string(v) }
        if let v = report.remoteNewer { p["remote_newer"] = .bool(v) }
        if let v = report.remoteAhead { p["remote_ahead"] = .bool(v) }
        if let v = report.hadKeptPassword { p["had_kept_password"] = .bool(v) }
        if let v = report.reSignInErrorKind { p["resign_in_error_kind"] = .string(v) }
        if report.direction == .push {
            p["trigger"] = .string(report.trigger.rawValue)
            p["sign_in_renewed"] = .bool(report.signInRenewed)
            p["signed_in_again"] = .bool(report.signedInAgain)
            p["sign_in_expired"] = .bool(report.signInExpired)
            p["background_expired"] = .bool(report.reason == .backgroundExpired)
            p["attempts"] = .int(report.attempts)
            if let v = report.ageSeconds { p["seconds_since_turn"] = .int(bucket(v)) }
            if let v = report.queued { p["queued"] = .int(v) }
        } else {
            p["sign_in_expired"] = .bool(report.signInExpired)
        }
        return p
    }

    private struct Deferred: Codable {
        let event: String
        let properties: [String: Value]
    }

    /// Keeps a place report to send at the next launch or return to the app: for a moment when nothing
    /// can be sent (iOS ending the background time). Keeps the latest `deferredLimit`.
    func captureLater(_ report: PlaceReport, phase: String = "background") {
        keep(Deferred(event: Self.eventName(of: report), properties: Self.properties(of: report, phase: phase)))
    }

    private func keep(_ event: Deferred) {
        guard configuration != nil else { return }
        var kept = (defaults.data(forKey: Self.deferredKey)).flatMap { try? JSONDecoder().decode([Deferred].self, from: $0) } ?? []
        kept.append(event)
        if kept.count > Self.deferredLimit { kept.removeFirst(kept.count - Self.deferredLimit) }
        defaults.set(try? JSONEncoder().encode(kept), forKey: Self.deferredKey)
    }

    /// Sends what `captureLater` kept, once.
    func sendDeferred() {
        guard configuration != nil, let data = defaults.data(forKey: Self.deferredKey) else { return }
        defaults.removeObject(forKey: Self.deferredKey)
        for event in (try? JSONDecoder().decode([Deferred].self, from: data)) ?? [] {
            capture(event.event, properties: event.properties)
        }
    }

    func capture(_ report: DownloadReport) {
        capture("gatefold_download", properties: Self.properties(of: report))
    }

    /// The properties sent for one download. Only fixed names, numbers and booleans.
    static func properties(of report: DownloadReport) -> [String: Value] {
        var p: [String: Value] = [
            "outcome": .string(report.stage == nil ? "ok" : "failed"),
            "stage": .string(report.stage?.rawValue ?? "done"),
            "had_listed_link": .bool(report.hadListedLink),
            "refetched": .bool(report.refetched),
            "attempts": .int(report.attempts),
            "check": .string(report.check.rawValue),
            "format": .string(report.format),
            "is_drm": .bool(report.isDRM),
            "reused_local_copy": .bool(report.reusedLocalCopy),
        ]
        if let v = report.httpStatus { p["http_status"] = .int(v) }
        if let v = report.linkStatus { p["link_status"] = .int(v) }
        if let v = report.errorDomain { p["error_domain"] = .string(v) }
        if let v = report.errorCode { p["error_code"] = .int(v) }
        if let v = report.errorKind { p["error_kind"] = .string(v) }
        if let v = report.sizeMatched { p["size_matched"] = .bool(v) }
        return p
    }

    /// A tap on a book that isn't on the device yet, with what the shelf showed. A tap that never reaches the
    /// Cloud (a download already under way, or a book with no Cloud copy) sends no `gatefold_download`, so
    /// without this a stuck download would look like no tap at all. Seconds are bucketed: the bucket's upper bound.
    static func tapProperties(state: DownloadState, hasCloudCopy: Bool, secondsDownloading: TimeInterval?) -> [String: Value] {
        var p: [String: Value] = ["state": .string(name(of: state)), "has_cloud_copy": .bool(hasCloudCopy)]
        if let s = secondsDownloading { p["seconds_downloading"] = .int(bucket(s)) }
        return p
    }

    /// How the shelf's arrival note ended: timed out, closed, Read, or replaced by another arrival.
    enum NoteEnd: String { case timed, closed, read, replaced }

    /// The arrival note's end, as counts only: how it ended and whether it offered Read, never its words or books.
    static func noteProperties(end: NoteEnd, hadRead: Bool) -> [String: Value] {
        ["ended": .string(end.rawValue), "had_read": .bool(hadRead)]
    }

    /// A catalog page's covers: how many of its books there are and how many the catalog gave a picture, or nil for
    /// a page with no books. Counts only: never a title, address or picture.
    static func coverProperties(_ page: [CatalogEntry]) -> [String: Value]? {
        let books = page.filter { $0.epub != nil }
        guard !books.isEmpty else { return nil }
        return ["books": .int(books.count), "with_picture": .int(books.filter { ($0.thumbnail ?? $0.cover) != nil }.count)]
    }

    /// Books coming in from outside the Cloud: which source, and how many were new, already on the shelf, taken by a
    /// PocketBook Cloud book, or refused. Counts and the source's fixed name only: never a title, file name or digest.
    static func addedProperties(source: LibraryBook.Source, result: LibraryStore.ImportResult) -> [String: Value] {
        ["source": .string(source.rawValue),
         "added": .int(result.added.count),
         "already_here": .int(result.alreadyHere.count - result.linkedToCloud),
         "linked_to_cloud": .int(result.linkedToCloud),
         "refused": .int(result.refused)]
    }

    static let buckets = [5, 15, 30, 60, 120, 300, 600, 1800, 3600]
    /// The smallest bucket above `seconds`; 3600 for an hour or more.
    static func bucket(_ seconds: TimeInterval) -> Int { buckets.first { seconds < Double($0) } ?? 3600 }

    /// Upper bounds, in milliseconds, for the time a page takes to show: fine below a second, coarse above.
    static let msBuckets = [250, 500, 1000, 2000, 4000, 8000, 16000, 32000, 64000]
    /// The smallest bucket above `ms`; 64000 for a minute or more.
    static func msBucket(_ ms: Int) -> Int { msBuckets.first { ms < $0 } ?? 64000 }

    /// Upper bounds, in milliseconds, for our own work before a launch's first frame: 10 ms steps up to its 50 ms bar
    /// (`LaunchWork.beforeBarMs`), coarser past it.
    static let ownMsBuckets = [10, 20, 30, 40, 50, 75, 100, 150, 250, 500, 1000]
    /// The smallest bucket above `ms`; 2000 for a second or more.
    static func ownMsBucket(_ ms: Int) -> Int { ownMsBuckets.first { ms < $0 } ?? 2000 }

    /// A jump to a far page (scrubber, search, contents) as he saw it: how long from his tap until the new page
    /// had arrived beneath the veil, and until the veil lifted. Bucketed milliseconds and the kind of veil; nothing
    /// about the book or the place.
    static func jumpProperties(riffled: Bool, msToArrive: Int, msToLift: Int) -> [String: Value] {
        ["veil": .string(riffled ? "riffle" : "dim"),
         "ms_to_arrive": .int(msBucket(msToArrive)),
         "ms_to_lift": .int(msBucket(msToLift))]
    }

    /// A turn or jump into another chapter as he saw it: how long from his ask until its words showed, in the buckets
    /// `ChapterArrival.bucket(ms:)` names, and whether its web view was made new or reused (gatefold#94). Nothing about
    /// the book, the chapter or the place.
    /// A jump also says where he tapped for it (a Contents entry, a link in the book, or neither), and each arrival
    /// whether it was the first since launch: CI's 5 to 12 s jump waits look made by the test rig, so devices' numbers,
    /// first or not, are the answer.
    /// A chapter that never placed and was brought after all says how (`recovered`: its reload, or the last resort,
    /// gatefold#821); one that placed by itself sends no such key. A chapter whose load stood still after its answer and
    /// was replaced by a fresh page says `load_standby`, and once that page has loaded, how long it took
    /// (`standby_to_loaded`, bucketed; gatefold#858, #861, #880).
    /// Each says how its watch ended (`outcome`): its words showed, it was still waiting when sent as slow, or he left
    /// before they showed (asked again, closed the book, left the app).
    static func chapterArrivalProperties(_ report: ChapterArrival.Report, firstSinceLaunch: Bool) -> [String: Value] {
        var p: [String: Value] = ["via": .string(report.via.rawValue),
                                  "time_to_words": .string(report.bucket),
                                  "web_view": .string(report.webView.rawValue),
                                  "first_since_launch": .bool(firstSinceLaunch)]
        if let from = report.from { p["jump_from"] = .string(from.rawValue) }
        if let recovered = report.recovered { p["recovered"] = .string(recovered.rawValue) }
        if let standby = report.standbyToLoaded { p["standby_to_loaded"] = .string(standby) }
        p["outcome"] = .string(report.outcome.rawValue)
        return p
    }

    /// The launch's hold as he saw it: the longest gap between the frames the app drew in the 5 s after the first,
    /// in the buckets `LaunchHold.bucket(ms:)` names, whether the launch was cold or warm, and whether it opened to the
    /// shelf or into a book. With it, how long from the process starting to that first frame, and to the shelf's covers
    /// drawn, in `msBucket`'s steps, each left out when the kernel didn't give the start; the covers' time is also left
    /// out for a launch into a book and for covers not drawn inside the 5 s. And whether iOS started the process ahead
    /// of him (a prewarm), whose times include the wait for his tap. A hold moved from after the first frame to before
    /// it (gatefold#1070) shows here. And our own work on main before the first frame (`OwnLaunchWork`, gatefold#1139),
    /// in `ownMsBucket`'s steps, fine around its 50 ms bar. Nothing about the books.
    static func launchHoldProperties(ms: Int, kind: LaunchHold.Kind, opensTo: LaunchHold.Opens, toFirstFrameMs: Int?,
                                     toCoversDrawnMs: Int?, prewarmed: Bool, ownBeforeFirstFrameMs: Int) -> [String: Value] {
        var p: [String: Value] = ["longest_hold": .string(LaunchHold.bucket(ms: ms)), "launch": .string(kind.rawValue),
                                  "opens_to": .string(opensTo.rawValue), "prewarmed": .bool(prewarmed),
                                  "own_before_first_frame": .int(ownMsBucket(ownBeforeFirstFrameMs))]
        if let toFirstFrameMs { p["to_first_frame"] = .int(msBucket(toFirstFrameMs)) }
        if opensTo == .shelf, let toCoversDrawnMs { p["to_covers_drawn"] = .int(msBucket(toCoversDrawnMs)) }
        return p
    }

    /// The reopen picture as he left (`ReopenSnapshot`): how long its drawing held main, bucketed, and whether a
    /// picture was kept. Nothing about the book or the page.
    static func reopenPictureProperties(mainMs: Int, kept: Bool) -> [String: Value] {
        ["main_ms": .int(msBucket(mainMs)), "kept": .bool(kept)]
    }

    /// The reopen picture's hold, kept for the next launch or return: it is drawn as he leaves, and iOS may end
    /// Gatefold before anything is sent.
    func captureReopenPictureLater(mainMs: Int, kept: Bool) {
        keep(Deferred(event: "gatefold_reopen_picture", properties: Self.reopenPictureProperties(mainMs: mainMs, kept: kept)))
    }

    /// An open's holds (`OpenHolds`): in the 30 s after he asked for the book, how many gaps between frames fell in each
    /// bucket from 100 ms, the longest gap's bucket, and whether it was the first open since launch. The longest also
    /// goes in `msBucket`'s steps (`longest_ms`), which part the 2 to 8 s holds `ge2000` lumps together: the first open's
    /// QuickLook load held main 1.7 to 4.1 s on CI (gatefold#1070). Counts only, nothing about the book.
    static func openHoldsProperties(_ report: OpenHolds.Report, firstSinceLaunch: Bool) -> [String: Value] {
        var p: [String: Value] = [
            "holds": .int(report.holds),
            "longest_hold": .string(OpenHolds.bucket(ms: report.longestMs)?.rawValue ?? "lt100"),
            "longest_ms": .int(msBucket(report.longestMs)),
            "first_since_launch": .bool(firstSinceLaunch),
        ]
        for bucket in OpenHolds.Bucket.allCases { p["holds_\(bucket.rawValue)"] = .int(report.count(bucket)) }
        return p
    }

    /// A sheet's open (`SheetOpenHold`, gatefold#1122): which sheet by its fixed name, the longest gap between frames
    /// in the 1.5 s after he asked for it in `SheetOpenHold.bucket`'s steps, and whether it was the first open of that
    /// sheet in the launch and the launch's first sheet of any kind. Counts only: never the sheet's words or the book.
    static func sheetOpenProperties(sheet: ReaderSheet, longestMs: Int, firstOfSheet: Bool,
                                    firstSheet: Bool) -> [String: Value] {
        ["sheet": .string(sheet.rawValue),
         "longest_hold": .string(SheetOpenHold.bucket(ms: longestMs)),
         "first_of_sheet": .bool(firstOfSheet),
         "first_sheet": .bool(firstSheet)]
    }

    /// A sheet's open, sent now (`sheetOpenProperties`).
    func captureSheetOpen(_ sheet: ReaderSheet, longestMs: Int, firstOfSheet: Bool, firstSheet: Bool) {
        capture("gatefold_sheet_open", properties: Self.sheetOpenProperties(sheet: sheet, longestMs: longestMs,
                                                                            firstOfSheet: firstOfSheet,
                                                                            firstSheet: firstSheet))
    }

    /// The page count behind an open book (`PageCountTime`): its time in all and per chapter and the book's chapters,
    /// each in wide steps; its counters; whether every chapter was counted; and whether it gave way to his turns, which
    /// adds their time to its own. Counts only, nothing about the book.
    static func pageCountProperties(ms: Int, chapters: Int, counted: Int, counters: Int, waitedForTurns: Bool) -> [String: Value] {
        [
            "count_time": .string(PageCountTime.bucket(ms: ms).rawValue),
            "per_chapter": .string(PageCountTime.perChapter(ms: ms, chapters: chapters)?.rawValue ?? "none"),
            "chapters": .string(PageCountTime.chapters(chapters).rawValue),
            "counters": .int(counters),
            "complete": .bool(counted >= chapters),
            "waited_for_turns": .bool(waitedForTurns),
        ]
    }

    /// The waits before the reader's server (`ServerWaits`): for a web view's first document and a later one, how many
    /// chapter requests reached the server in each bucket after their load was first seen; the loads in all; and why it
    /// was sent. Then the requests that stood still unanswered at the server, by how far the server got with each
    /// (`unanswered_<stage>`), and of those how many WebKit stopped (`unanswered_stopped`, gatefold#94); and the loads
    /// whose request hadn't reached the server when they stood still, by kind (`unreached_<kind>`). And the wait of the
    /// chapter kept beside the page after an open, apart (`open_neighbour_<bucket>`, gatefold#94). Counts only,
    /// nothing about the book.
    static func serverWaitsProperties(_ counts: ServerWaits.Counts, sent: TurnFrames.Sent) -> [String: Value] {
        var p: [String: Value] = ["loads": .int(counts.loads), "sent": .string(sent.rawValue)]
        for kind in ServerWaits.Kind.allCases {
            for bucket in ServerWaits.Bucket.allCases {
                p["\(kind.rawValue)_\(bucket.rawValue)"] = .int(counts.count(kind, bucket))
            }
        }
        for stage in RequestServe.Stage.allCases { p["unanswered_\(stage.rawValue)"] = .int(counts.unanswered(stage)) }
        p["unanswered_stopped"] = .int(counts.unansweredStopped)
        for kind in ServerWaits.Kind.allCases { p["unreached_\(kind.rawValue)"] = .int(counts.unreached(kind)) }
        for bucket in ServerWaits.Bucket.allCases { p["open_neighbour_\(bucket.rawValue)"] = .int(counts.openNeighbour(bucket)) }
        return p
    }

    /// The waits before the server, sent now (`serverWaitsProperties`). Nothing when nothing is counted.
    func capture(_ counts: ServerWaits.Counts, sent: TurnFrames.Sent) {
        guard !counts.isEmpty else { return }
        capture("gatefold_server_waits", properties: Self.serverWaitsProperties(counts, sent: sent))
    }

    /// The waits before the server, kept for the next launch or return: he left the app, and iOS may end it first.
    func captureLater(_ counts: ServerWaits.Counts, sent: TurnFrames.Sent) {
        guard !counts.isEmpty else { return }
        keep(Deferred(event: "gatefold_server_waits", properties: Self.serverWaitsProperties(counts, sent: sent)))
    }

    /// A chapter page's waits from its load's start until it was shown (`ShownWaits`, gatefold#94): for a web view's
    /// first document and a later one, such as a turn's crossing into the next chapter, how many loads in each bucket;
    /// the loads in all; and why it was sent. Counts only, nothing about the book.
    static func shownWaitsProperties(_ counts: ShownWaits.Counts, sent: TurnFrames.Sent) -> [String: Value] {
        var p: [String: Value] = ["loads": .int(counts.loads), "sent": .string(sent.rawValue)]
        for kind in ServerWaits.Kind.allCases {
            for bucket in ServerWaits.Bucket.allCases {
                p["\(kind.rawValue)_\(bucket.rawValue)"] = .int(counts.count(kind, bucket))
            }
        }
        return p
    }

    /// A chapter page's waits until shown, sent now (`shownWaitsProperties`). Nothing when nothing is counted.
    func capture(_ counts: ShownWaits.Counts, sent: TurnFrames.Sent) {
        guard !counts.isEmpty else { return }
        capture("gatefold_shown_waits", properties: Self.shownWaitsProperties(counts, sent: sent))
    }

    /// A chapter page's waits until shown, kept for the next launch or return: he left the app, and iOS may end it first.
    func captureLater(_ counts: ShownWaits.Counts, sent: TurnFrames.Sent) {
        guard !counts.isEmpty else { return }
        keep(Deferred(event: "gatefold_shown_waits", properties: Self.shownWaitsProperties(counts, sent: sent)))
    }

    /// Turns' longest frames, counted (`TurnFrames`): for each kind (the first after the open, a tap's, a swipe's) and
    /// bucket of longest frame, how many turns; how many began with their leaf ready, being made, or neither; the leaves
    /// pictured by main's time for each; how many turns the Metal layer drew, SwiftUI drew (before the Metal pipeline was
    /// made) or faded; the turns in all; and why it was sent. The summary holding the install's first curl also says
    /// whether SwiftUI drew it (`first_curl_fallback`). Each says what the Metal curl's pipeline was made into
    /// (`curl_pipeline_format`: bgr10_xr, bgra8Unorm or none yet) and why it is 8-bit if the screen wanted more
    /// (`curl_pipeline_fallback`: none, unsupported, or error when Metal turned the extended-range one down). Counts
    /// only, nothing about the book.
    static func turnFramesProperties(_ counts: TurnFrames.Counts, sent: TurnFrames.Sent,
                                     pipeline: CurlPipeline = .notMade) -> [String: Value] {
        // Each turn's longest frame by kind, whether his turns began while their leaf was being pictured, and main's
        // time for each leaf (`TurnFrames.Counts.fields`).
        var p = counts.fields.mapValues { Value.int($0) }
        if let fellBack = counts.firstCurlFellBack { p["first_curl_fallback"] = .bool(fellBack) }
        p["curl_pipeline_format"] = .string(pipeline.format)
        p["curl_pipeline_fallback"] = .string(pipeline.fallback.rawValue)
        p["sent"] = .string(sent.rawValue)
        return p
    }

    /// Turns' longest frames, sent now (`turnFramesProperties`). Nothing when no turn is counted.
    func capture(_ counts: TurnFrames.Counts, sent: TurnFrames.Sent, pipeline: CurlPipeline) {
        guard counts.turns > 0 else { return }
        capture("gatefold_turn_frames", properties: Self.turnFramesProperties(counts, sent: sent, pipeline: pipeline))
    }

    /// Turns' longest frames, kept for the next launch or return: he left the app, and iOS may end it before a send.
    func captureLater(_ counts: TurnFrames.Counts, sent: TurnFrames.Sent, pipeline: CurlPipeline) {
        guard counts.turns > 0 else { return }
        keep(Deferred(event: "gatefold_turn_frames", properties: Self.turnFramesProperties(counts, sent: sent, pipeline: pipeline)))
    }

    /// A day's turn hitches as MetricKit measured them (`TurnHitches`): the turns, their hitch and animation time in
    /// whole ms (hitch ms per second is one over the other) and its bucket. Counts only, nothing about the book or the
    /// time.
    static func turnHitchesProperties(_ hitches: TurnHitches) -> [String: Value] {
        ["turns": .int(hitches.turns), "hitch_ms": .int(hitches.hitchMs), "animation_ms": .int(hitches.animationMs),
         "bucket": .string(hitches.bucket.rawValue)]
    }

    /// A day's turn hitches, sent as MetricKit hands them over.
    func capture(_ hitches: TurnHitches) {
        capture("gatefold_turn_hitches", properties: Self.turnHitchesProperties(hitches))
    }

    /// Long presses on the page, counted (`LongPresses`): presses on words and how many ended with no selection, the
    /// first since launch apart, the presses off the words, the menus offered for a late lift and at the last look
    /// (`PressRecovery.postcheck`), the menus WebKit announced that the last look found missing, and why it was sent. Counts only, nothing about the book or the words.
    static func longPressesProperties(_ counts: LongPresses.Counts, sent: TurnFrames.Sent) -> [String: Value] {
        ["long_press_total": .int(counts.total), "long_press_dropped": .int(counts.dropped),
         "long_press_recovered": .int(counts.recovered),
         "first_total": .int(counts.firstTotal), "first_dropped": .int(counts.firstDropped),
         "off_words": .int(counts.offWords), "recognizers_not_found": .int(counts.recognizersNotFound),
         "late_menu_offered": .int(counts.lateMenuOffered),
         "menu_offered_by_postcheck": .int(counts.menuOfferedByPostcheck),
         "announced_menu_missing_at_last_look": .int(counts.announcedMenuMissingAtLastLook),
         "sent": .string(sent.rawValue)]
    }

    /// Long presses, sent now (`longPressesProperties`). Nothing when none is counted.
    func capture(_ counts: LongPresses.Counts, sent: TurnFrames.Sent) {
        guard !counts.isEmpty else { return }
        capture("gatefold_long_presses", properties: Self.longPressesProperties(counts, sent: sent))
    }

    /// Long presses, kept for the next launch or return: he left the app, and iOS may end it before a send.
    func captureLater(_ counts: LongPresses.Counts, sent: TurnFrames.Sent) {
        guard !counts.isEmpty else { return }
        keep(Deferred(event: "gatefold_long_presses", properties: Self.longPressesProperties(counts, sent: sent)))
    }

    /// His jumps Readium refused, counted (`RefusedJumpCounts`): for each path (the scrubber, Contents, a search hit...)
    /// and end (sent again and taken, gave up and he was told, dropped by his move, replaced by a newer jump), how many;
    /// the refusals in all; and why it was sent. Counts only, nothing about the book, the page or him.
    static func refusedJumpsProperties(_ counts: RefusedJumpCounts.Counts, sent: TurnFrames.Sent) -> [String: Value] {
        var p: [String: Value] = ["refusals": .int(counts.refusals), "sent": .string(sent.rawValue)]
        for path in RefusedJumpCounts.Path.allCases {
            for end in RefusedJumpCounts.End.allCases {
                p["\(path.rawValue)_\(end.rawValue)"] = .int(counts.count(path, end))
            }
        }
        return p
    }

    /// His refused jumps, sent now (`refusedJumpsProperties`). Nothing when none was refused.
    func capture(_ counts: RefusedJumpCounts.Counts, sent: TurnFrames.Sent) {
        guard !counts.isEmpty else { return }
        capture("gatefold_refused_jumps", properties: Self.refusedJumpsProperties(counts, sent: sent))
    }

    /// His refused jumps, kept for the next launch or return: he left the app, and iOS may end it before a send.
    func captureLater(_ counts: RefusedJumpCounts.Counts, sent: TurnFrames.Sent) {
        guard !counts.isEmpty else { return }
        keep(Deferred(event: "gatefold_refused_jumps", properties: Self.refusedJumpsProperties(counts, sent: sent)))
    }

    /// A book's first page as he saw it: how long from his tap (or, behind the shelf, from the open) until it
    /// showed, whether it had to be forced past a load that never finished, and where its web view came from
    /// (`EPUBNavigatorViewController.WebViewOrigin`: `handed_on` from the book closed before, `made_ahead` at launch,
    /// `reused` or `new`; `unknown` when no spread was made), so devices can say how many opens waited on a new page
    /// process (gatefold#1084).
    static func openProperties(msToFirstPage: Int, behindShelf: Bool, forced: Bool, webView: String?) -> [String: Value] {
        ["ms_to_first_page": .int(msBucket(msToFirstPage)),
         "behind_shelf": .bool(behindShelf),
         "forced": .bool(forced),
         "web_view": .string(webView ?? "unknown")]
    }

    private static func name(of state: DownloadState) -> String {
        switch state {
        case .cloudOnly: "cloud_only"
        case .downloading: "downloading"
        case .onDevice: "on_device"
        case .failed: "failed"
        }
    }

    enum Value: Codable, Equatable {
        case string(String), int(Int), bool(Bool)
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let v = try? c.decode(Bool.self) { self = .bool(v) }
            else if let v = try? c.decode(Int.self) { self = .int(v) }
            else { self = .string(try c.decode(String.self)) }
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self {
            case let .string(v): try c.encode(v)
            case let .int(v): try c.encode(v)
            case let .bool(v): try c.encode(v)
            }
        }
    }

    private struct Payload: Encodable {
        let api_key: String
        let event: String
        let distinct_id: String
        let properties: [String: Value]
        let timestamp: String
    }

    func capture(_ event: String, properties: [String: Value]) {
        guard let configuration else { return }
        var props = properties
        let info = Bundle.main.infoDictionary
        props["app"] = .string("gatefold")
        props["app_version"] = .string(info?["CFBundleShortVersionString"] as? String ?? "?")
        props["app_build"] = .string(info?["CFBundleVersion"] as? String ?? "?")
        props["os_version"] = .string(ProcessInfo.processInfo.operatingSystemVersionString)
        props["device_class"] = .string(deviceClass.rawValue)
        props["$process_person_profile"] = .bool(false)
        props["$geoip_disable"] = .bool(true)
        let payload = Payload(api_key: configuration.apiKey, event: event, distinct_id: Self.sharedClientID,
                              properties: props, timestamp: ISO8601DateFormatter().string(from: Date()))
        guard let body = try? JSONEncoder().encode(payload) else { return }
        var request = URLRequest(url: configuration.captureURL)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        log.info("telemetry \(event, privacy: .public) stage=\(String(describing: properties["stage"] ?? properties["result"]), privacy: .public)")
        send(request)
    }

}
