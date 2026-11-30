import SwiftUI
import UIKit
import XCTest
@testable import Gatefold

/// The shelf has no navigation bar of its own, hidden or not. Its NavigationStack pushed nothing (Catalogs and
/// sign-in bring their own stacks) and hid its bar, and that hidden bar stayed laid out under the reader: each time
/// the controls brought the status bar in, UIKit slid the hidden bar 32 pt under the cover. On main's run
/// 46285674021 one of those slides was started twice and stopped once on a bar out of the layer tree, so XCTest's
/// count of running animations never came back to zero and a tap waited out its 60 s twice
/// ("xctest hold: … on UIKitNavigationBar … off any superlayer, hidden").
@MainActor
final class ShelfStackTests: XCTestCase {
    private struct Shelf: View {
        @Namespace private var covers
        var body: some View { LibraryView(namespace: covers) { _ in } }
    }

    private func controllers(under root: UIViewController) -> [UIViewController] {
        [root] + root.children.flatMap { controllers(under: $0) }
    }

    func testTheShelfHasNoNavigationController() async throws {
        let app = AppModel(sync: StubSync(), libraryRoot: URL.temporaryDirectory.appending(path: "shelf-stack-\(UUID().uuidString)"))
        let host = UIHostingController(rootView: Shelf().environment(app))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        // SwiftUI builds the stack's controller once the hosting view is laid out.
        for _ in 0..<5 {
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        let stacks = controllers(under: host).filter { $0 is UINavigationController }
        XCTAssertTrue(stacks.isEmpty, "the shelf keeps no navigation controller (and so no hidden bar): \(stacks.map { String(describing: type(of: $0)) })")
    }
}
