import Foundation
import GatefoldCloud
import GatefoldCore
import ReadiumNavigator
import Testing
@testable import Gatefold

/// Download telemetry is counts-only: a fixed set of property names, and nothing that names a book or a reader.
struct GatefoldTelemetryTests {
    static let allowed: Set<String> = [
        "outcome", "stage", "had_listed_link", "refetched", "attempts", "check", "format", "is_drm",
        "reused_local_copy", "http_status", "link_status", "error_domain", "error_code", "error_kind", "size_matched",
    ]

    @Test func aFailedDownloadSendsOnlyItsStageAndCodes() {
        var report = DownloadReport(stage: .verify, httpStatus: 200, hadListedLink: true, refetched: true, attempts: 2,
                                    check: .md5, format: "epub", sizeMatched: true)
        report.note(CloudError.checksumMismatch)
        let p = GatefoldTelemetry.properties(of: report)
        #expect(Set(p.keys).isSubset(of: Self.allowed))
        #expect(p["outcome"] == .string("failed"))
        #expect(p["stage"] == .string("verify"))
        #expect(p["error_kind"] == .string("checksumMismatch"))
        #expect(p["http_status"] == .int(200))
    }

    @Test func anHTTPErrorKeepsItsStatusButNotItsMessage() {
        var report = DownloadReport(stage: .status)
        report.note(CloudError.http(status: 400, message: "Frankenstein.epub: payload should not be null"))
        let p = GatefoldTelemetry.properties(of: report)
        #expect(p["http_status"] == .int(400))
        #expect(!p.values.contains { if case let .string(s) = $0 { s.contains("Frankenstein") || s.contains("payload") } else { false } })
    }

    @Test func aDownloadThatWorkedSaysOK() {
        let p = GatefoldTelemetry.properties(of: DownloadReport(attempts: 1, check: .size))
        #expect(p["outcome"] == .string("ok"))
        #expect(p["stage"] == .string("done"))
    }

    @Test func nothingIsSentWithoutAConfiguration() {
        let sent = Box()
        let telemetry = GatefoldTelemetry(configuration: nil, send: { _ in sent.count += 1 })
        telemetry.capture(DownloadReport(stage: .transfer))
        #expect(sent.count == 0)
    }

    /// Every copy sends the same client ID, so no report can be told apart by phone, and App Privacy has no Device ID.
    @Test func everyCopySendsTheSameClientIDAndKeepsNoneOfItsOwn() throws {
        var ids: [String] = []
        for _ in 0..<2 {
            let sent = Box()
            let suite = "telemetry-test-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            let telemetry = GatefoldTelemetry(configuration: .init(apiKey: "phc_test", captureURL: URL(string: "https://example.invalid/e/")!),
                                              defaults: defaults, send: { sent.requests.append($0) })
            telemetry.capture(DownloadReport(stage: .transfer))
            let body = try #require(sent.requests.first?.httpBody)
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["event"] as? String == "gatefold_download")
            ids.append(json["distinct_id"] as? String ?? "")
            #expect(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
        }
        #expect(ids == [GatefoldTelemetry.sharedClientID, GatefoldTelemetry.sharedClientID])
    }

    /// Every report says whether a phone, an iPad or a foldable sent it, so device numbers can be split (build 77's
    /// opens said only iOS 27.2.1); never which model.
    @Test func everyReportSaysWhatKindOfDeviceSentIt() throws {
        let sent = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-class-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: .init(apiKey: "phc_test", captureURL: URL(string: "https://example.invalid/e/")!),
                                          defaults: defaults, send: { sent.requests.append($0) })
        telemetry.deviceClass = .foldable
        telemetry.capture(DownloadReport(stage: .transfer))
        let body = try #require(sent.requests.first?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let props = try #require(json["properties"] as? [String: Any])
        #expect(props["device_class"] as? String == "foldable")
    }

    /// The fold is known only once the screen shows it. Once seen, the device is a foldable from then on, at the
    /// next launch too, so reports sent before the screen appears say so.
    @MainActor @Test func aFoldOnceSeenMakesTheDeviceAFoldableAtTheNextLaunchToo() throws {
        let defaults = try #require(UserDefaults(suiteName: "telemetry-fold-\(UUID().uuidString)"))
        let first = GatefoldTelemetry(configuration: nil, defaults: defaults, send: { _ in })
        first.learnDeviceClass()
        #expect(first.deviceClass != .foldable)
        first.noteFold()
        #expect(first.deviceClass == .foldable)
        let next = GatefoldTelemetry(configuration: nil, defaults: defaults, send: { _ in })
        next.learnDeviceClass()
        #expect(next.deviceClass == .foldable)
    }

    /// TestFlight builds kept a random install ID; the first launch after this forgets it.
    @Test func theRandomInstallIDOlderBuildsKeptIsForgotten() throws {
        let defaults = try #require(UserDefaults(suiteName: "telemetry-test-\(UUID().uuidString)"))
        defaults.set(UUID().uuidString, forKey: "GatefoldTelemetryInstallID")
        _ = GatefoldTelemetry(configuration: nil, defaults: defaults, send: { _ in })
        #expect(defaults.string(forKey: "GatefoldTelemetryInstallID") == nil)
    }
}

/// A tap on a book not on the device says what the shelf showed, so a tap that never reached the Cloud still counts.
struct GatefoldDownloadTapTelemetryTests {
    static let allowed: Set<String> = ["state", "has_cloud_copy", "seconds_downloading"]

    @Test func aTapOnAStuckDownloadSaysHowLongItHasRunInABucket() {
        let p = GatefoldTelemetry.tapProperties(state: .downloading, hasCloudCopy: true, secondsDownloading: 400)
        #expect(Set(p.keys) == Self.allowed)
        #expect(p["state"] == .string("downloading"))
        #expect(p["seconds_downloading"] == .int(600))
    }

    @Test func aTapThatStartsADownloadSendsNoTimeAndNoFailureText() {
        let p = GatefoldTelemetry.tapProperties(state: .failed("PocketBook Cloud is having a little lie-down."), hasCloudCopy: false,
                                                secondsDownloading: nil)
        #expect(Set(p.keys).isSubset(of: Self.allowed))
        #expect(p["state"] == .string("failed"))
        #expect(p["has_cloud_copy"] == .bool(false))
        #expect(p["seconds_downloading"] == nil)
    }

    @Test func bucketsRoundUpAndStopAtAnHour() {
        #expect(GatefoldTelemetry.bucket(0) == 5)
        #expect(GatefoldTelemetry.bucket(5) == 15)
        #expect(GatefoldTelemetry.bucket(59.9) == 60)
        #expect(GatefoldTelemetry.bucket(86_400) == 3600)
    }

    @Test func theTapIsSentAsItsOwnEvent() throws {
        let sent = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-tap-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: .init(apiKey: "phc_test", captureURL: URL(string: "https://example.invalid/e/")!),
                                          defaults: defaults, send: { sent.requests.append($0) })
        telemetry.capture("gatefold_download_tap",
                          properties: GatefoldTelemetry.tapProperties(state: .cloudOnly, hasCloudCopy: true, secondsDownloading: nil))
        let body = try #require(sent.requests.first?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["event"] as? String == "gatefold_download_tap")
        let props = try #require(json["properties"] as? [String: Any])
        #expect(props["state"] as? String == "cloud_only")
    }
}

/// Place sync telemetry is counts-only too: why a place did or didn't reach the e-reader, never the place.
struct GatefoldPlaceTelemetryTests {
    static let allowedPush: Set<String> = [
        "result", "reason", "app_phase", "has_cfi", "http_status", "error_domain", "error_code", "error_kind", "remote_newer",
        "remote_ahead", "remote_source", "trigger", "sign_in_renewed", "signed_in_again", "sign_in_expired", "background_expired",
        "attempts", "seconds_since_turn", "queued", "had_kept_password", "resign_in_error_kind",
    ]
    static let config = GatefoldTelemetry.Configuration(apiKey: "phc_test", captureURL: URL(string: "https://example.invalid/e/")!)

    static func event(_ request: URLRequest?) throws -> (name: String?, properties: [String: Any]) {
        let body = try #require(request?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        return (json["event"] as? String, json["properties"] as? [String: Any] ?? [:])
    }

    @Test func aFailedPushSendsWhyAndHowButNotWhat() {
        var report = PlaceReport(direction: .push, result: .failed, reason: .willRetry, trigger: .background, attempts: 3,
                                 hasCFI: true, ageSeconds: 40, queued: 1)
        report.note(CloudError.http(status: 422, message: "position: File not found."))
        let p = GatefoldTelemetry.properties(of: report, phase: "background")
        #expect(Set(p.keys).isSubset(of: Self.allowedPush))
        #expect(p["result"] == .string("failed"))
        #expect(p["reason"] == .string("will_retry"))
        #expect(p["trigger"] == .string("background"))
        #expect(p["app_phase"] == .string("background"))
        #expect(p["http_status"] == .int(422))
        #expect(p["attempts"] == .int(3))
        #expect(p["seconds_since_turn"] == .int(60))
        #expect(p["background_expired"] == .bool(false))
        #expect(!p.values.contains { if case let .string(s) = $0 { s.contains("position") || s.contains("epubcfi") } else { false } })
    }

    @Test func anExpiredSignInSaysSo() {
        var report = PlaceReport(direction: .push, result: .failed, reason: .signInNeeded)
        report.note(CloudError.authenticationRequired)
        let p = GatefoldTelemetry.properties(of: report, phase: "active")
        #expect(p["sign_in_expired"] == .bool(true))
        #expect(p["error_kind"] == .string("authenticationRequired"))
    }

    /// Ari, build 53: "sign in again" with nothing to say whether a password was kept. Now it says.
    @Test func aReSignInSaysWhetherAPasswordWasKeptAndHowItWent() {
        var push = PlaceReport(direction: .push, result: .failed, reason: .signInNeeded)
        push.note(CloudError.authenticationRequired)
        push.note(reSignIn: ReSignInNote(tries: 1, hadKeptPassword: false, errorKind: "no_kept_password"), since: nil)
        let p = GatefoldTelemetry.properties(of: push, phase: "active")
        #expect(Set(p.keys).isSubset(of: Self.allowedPush))
        #expect(p["had_kept_password"] == .bool(false))
        #expect(p["resign_in_error_kind"] == .string("no_kept_password"))
        var pull = PlaceReport(direction: .pull, result: .failed, reason: .error)
        pull.note(reSignIn: ReSignInNote(tries: 3, hadKeptPassword: true, errorKind: "refused_kept"), since: ReSignInNote(tries: 2, hadKeptPassword: true, errorKind: "ok"))
        let q = GatefoldTelemetry.properties(of: pull, phase: "active")
        #expect(q["had_kept_password"] == .bool(true))
        #expect(q["resign_in_error_kind"] == .string("refused_kept"))
    }

    @Test func aCallThatNeverTriedToSignInAgainLeavesItOut() {
        var report = PlaceReport(direction: .push, result: .failed)
        let same = ReSignInNote(tries: 2, hadKeptPassword: true, errorKind: "ok")
        report.note(reSignIn: same, since: same)
        let p = GatefoldTelemetry.properties(of: report, phase: "active")
        #expect(p["had_kept_password"] == nil)
        #expect(p["resign_in_error_kind"] == nil)
    }

    @MainActor @Test func aPlaceFetchThatNeededASignInSaysHowTheReSignInWent() async throws {
        let sync = StubSync()
        let reports = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-pull-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: Self.config, defaults: defaults, send: { reports.requests.append($0) })
        let store = LibraryStore(sync: sync, root: URL.temporaryDirectory.appending(path: "pull-\(UUID().uuidString)"))
        var book = LibraryBook(id: "b", title: "T", author: "A", origin: .cloud, added: Date(timeIntervalSince1970: 0))
        book.cloud = CloudBook(fastHash: "b", name: "b.epub")
        await sync.setRemoteFailure(.authenticationRequired, reSignIn: ReSignInNote(tries: 1, hadKeptPassword: false, errorKind: "no_kept_password"))
        _ = await store.remotePosition(for: book, telemetry: telemetry)
        let event = try Self.event(reports.requests.first)
        #expect(event.name == "gatefold_place_pull")
        #expect(event.properties["had_kept_password"] as? Bool == false)
        #expect(event.properties["resign_in_error_kind"] as? String == "no_kept_password")
    }

    @Test func aPullSaysWhoWroteTheCloudsPlaceAndWhetherItIsNewer() throws {
        let book = LibraryBook(id: "b", title: "T", author: "A", origin: .cloud, totalProgression: 0.40, lastOpened: Date(timeIntervalSince1970: 1000),
                               added: Date(timeIntervalSince1970: 0))
        let remote = ReadingPosition(cfi: "epubcfi(/6/8!/4/2/1:0)", pointer: "pbr:/webkit?##epubcfi(/6/8!/4/2/1:0)", totalProgression: 0.55,
                                     updated: Date(timeIntervalSince1970: 2000), source: .pocketBookNative)
        let report = LibraryStore.pullReport(remote: remote, local: book)
        let p = GatefoldTelemetry.properties(of: report, phase: "active")
        #expect(GatefoldTelemetry.eventName(of: report) == "gatefold_place_pull")
        #expect(p["result"] == .string("received"))
        #expect(p["remote_source"] == .string("e_reader"))
        #expect(p["remote_newer"] == .bool(true))
        #expect(p["remote_ahead"] == .bool(true))
        #expect(p["has_cfi"] == .bool(true))
        #expect(p["trigger"] == nil)
        #expect(!p.values.contains { if case let .string(s) = $0 { s.contains("epubcfi") || s.contains("pbr:") } else { false } })
    }

    @Test func aPullWithNoCloudPlaceIsSkipped() {
        let book = LibraryBook(id: "b", title: "T", author: "A", origin: .cloud, added: Date(timeIntervalSince1970: 0))
        let report = LibraryStore.pullReport(remote: nil, local: book)
        #expect(report.result == .skipped)
        #expect(report.reason == .noPlace)
    }

    @Test func aPushIsSentAsItsOwnEvent() throws {
        let sent = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-place-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: Self.config, defaults: defaults, send: { sent.requests.append($0) })
        telemetry.appPhase = "inactive"
        telemetry.capture(PlaceReport(direction: .push, result: .sent, trigger: .debounce))
        let event = try Self.event(sent.requests.first)
        #expect(event.name == "gatefold_place_push")
        #expect(event.properties["result"] as? String == "sent")
        #expect(event.properties["app_phase"] as? String == "inactive")
    }

    @Test func anExpiredBackgroundSendIsKeptForTheNextLaunchAndSentOnce() throws {
        let sent = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-later-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: Self.config, defaults: defaults, send: { sent.requests.append($0) })
        telemetry.captureLater(PlaceReport(direction: .push, result: .failed, reason: .backgroundExpired, trigger: .background))
        #expect(sent.requests.isEmpty, "nothing gets out while iOS is ending the app's time")

        let nextLaunch = GatefoldTelemetry(configuration: Self.config, defaults: defaults, send: { sent.requests.append($0) })
        nextLaunch.sendDeferred()
        nextLaunch.sendDeferred()
        #expect(sent.requests.count == 1)
        let event = try Self.event(sent.requests.first)
        #expect(event.name == "gatefold_place_push")
        #expect(event.properties["reason"] as? String == "background_expired")
        #expect(event.properties["background_expired"] as? Bool == true)
        #expect(event.properties["app_phase"] as? String == "background")
    }

    /// Turns counted when he leaves the app are kept and sent at the next launch or return, once; none counted, none kept.
    @Test func turnsCountedWhenHeLeavesAreSentAtTheNextLaunch() throws {
        let sent = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-turns-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: Self.config, defaults: defaults, send: { sent.requests.append($0) })
        var frames = TurnFrames()
        telemetry.captureLater(frames.take(), sent: .left, pipeline: .notMade)
        #expect(defaults.data(forKey: GatefoldTelemetry.deferredKey) == nil, "no turns, nothing kept")
        frames.add(.swipe, longestMs: 230)
        telemetry.captureLater(frames.take(), sent: .left, pipeline: .notMade)
        #expect(sent.requests.isEmpty)

        let nextLaunch = GatefoldTelemetry(configuration: Self.config, defaults: defaults, send: { sent.requests.append($0) })
        nextLaunch.sendDeferred()
        nextLaunch.sendDeferred()
        #expect(sent.requests.count == 1)
        let event = try Self.event(sent.requests.first)
        #expect(event.name == "gatefold_turn_frames")
        #expect(event.properties["first_200_400"] as? Int == 1)
        #expect(event.properties["sent"] as? String == "left")
    }

    /// Long presses go out as counts under a fixed set of names (`LongPresses`): on words, dropped and recovered, the
    /// first since launch apart, those off the words, and why it was sent. Nothing about the book or the words.
    @Test func longPressesSendOnlyTheirCounts() {
        var presses = LongPresses()
        presses.add(.dropped, firstSinceLaunch: true)
        presses.add(.selected, firstSinceLaunch: false)
        presses.add(.offWords, firstSinceLaunch: false)
        presses.recovered()
        presses.recognizersNotFound()
        presses.lateMenuOffered()
        presses.menuOfferedByPostcheck()
        presses.menuOfferedByPostcheck()
        presses.announcedMenuMissingAtLastLook()
        let p = GatefoldTelemetry.longPressesProperties(presses.take(), sent: .closed)
        #expect(Set(p.keys) == ["long_press_total", "long_press_dropped", "long_press_recovered", "first_total",
                                "first_dropped", "off_words", "recognizers_not_found", "late_menu_offered",
                                "menu_offered_by_postcheck", "announced_menu_missing_at_last_look", "sent"])
        #expect(p["announced_menu_missing_at_last_look"] == .int(1))
        #expect(p["late_menu_offered"] == .int(1))
        #expect(p["menu_offered_by_postcheck"] == .int(2))
        #expect(p["long_press_recovered"] == .int(1))
        #expect(p["recognizers_not_found"] == .int(1))
        #expect(p["long_press_total"] == .int(2))
        #expect(p["long_press_dropped"] == .int(1))
        #expect(p["first_total"] == .int(1))
        #expect(p["first_dropped"] == .int(1))
        #expect(p["off_words"] == .int(1))
        #expect(p["sent"] == .string("closed"))
    }

    /// Long presses counted when he leaves the app are kept and sent at the next launch or return, once; none counted,
    /// none kept.
    @Test func longPressesCountedWhenHeLeavesAreSentAtTheNextLaunch() throws {
        let sent = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-presses-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: Self.config, defaults: defaults, send: { sent.requests.append($0) })
        var presses = LongPresses()
        telemetry.captureLater(presses.take(), sent: .left)
        #expect(defaults.data(forKey: GatefoldTelemetry.deferredKey) == nil, "no presses, nothing kept")
        presses.add(.dropped, firstSinceLaunch: false)
        telemetry.captureLater(presses.take(), sent: .left)
        #expect(sent.requests.isEmpty)

        let nextLaunch = GatefoldTelemetry(configuration: Self.config, defaults: defaults, send: { sent.requests.append($0) })
        nextLaunch.sendDeferred()
        nextLaunch.sendDeferred()
        #expect(sent.requests.count == 1)
        let event = try Self.event(sent.requests.first)
        #expect(event.name == "gatefold_long_presses")
        #expect(event.properties["long_press_dropped"] as? Int == 1)
        #expect(event.properties["sent"] as? String == "left")
    }

    /// A book closed with no long press sends nothing.
    @Test func noLongPressSendsNothing() throws {
        let sent = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-nopress-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: Self.config, defaults: defaults, send: { sent.requests.append($0) })
        var presses = LongPresses()
        telemetry.capture(presses.take(), sent: .closed)
        #expect(sent.requests.isEmpty)
    }

    /// A jump's and an open's timing go out bucketed, under a fixed set of names, with nothing about the book.
    @Test func aJumpSendsOnlyItsBucketedTimes() {
        let p = GatefoldTelemetry.jumpProperties(riffled: false, msToArrive: 180, msToLift: 7593)
        #expect(Set(p.keys) == ["veil", "ms_to_arrive", "ms_to_lift"])
        #expect(p["veil"] == .string("dim"))
        #expect(p["ms_to_arrive"] == .int(250))
        #expect(p["ms_to_lift"] == .int(8000))
        #expect(GatefoldTelemetry.jumpProperties(riffled: true, msToArrive: 0, msToLift: 90_000)["ms_to_lift"] == .int(64000))
    }

    @Test func anOpenSendsOnlyItsBucketedTimeAndHowItShowed() {
        let p = GatefoldTelemetry.openProperties(msToFirstPage: 10_400, behindShelf: true, forced: false,
                                                 webView: EPUBNavigatorViewController.WebViewOrigin.handedOn.rawValue)
        #expect(Set(p.keys) == ["ms_to_first_page", "behind_shelf", "forced", "web_view"])
        #expect(p["ms_to_first_page"] == .int(16000))
        #expect(p["behind_shelf"] == .bool(true))
        #expect(p["forced"] == .bool(false))
        #expect(p["web_view"] == .string("handed_on"))
    }

    /// An open whose navigator made no spread says so, rather than sending nothing for it.
    @Test func anOpenWithNoSpreadSaysItsWebViewIsUnknown() {
        let p = GatefoldTelemetry.openProperties(msToFirstPage: 900, behindShelf: false, forced: true, webView: nil)
        #expect(p["web_view"] == .string("unknown"))
    }

    /// A chapter's arrival (gatefold#94): how it was asked for, its bucketed wait for words and its web view's kind. No book,
    /// chapter or place.
    @Test func aChapterArrivalSendsOnlyItsBucketAndItsWebView() {
        let p = GatefoldTelemetry.chapterArrivalProperties(.init(via: .turn, bucket: ChapterArrival.bucket(ms: 1400), webView: .reused),
                                                           firstSinceLaunch: false)
        #expect(Set(p.keys) == ["via", "time_to_words", "web_view", "first_since_launch", "outcome"])
        #expect(p["outcome"] == .string("arrived"))
        #expect(p["via"] == .string("turn"))
        #expect(p["time_to_words"] == .string("<2s"))
        #expect(p["web_view"] == .string("reused"))
        #expect(p["first_since_launch"] == .bool(false))
    }

    /// A jump also says where he tapped for it, and whether it was the first chapter to arrive since launch: CI's 5 to
    /// 12 s jump waits look made by the test rig, so only devices can say.
    @Test func aJumpSaysWhereHeTappedAndWhetherItWasTheFirstSinceLaunch() {
        let p = GatefoldTelemetry.chapterArrivalProperties(.init(via: .jump, bucket: ChapterArrival.bucket(ms: 6_000), webView: .new,
                                                                 from: .contents), firstSinceLaunch: true)
        #expect(Set(p.keys) == ["via", "time_to_words", "web_view", "first_since_launch", "jump_from", "outcome"])
        #expect(p["jump_from"] == .string("contents"))
        #expect(p["time_to_words"] == .string(">=5s"))
        #expect(p["first_since_launch"] == .bool(true))
    }

    /// A chapter that never placed and was recovered says how: by its reload, or by the last resort (gatefold#821).
    /// One that wasn't recovered sends no such key.
    @Test func aRecoveredChapterSaysHowAndOnlyThen() {
        let reloaded = GatefoldTelemetry.chapterArrivalProperties(.init(via: .jump, bucket: ">=5s", webView: .new, from: .contents,
                                                                        recovered: .reload), firstSinceLaunch: false)
        #expect(reloaded["recovered"] == .string("reload"))
        let lastResort = GatefoldTelemetry.chapterArrivalProperties(.init(via: .jump, bucket: ">=5s", webView: .reused, from: .link,
                                                                          recovered: .lastResort), firstSinceLaunch: false)
        #expect(lastResort["recovered"] == .string("last_resort"))
        #expect(Set(lastResort.keys) == ["via", "time_to_words", "web_view", "first_since_launch", "jump_from", "recovered", "outcome"])
        // A reload whose page another took the standby slot from, shown by the last resort: not a reload that was slow.
        let replaced = GatefoldTelemetry.chapterArrivalProperties(.init(via: .jump, bucket: ">=5s", webView: .new, from: .contents,
                                                                        recovered: .lastResortReplaced), firstSinceLaunch: false)
        #expect(replaced["recovered"] == .string("last_resort_replaced"))
    }

    /// A chapter whose load stood still after its answer and was replaced by a fresh page says so, and how long that page
    /// took to load, bucketed (gatefold#858, #861, #880). Nothing about the book or the place.
    @Test func aChapterReplacedSaysHowLongItsFreshPageTook() {
        let p = GatefoldTelemetry.chapterArrivalProperties(.init(via: .turn, bucket: ">=5s", webView: .reused, recovered: .loadStandby,
                                                                 standbyToLoaded: "<2s"), firstSinceLaunch: false)
        #expect(p["recovered"] == .string("load_standby"))
        #expect(p["standby_to_loaded"] == .string("<2s"))
        #expect(Set(p.keys) == ["via", "time_to_words", "web_view", "first_since_launch", "recovered", "standby_to_loaded", "outcome"])
    }

    /// Every arrival says how its watch ended: its words showed, it was still waiting when sent as slow, or he left first.
    @Test func aChapterHeLeftBeforeItArrivedSaysSo() {
        let left = GatefoldTelemetry.chapterArrivalProperties(.init(via: .jump, bucket: "<5s", webView: .new, from: .contents,
                                                                    outcome: .left), firstSinceLaunch: false)
        #expect(left["outcome"] == .string("left"))
        let waiting = GatefoldTelemetry.chapterArrivalProperties(.init(via: .turn, bucket: ">=5s", webView: .reused, outcome: .waiting),
                                                                 firstSinceLaunch: false)
        #expect(waiting["outcome"] == .string("waiting"))
    }

    /// Cold or warm is judged against the last run, which each launch then replaces.
    @MainActor @Test func aSecondLaunchOfTheSameBuildSoonAfterIsWarm() throws {
        let suite = "LaunchKind-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(LaunchHoldWatch.launchKind(build: "120", now: 1_000, defaults: defaults) == .cold, "the first ever")
        #expect(LaunchHoldWatch.launchKind(build: "120", now: 1_100, defaults: defaults) == .warm)
        #expect(LaunchHoldWatch.launchKind(build: "121", now: 1_200, defaults: defaults) == .cold, "an update")
        LaunchHoldWatch.ran(now: 5_000, defaults: defaults)
        #expect(LaunchHoldWatch.launchKind(build: "121", now: 8_000, defaults: defaults) == .warm, "ran until 5,000")
    }

    /// The launch's hold: only its bucket, whether the launch was cold or warm, whether it opened to the shelf or into
    /// a book, how long from the process starting to the first frame and to the shelf's covers drawn in `msBucket`'s
    /// steps (gatefold#1070, #1131), and whether iOS started the process ahead of him.
    @Test func aLaunchHoldSendsOnlyItsBucketItsKindAndItsTimes() {
        let p = GatefoldTelemetry.launchHoldProperties(ms: 640, kind: .cold, opensTo: .shelf, toFirstFrameMs: 2_310,
                                                       toCoversDrawnMs: 2_900, prewarmed: false, ownBeforeFirstFrameMs: 37)
        #expect(Set(p.keys) == ["longest_hold", "launch", "opens_to", "to_first_frame", "to_covers_drawn", "prewarmed",
                                "own_before_first_frame"])
        #expect(p["longest_hold"] == .string("<1s"))
        #expect(p["launch"] == .string("cold"))
        #expect(p["opens_to"] == .string("shelf"))
        #expect(p["to_first_frame"] == .int(4000))
        #expect(p["to_covers_drawn"] == .int(4000))
        #expect(p["prewarmed"] == .bool(false))
    }

    /// A launch whose process start the kernel didn't give sends no times; one into a book, whose shelf is under it,
    /// sends no covers' time.
    @Test func aLaunchWithoutItsStartOrIntoABookSendsNoTimeItCannotKnow() {
        let p = GatefoldTelemetry.launchHoldProperties(ms: 90, kind: .warm, opensTo: .shelf, toFirstFrameMs: nil,
                                                       toCoversDrawnMs: nil, prewarmed: true, ownBeforeFirstFrameMs: 20)
        #expect(Set(p.keys) == ["longest_hold", "launch", "opens_to", "prewarmed", "own_before_first_frame"])
        #expect(p["prewarmed"] == .bool(true))
        let book = GatefoldTelemetry.launchHoldProperties(ms: 90, kind: .cold, opensTo: .book, toFirstFrameMs: 1_200,
                                                          toCoversDrawnMs: nil, prewarmed: false, ownBeforeFirstFrameMs: 20)
        #expect(Set(book.keys) == ["longest_hold", "launch", "opens_to", "to_first_frame", "prewarmed",
                                   "own_before_first_frame"])
        #expect(book["opens_to"] == .string("book"))
    }

    /// Our own work on main before the launch's first frame (`OwnLaunchWork`, gatefold#1139), in steps fine around its
    /// 50 ms bar, so a phone's launch says how near the bar it is: a bucketed time, nothing about the books.
    @Test func aLaunchHoldSendsOurOwnWorkBeforeTheFirstFrameInFineSteps() {
        func sent(_ ms: Int) -> GatefoldTelemetry.Value? {
            GatefoldTelemetry.launchHoldProperties(ms: 90, kind: .cold, opensTo: .shelf, toFirstFrameMs: 900,
                                                   toCoversDrawnMs: 1_100, prewarmed: false,
                                                   ownBeforeFirstFrameMs: ms)["own_before_first_frame"]
        }
        #expect(sent(0) == .int(10))
        #expect(sent(37) == .int(40))
        #expect(sent(49) == .int(50))
        #expect(sent(50) == .int(75))
        #expect(sent(156) == .int(250))
        #expect(sent(4_000) == .int(2000))
    }

    /// The reopen picture as he left (gatefold#850): how long its drawing held main, bucketed, and whether one was kept.
    @Test func theReopenPictureSendsOnlyItsMainTimeAndWhetherItWasKept() {
        let p = GatefoldTelemetry.reopenPictureProperties(mainMs: 340, kept: true)
        #expect(Set(p.keys) == ["main_ms", "kept"])
        #expect(p["main_ms"] == .int(500))
        #expect(p["kept"] == .bool(true))
        #expect(GatefoldTelemetry.reopenPictureProperties(mainMs: 4545, kept: false)["main_ms"] == .int(8000))
    }

    /// An open's holds (gatefold#832): a count for each bucket from 100 ms, the longest's bucket, and whether it was the
    /// first open since launch. Nothing about the book.
    @Test func anOpensHoldsSendOnlyCounts() {
        var holds = OpenHolds(asked: 0)
        holds.frame(at: 2.2)
        holds.frame(at: 2.73)
        for twentieth in 1...560 { holds.frame(at: 2.73 + Double(twentieth) / 20) }
        let report = try! #require(holds.report)
        let p = GatefoldTelemetry.openHoldsProperties(report, firstSinceLaunch: true)
        #expect(Set(p.keys) == ["holds", "longest_hold", "longest_ms", "first_since_launch", "holds_100_250",
                                "holds_250_500", "holds_500_1000", "holds_1000_2000", "holds_ge2000"])
        #expect(p["holds"] == .int(2))
        #expect(p["holds_ge2000"] == .int(1))
        #expect(p["holds_500_1000"] == .int(1))
        #expect(p["holds_100_250"] == .int(0))
        #expect(p["longest_hold"] == .string("ge2000"))
        #expect(p["first_since_launch"] == .bool(true))
    }

    /// An open's longest hold also goes in `msBucket`'s steps, which part a 2 s hold from a 4 s one: the first open's
    /// QuickLook load held main 1.7 to 4.1 s on CI (gatefold#1070), all of it `ge2000` above.
    @Test func anOpensLongestHoldAlsoGoesInMillisecondSteps() {
        var holds = OpenHolds(asked: 0)
        holds.frame(at: 1)
        holds.frame(at: 4.6)
        for twentieth in 1...560 { holds.frame(at: 4.6 + Double(twentieth) / 20) }
        let p = GatefoldTelemetry.openHoldsProperties(try! #require(holds.report), firstSinceLaunch: true)
        #expect(p["longest_hold"] == .string("ge2000"))
        #expect(p["longest_ms"] == .int(4000))
    }

    /// An open with no hold says so: its longest gap is under 100 ms.
    @Test func anOpenWithNoHoldSendsItsLongestAsUnder100ms() {
        var holds = OpenHolds(asked: 0)
        for twentieth in 1...620 { holds.frame(at: Double(twentieth) / 20) }
        let p = GatefoldTelemetry.openHoldsProperties(try! #require(holds.report), firstSinceLaunch: false)
        #expect(p["holds"] == .int(0))
        #expect(p["longest_hold"] == .string("lt100"))
        #expect(p["first_since_launch"] == .bool(false))
    }

    /// A sheet's open (gatefold#1122): which sheet, its longest hold's bucket, and whether it was the first of its sheet
    /// and the first sheet of the launch. Nothing about the book or the sheet's words.
    @Test func aSheetsOpenSendsOnlyItsSheetHoldAndPlaceInTheLaunch() {
        let p = GatefoldTelemetry.sheetOpenProperties(sheet: .search, longestMs: 320, firstOfSheet: true, firstSheet: false)
        #expect(Set(p.keys) == ["sheet", "longest_hold", "first_of_sheet", "first_sheet"])
        #expect(p["sheet"] == .string("search"))
        #expect(p["longest_hold"] == .string("300_500"))
        #expect(p["first_of_sheet"] == .bool(true))
        #expect(p["first_sheet"] == .bool(false))
    }

    /// Each sheet goes by a fixed name, never a title or words from it.
    @Test func everySheetHasAFixedName() {
        #expect(ReaderSheet.allCases.map(\.rawValue)
            == ["search", "contents", "your_page", "highlight", "note", "sign_in"])
    }

    /// The open is sent as `gatefold_sheet_open`, with only its own properties and those every event carries (the build,
    /// the system's version and the kind of device): no string in it but a fixed name, a bucket or those.
    @Test func aSheetsOpenIsSentWithNothingElse() throws {
        let sent = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-test-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: .init(apiKey: "phc_test", captureURL: URL(string: "https://example.invalid/e/")!),
                                          defaults: defaults, send: { sent.requests.append($0) })
        telemetry.captureSheetOpen(.contents, longestMs: 41, firstOfSheet: false, firstSheet: false)
        #expect(sent.requests.count == 1)
        let body = try #require(sent.requests.first?.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["event"] as? String == "gatefold_sheet_open")
        let props = try #require(json["properties"] as? [String: Any])
        let common: Set<String> = ["app", "app_version", "app_build", "os_version", "device_class",
                                   "$process_person_profile", "$geoip_disable"]
        #expect(Set(props.keys) == common.union(["sheet", "longest_hold", "first_of_sheet", "first_sheet"]))
        #expect(props["sheet"] as? String == "contents")
        #expect(props["longest_hold"] as? String == "lt50")
    }

    /// Without a configuration (DEBUG builds, UI tests, the fake Cloud) nothing is sent.
    @Test func aSheetsOpenIsNotSentWithoutAConfiguration() {
        let sent = Box()
        let telemetry = GatefoldTelemetry(configuration: nil, send: { _ in sent.count += 1 })
        telemetry.captureSheetOpen(.search, longestMs: 300, firstOfSheet: true, firstSheet: true)
        #expect(sent.count == 0)
    }

    /// The page count's time (gatefold#832): in wide steps, with its chapters, its counters, whether it finished and
    /// whether it gave way to his turns. Nothing about the book.
    @Test func thePageCountSendsOnlyItsTimeInSteps() {
        let p = GatefoldTelemetry.pageCountProperties(ms: 6_800, chapters: 16, counted: 16, counters: 3, waitedForTurns: false)
        #expect(Set(p.keys) == ["count_time", "per_chapter", "chapters", "counters", "complete", "waited_for_turns"])
        #expect(p["count_time"] == .string("5_10s"))
        #expect(p["per_chapter"] == .string("250_500ms"))
        #expect(p["chapters"] == .string("10_20"))
        #expect(p["counters"] == .int(3))
        #expect(p["complete"] == .bool(true))
        #expect(p["waited_for_turns"] == .bool(false))
    }

    /// A count with a chapter left uncounted says so.
    @Test func aCountWithAChapterLeftIsNotComplete() {
        let p = GatefoldTelemetry.pageCountProperties(ms: 41_000, chapters: 52, counted: 51, counters: 3, waitedForTurns: true)
        #expect(p["count_time"] == .string("40_80s"))
        #expect(p["per_chapter"] == .string("500_1000ms"))
        #expect(p["chapters"] == .string("40_80"))
        #expect(p["complete"] == .bool(false))
        #expect(p["waited_for_turns"] == .bool(true))
    }

    /// The waits before the reader's server (gatefold#832): a count for each kind and bucket, the loads in all, and why
    /// it was sent. Nothing about the book or the chapter.
    @Test func theServerWaitsSendOnlyCounts() {
        var waits = ServerWaits()
        waits.add(.first, ms: 5_800)
        waits.openNeighbour(ms: 5_800)
        waits.add(.later, ms: 128)
        let p = GatefoldTelemetry.serverWaitsProperties(waits.take(), sent: .closed)
        var keys: Set<String> = ["loads", "sent", "unanswered_stopped", "unreached_first", "unreached_later"]
        for stage in ["started", "resource_ready", "length_read", "file_opened", "body_read", "read_done", "response_sent"] {
            keys.insert("unanswered_\(stage)")
        }
        // The chapter kept beside the page after an open (gatefold#94), apart from every other first document.
        for kind in ["first", "later", "open_neighbour"] {
            for bucket in ["lt250", "250_500", "500_1000", "1000_2000", "2000_4000", "4000_8000", "ge8000"] {
                keys.insert("\(kind)_\(bucket)")
            }
        }
        #expect(Set(p.keys) == keys)
        #expect(p["first_4000_8000"] == .int(1))
        #expect(p["open_neighbour_4000_8000"] == .int(1))
        #expect(p["later_lt250"] == .int(1))
        #expect(p["loads"] == .int(2))
        #expect(p["sent"] == .string("closed"))
    }

    /// A chapter request that reached the server and stood still unanswered is counted by the server's last step and
    /// whether WebKit stopped it (gatefold#94): counts only, nothing about the book or the chapter.
    @Test func theServerWaitsCountUnansweredRequestsByStage() {
        var waits = ServerWaits()
        waits.add(.first, ms: 5_800)
        waits.unanswered(RequestServe(stage: .readDone, cacheHit: false, stopped: true))
        let p = GatefoldTelemetry.serverWaitsProperties(waits.take(), sent: .closed)
        for stage in ["started", "resource_ready", "length_read", "file_opened", "body_read", "response_sent"] {
            #expect(p["unanswered_\(stage)"] == .int(0))
        }
        #expect(p["unanswered_read_done"] == .int(1))
        #expect(p["unanswered_stopped"] == .int(1))
        #expect(p["loads"] == .int(1))
    }

    /// A chapter request that hadn't reached the server when its load stood still is counted by kind (gatefold#94):
    /// counts only, nothing about the book or the chapter.
    @Test func theServerWaitsCountRequestsThatNeverReachedIt() {
        var waits = ServerWaits()
        waits.unreached(.first)
        waits.unreached(.later)
        waits.unreached(.later)
        let p = GatefoldTelemetry.serverWaitsProperties(waits.take(), sent: .left)
        #expect(p["unreached_first"] == .int(1))
        #expect(p["unreached_later"] == .int(2))
        #expect(p["loads"] == .int(0))
    }

    /// A chapter page's waits from its load's start until shown (gatefold#94): a count for each kind and bucket, the
    /// loads in all, and why it was sent. Nothing about the book or the chapter.
    @Test func theShownWaitsSendOnlyCounts() {
        var waits = ShownWaits()
        waits.began(1, kind: .first, ms: 0)
        waits.began(2, kind: .later, ms: 10_000)
        waits.shown(1, ms: 4_500)
        waits.shown(2, ms: 11_300)
        let p = GatefoldTelemetry.shownWaitsProperties(waits.take(), sent: .left)
        var keys: Set<String> = ["loads", "sent"]
        for kind in ["first", "later"] {
            for bucket in ["lt250", "250_500", "500_1000", "1000_2000", "2000_4000", "4000_8000", "ge8000"] {
                keys.insert("\(kind)_\(bucket)")
            }
        }
        #expect(Set(p.keys) == keys)
        #expect(p["first_4000_8000"] == .int(1))
        #expect(p["later_1000_2000"] == .int(1))
        #expect(p["loads"] == .int(2))
        #expect(p["sent"] == .string("left"))
    }

    /// A turn's longest frame lands in the bucket whose range holds it: <50, 50-100, 100-200, 200-400, >=400 ms.
    @Test func aTurnsLongestFrameIsBucketedByItsRange() {
        #expect(TurnFrames.bucket(ms: 0) == .under50)
        #expect(TurnFrames.bucket(ms: 49) == .under50)
        #expect(TurnFrames.bucket(ms: 50) == .to100)
        #expect(TurnFrames.bucket(ms: 99) == .to100)
        #expect(TurnFrames.bucket(ms: 100) == .to200)
        #expect(TurnFrames.bucket(ms: 199) == .to200)
        #expect(TurnFrames.bucket(ms: 200) == .to400)
        #expect(TurnFrames.bucket(ms: 399) == .to400)
        #expect(TurnFrames.bucket(ms: 400) == .over400)
        #expect(TurnFrames.bucket(ms: 5_000) == .over400)
    }

    /// The first turn after the book opens is its own kind, whether tapped or swiped; the turns after it go by input.
    @Test func theFirstTurnAfterTheOpenIsItsOwnKind() {
        var frames = TurnFrames()
        #expect(frames.add(.swipe, longestMs: 450) == nil)
        #expect(frames.add(.tap, longestMs: 30) == nil)
        #expect(frames.add(.swipe, longestMs: 120) == nil)
        #expect(frames.add(.tap, longestMs: 60) == nil)
        let p = GatefoldTelemetry.turnFramesProperties(frames.take(), sent: .closed)
        #expect(p["first_ge400"] == .int(1))
        #expect(p["swipe_ge400"] == .int(0), "the first turn isn't counted again as a swipe")
        #expect(p["tap_lt50"] == .int(1))
        #expect(p["tap_50_100"] == .int(1))
        #expect(p["swipe_100_200"] == .int(1))
        #expect(p["turns"] == .int(4))
        #expect(p["sent"] == .string("closed"))
    }

    /// Each turn's leaf as it began goes out as counts (ready, being made, neither), and each leaf pictured by main's
    /// time for it (<25, 25-50, 50-100, >=100 ms). A leaf counts with the turns and never sends a summary by itself.
    @Test func turnsSendTheirLeafAsTheyBeganAndEachLeafsTime() {
        var frames = TurnFrames()
        frames.addLeaf(mainMs: 24)
        frames.addLeaf(mainMs: 40)
        frames.addLeaf(mainMs: 66)
        frames.addLeaf(mainMs: 642)
        #expect(frames.add(.tap, longestMs: 80, leaf: .ready) == nil)
        #expect(frames.add(.tap, longestMs: 90, leaf: .making) == nil)
        #expect(frames.add(.swipe, longestMs: 70, leaf: .absent) == nil)
        #expect(frames.add(.tap, longestMs: 60, leaf: .ready) == nil)
        let p = GatefoldTelemetry.turnFramesProperties(frames.take(), sent: .closed)
        #expect(p["leaf_ready"] == .int(2))
        #expect(p["leaf_making"] == .int(1))
        #expect(p["leaf_absent"] == .int(1))
        #expect(p["leaf_ms_lt25"] == .int(1))
        #expect(p["leaf_ms_25_50"] == .int(1))
        #expect(p["leaf_ms_50_100"] == .int(1))
        #expect(p["leaf_ms_ge100"] == .int(1))
        #expect(p["turns"] == .int(4), "leaves are not turns")
        #expect(TurnFrames.leafBucket(ms: 25) == .to50)
        #expect(TurnFrames.leafBucket(ms: 50) == .to100)
        #expect(TurnFrames.leafBucket(ms: 100) == .over100)
    }

    /// One summary for every 50 turns, not one event a turn: the 50th turn hands back the batch and starts the next.
    /// A batch after the first has no first turn in it.
    @Test func everyFiftyTurnsMakeOneSummary() {
        var frames = TurnFrames()
        for n in 1..<TurnFrames.batch { #expect(frames.add(.tap, longestMs: 20) == nil, "turn \(n)") }
        let batch = frames.add(.tap, longestMs: 20)
        #expect(batch?.turns == 50)
        let p = GatefoldTelemetry.turnFramesProperties(batch!, sent: .batch)
        #expect(p["first_lt50"] == .int(1))
        #expect(p["tap_lt50"] == .int(49))
        #expect(p["sent"] == .string("batch"))
        #expect(frames.add(.tap, longestMs: 20) == nil)
        let rest = frames.take()
        #expect(rest.turns == 1)
        #expect(GatefoldTelemetry.turnFramesProperties(rest, sent: .left)["first_lt50"] == .int(0))
        #expect(frames.take().turns == 0, "taken: nothing left to send")
    }

    /// His refused jumps: a count for each path and end, the refusals in all, and why it was sent. Nothing about the book,
    /// the page or him.
    @Test func aRefusedJumpsSummarySendsOnlyCounts() {
        var jumps = RefusedJumpCounts()
        _ = jumps.add(.scrubber, .resent)
        _ = jumps.add(.search, .gaveUp)
        let p = GatefoldTelemetry.refusedJumpsProperties(jumps.take(), sent: .closed)
        #expect(p["scrubber_resent"] == .int(1))
        #expect(p["search_gave_up"] == .int(1))
        #expect(p["contents_dropped"] == .int(0))
        #expect(p["refusals"] == .int(2))
        #expect(p["sent"] == .string("closed"))
        let names = Set(p.keys)
        let counted = Set(RefusedJumpCounts.Path.allCases.flatMap { path in RefusedJumpCounts.End.allCases.map { "\(path.rawValue)_\($0.rawValue)" } })
        #expect(names == counted.union(["refusals", "sent"]), "a property other than the counts")
    }

    /// Counts only: a count for each kind and bucket, for each leaf as a turn began and each leaf's time, the turns in
    /// all, and why it was sent. Nothing about the book.
    @Test func aTurnSummarySendsOnlyCounts() {
        var frames = TurnFrames()
        frames.add(.tap, longestMs: 80)
        let p = GatefoldTelemetry.turnFramesProperties(frames.take(), sent: .left)
        var keys: Set<String> = ["turns", "sent", "curl_pipeline_format", "curl_pipeline_fallback", "leaf_ready", "leaf_making", "leaf_absent",
                                 "leaf_ms_lt25", "leaf_ms_25_50", "leaf_ms_50_100", "leaf_ms_ge100",
                                 "drawn_metal", "drawn_swiftui", "drawn_fade"]
        for kind in ["first", "tap", "swipe"] {
            for bucket in ["lt50", "50_100", "100_200", "200_400", "ge400"] { keys.insert("\(kind)_\(bucket)") }
        }
        #expect(Set(p.keys) == keys)
        for (key, value) in p where !["sent", "curl_pipeline_format", "curl_pipeline_fallback"].contains(key) {
            guard case .int = value else { Issue.record("\(key) is a count"); continue }
        }
    }

    /// The summary holding the install's first curl says, as a boolean, whether SwiftUI drew it before the Metal
    /// pipeline was made (gatefold#1048). It's the only key added; the next summary doesn't carry it.
    @Test func theInstallsFirstCurlSaysWhetherItFellBack() {
        var frames = TurnFrames()
        frames.add(.tap, longestMs: 900, drawn: .swiftui, firstCurlOfInstall: true)
        let first = GatefoldTelemetry.turnFramesProperties(frames.take(), sent: .closed)
        #expect(first["first_curl_fallback"] == .bool(true))
        frames.add(.tap, longestMs: 30, drawn: .metal)
        let next = GatefoldTelemetry.turnFramesProperties(frames.take(), sent: .closed)
        #expect(next["first_curl_fallback"] == nil)
        #expect(Set(first.keys) == Set(next.keys).union(["first_curl_fallback"]))
    }

    /// Each summary says what the curl's pipeline was made into, and why it is 8-bit when the screen wanted extended
    /// range: a device that renders none (CI's simulator, family Apple2), or Metal turning the extended-range one down.
    /// Strings from a fixed set, nothing about the book.
    @Test func aTurnSummarySaysWhatTheCurlsPipelineWasMadeInto() {
        var frames = TurnFrames()
        frames.add(.tap, longestMs: 30, drawn: .metal)
        let unsupported = GatefoldTelemetry.turnFramesProperties(
            frames.take(), sent: .closed, pipeline: CurlPipeline(format: "bgra8Unorm", fallback: .unsupported))
        #expect(unsupported["curl_pipeline_format"] == .string("bgra8Unorm"))
        #expect(unsupported["curl_pipeline_fallback"] == .string("unsupported"))
        frames.add(.tap, longestMs: 30, drawn: .metal)
        let wide = GatefoldTelemetry.turnFramesProperties(
            frames.take(), sent: .closed, pipeline: CurlPipeline(format: "bgr10_xr", fallback: .none))
        #expect(wide["curl_pipeline_format"] == .string("bgr10_xr"))
        #expect(wide["curl_pipeline_fallback"] == .string("none"))
        frames.add(.tap, longestMs: 900, drawn: .swiftui)
        let early = GatefoldTelemetry.turnFramesProperties(frames.take(), sent: .left)
        #expect(early["curl_pipeline_format"] == .string("none"), "a summary sent before the pipeline is made says so")
    }

    /// A day's turn hitches from MetricKit: the turns, their hitch and animation time in whole ms (hitch ms per second is
    /// one over the other), and its bucket. Counts only, nothing about the book or the time.
    @Test func aDaysTurnHitchesSendOnlyCounts() throws {
        let hitches = try #require(TurnHitches.sum([
            .init(name: TurnHitches.name, category: TurnHitches.category, turns: 40, hitchMs: 187.6, animationMs: 30_000.4),
        ]))
        let p = GatefoldTelemetry.turnHitchesProperties(hitches)
        #expect(Set(p.keys) == ["turns", "hitch_ms", "animation_ms", "bucket"])
        #expect(p["turns"] == .int(40))
        #expect(p["hitch_ms"] == .int(188))
        #expect(p["animation_ms"] == .int(30_000))
        #expect(p["bucket"] == .string("5_10"))
    }

    @Test func aBucketIsTheBoundJustAbove() {
        #expect(GatefoldTelemetry.msBucket(249) == 250)
        #expect(GatefoldTelemetry.msBucket(250) == 500)
        #expect(GatefoldTelemetry.msBucket(63_999) == 64000)
    }

    @Test func nothingIsKeptWithoutAConfiguration() throws {
        let sent = Box()
        let defaults = try #require(UserDefaults(suiteName: "telemetry-off-\(UUID().uuidString)"))
        let telemetry = GatefoldTelemetry(configuration: nil, defaults: defaults, send: { sent.requests.append($0) })
        telemetry.captureLater(PlaceReport(direction: .push, result: .failed, reason: .backgroundExpired))
        #expect(defaults.data(forKey: GatefoldTelemetry.deferredKey) == nil)
    }
}

private final class Box: @unchecked Sendable {
    var count = 0
    var requests: [URLRequest] = []
}
