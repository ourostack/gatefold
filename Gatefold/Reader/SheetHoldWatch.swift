import GatefoldCore
import QuartzCore
import UIKit

/// The reader's sheets and panels, by fixed names, for counts-only telemetry (`SheetHoldWatch`).
enum ReaderSheet: String, CaseIterable, Sendable {
    case search, contents
    case yourPage = "your_page"
    case highlight, note
    case signIn = "sign_in"
}

/// Watches the frames of the 1.5 s after he asks for one of the reader's sheets (`SheetOpenHold`) and sends the longest
/// gap, with which sheet it was and whether it was the first of its sheet and the first sheet of the launch
/// (gatefold#1122). CI's simulator says a first open holds main longer than its repeats; a device says whether he
/// feels it. An open that leaves the screen inside the window is not sent, and neither is one another ask cuts short.
@MainActor
final class SheetHoldWatch: NSObject {
    private static var current: SheetHoldWatch?
    private static var tally = SheetOpenHold.Tally()

    private let sheet: ReaderSheet
    private let firstOfSheet: Bool
    private let firstSheet: Bool
    private var hold: SheetOpenHold
    private var link: CADisplayLink?
    private var observers: [NSObjectProtocol] = []

    private init(sheet: ReaderSheet, asked: Double, firstOfSheet: Bool, firstSheet: Bool) {
        self.sheet = sheet
        self.firstOfSheet = firstOfSheet
        self.firstSheet = firstSheet
        hold = SheetOpenHold(asked: asked)
    }

    /// He asked for `sheet`: as its state turns on, before the sheet is built.
    static func asked(_ sheet: ReaderSheet) {
        let place = tally.asked(sheet.rawValue)
        current?.stop(send: false)
        guard UIApplication.shared.applicationState == .active else { return }
        let watch = SheetHoldWatch(sheet: sheet, asked: CACurrentMediaTime(), firstOfSheet: place.firstOfSheet,
                                   firstSheet: place.firstSheet)
        current = watch
        watch.start()
    }

    private func start() {
        let link = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        let leave: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hold.left()
                self.stop(send: false)
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main, using: leave),
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main, using: leave),
        ]
    }

    @objc private func frame(_ link: CADisplayLink) {
        hold.frame(at: link.timestamp)
        if hold.isOver { stop(send: true) }
    }

    private func stop(send: Bool) {
        guard link != nil else { return }
        link?.invalidate()
        link = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if Self.current === self { Self.current = nil }
        guard send, let longest = hold.longestMsToSend else { return }
        readerLog.notice("sheet \(self.sheet.rawValue, privacy: .public): main held at most \(longest, privacy: .public) ms in the 1.5 s after the ask; first of its sheet \(self.firstOfSheet, privacy: .public), first sheet \(self.firstSheet, privacy: .public)")
        GatefoldTelemetry.shared.captureSheetOpen(sheet, longestMs: longest, firstOfSheet: firstOfSheet,
                                                  firstSheet: firstSheet)
    }
}
