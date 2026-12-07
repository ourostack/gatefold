#if DEBUG
import Foundation
import GatefoldCore
import QuartzCore
import UIKit

/// Tests only: the app's own frame clock for the hitch census (`HitchUITests`). Between the test's start and stop
/// (Darwin notifications) a display link on the main run loop writes down the time of every frame it is given; the
/// test reads the times back and counts the frames that came late. A frame that comes late is the main thread busy
/// past a refresh, which is the jank he sees in a turn or a rotation.
///
/// Apple's hitch metrics (`XCTHitchMetric`, `XCTOSSignpostMetric`'s animation hitches) report no figures on the
/// simulator, so the clock is the app's own, as Ouro Feel's `FeelHitches` (whose analysis the test follows). Only
/// frame times are kept: walking the view tree each frame, as Ouro Feel's recorder does to film elements, would add
/// its own cost to every frame it times.
///
/// The names are `FrameLogNames` (GatefoldCore). The test passes a directory it can read in `GATEFOLD_FRAME_LOG_DIR`
/// (a simulator app reaches the runner's temporary directory). On start the app writes `started` there; on stop it
/// writes `frames.txt`: the refresh the display link reported, then one frame time a line, in seconds of
/// `CACurrentMediaTime`, then `turn <began> <ended>` for each page turn that ended while it ran, in the same seconds
/// (`noteTurn`), so a test can judge a turn by its own frames (`FrameHitches.turnFrames`). Debug builds in a UI-test
/// launch only.
@MainActor
final class FrameLog: NSObject {
    static let directoryVariable = FrameLogNames.directoryVariable
    static let startNotification = FrameLogNames.startNotification
    static let stopNotification = FrameLogNames.stopNotification
    static let startedFile = FrameLogNames.startedFile
    static let framesFile = FrameLogNames.framesFile
    /// Posted on main with the sheet's name as its object when the test asks the reader to open a sheet
    /// (`FrameLogNames.openNotification`); the reader opens it as its button would.
    static let openSheet = Notification.Name("FrameLog.openSheet")
    /// The longest a log runs, so a test that never says stop cannot keep a display link going for good.
    static let cap: CFTimeInterval = 120

    private static var shared: FrameLog?
    private let directory: URL
    private let profiles: Bool
    private var link: CADisplayLink?
    private var times: [CFTimeInterval] = []
    private var turns: [(began: CFTimeInterval, ended: CFTimeInterval)] = []
    private var refresh: CFTimeInterval = 0

    private init(directory: URL, profiles: Bool) {
        self.directory = directory
        self.profiles = profiles
    }

    /// Listens for the test's start and stop when the test asked for a frame log; does nothing otherwise.
    static func startIfAsked(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard LaunchOptions.isUITest, shared == nil, let path = environment[directoryVariable], !path.isEmpty else { return }
        shared = FrameLog(directory: URL(fileURLWithPath: path, isDirectory: true),
                          profiles: environment[FrameLogNames.profileVariable] == "1")
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, nil, frameLogStarted, startNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, nil, frameLogStopped, stopNotification as CFString, nil, .deliverImmediately)
        for sheet in FrameLogNames.sheets {
            CFNotificationCenterAddObserver(center, nil, frameLogOpenSheet, FrameLogNames.openNotification(sheet) as CFString,
                                            nil, .deliverImmediately)
        }
        readerLog.notice("frame log: listening, writing to \(path, privacy: .public)")
    }

    fileprivate static func begin() { shared?.begin() }
    fileprivate static func end() { shared?.end() }

    /// A page turn's span, from its start until it landed (`FrameWatch`), kept while a log runs.
    static func noteTurn(began: CFTimeInterval, ended: CFTimeInterval) {
        guard let shared, shared.link != nil else { return }
        shared.turns.append((began, ended))
    }

    private func begin() {
        link?.invalidate()
        times = []
        turns = []
        times.reserveCapacity(4096)
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        if profiles { MainThreadWatch.profileStart() }
        try? Data().write(to: directory.appendingPathComponent(Self.startedFile), options: .atomic)
    }

    @objc private func tick(_ link: CADisplayLink) {
        times.append(link.timestamp)
        if link.duration > 0 { refresh = link.duration }
        if let first = times.first, link.timestamp - first >= Self.cap { end() }
    }

    private func end() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        let text = Self.text(refresh: refresh, times: times, turns: turns)
        times = []
        turns = []
        try? Data(text.utf8).write(to: directory.appendingPathComponent(Self.framesFile), options: .atomic)
        guard profiles else { return }
        let profile = directory.appendingPathComponent(FrameLogNames.profileFile)
        MainThreadWatch.profileStop { text in try? Data(text.utf8).write(to: profile, options: .atomic) }
    }

    /// The file's text: `refresh <seconds>`, then a frame time a line, then `turn <began> <ended>` a turn.
    nonisolated static func text(refresh: CFTimeInterval, times: [CFTimeInterval],
                                 turns: [(began: CFTimeInterval, ended: CFTimeInterval)] = []) -> String {
        (["refresh \(refresh)"] + times.map { String($0) } + turns.map { "turn \($0.began) \($0.ended)" })
            .joined(separator: "\n") + "\n"
    }
}

// Not main-actor code: Darwin notifications may arrive on any thread, so the callbacks hop to the main queue.
private let frameLogStarted: CFNotificationCallback = { _, _, _, _, _ in
    DispatchQueue.main.async { MainActor.assumeIsolated { FrameLog.begin() } }
}
private let frameLogStopped: CFNotificationCallback = { _, _, _, _, _ in
    DispatchQueue.main.async { MainActor.assumeIsolated { FrameLog.end() } }
}
private let frameLogOpenSheet: CFNotificationCallback = { _, _, name, _, _ in
    guard let name = name?.rawValue as String?,
          let sheet = FrameLogNames.sheets.first(where: { FrameLogNames.openNotification($0) == name }) else { return }
    DispatchQueue.main.async { NotificationCenter.default.post(name: FrameLog.openSheet, object: sheet) }
}
#endif
