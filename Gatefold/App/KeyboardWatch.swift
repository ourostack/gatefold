#if DEBUG
import GameController

/// UI tests only: says in reader.log whether a hardware keyboard is connected, at launch and each time one comes or
/// goes. Whether the page's web view taking first responder sets up the on-screen keyboard or a hardware one's depends
/// on it, and a CI simulator has no Simulator.app to connect the Mac's keyboard, which XCTest's key presses may change.
@MainActor enum KeyboardWatch {
    private static var started = false
    private static var observers: [NSObjectProtocol] = []

    static func startIfUITest() {
        guard LaunchOptions.isUITest, !started else { return }
        started = true
        readerLog.notice("keys: a hardware keyboard at launch: \(GCKeyboard.coalesced != nil ? "yes" : "no", privacy: .public)")
        for (name, said) in [(Notification.Name.GCKeyboardDidConnect, "connected"), (.GCKeyboardDidDisconnect, "gone")] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                readerLog.notice("keys: a hardware keyboard \(said, privacy: .public)")
            })
        }
    }
}
#endif
