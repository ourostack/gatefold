import UIKit
import WebKit

/// A long press WebKit dropped, or selected with no menu, recovered by the reader (`PressRecovery`): the word under it
/// is selected on the page (`ReaderJS.selectWord`) and its menu offered at the word: Highlight and Note, as WebKit's
/// menu offers them (`ReaderHostController.highlightEditingActions`), then Copy and Look Up, on exactly that word.
///
/// It never touches first responder: WebKit's take of it in the middle of a press is what dropped the press (probe runs
/// 47065485518 and 47082982285). Its menu comes at the lift, not during the press; WebKit draws the selection's
/// handles, and dragging them is untested.
///
/// It gives way to WebKit: once the page's selection is anything other than its word (WebKit's own selection come
/// late, or a tap that cleared it), or WebKit's press begins again, its menu goes and the page's selection is left as
/// it is.
@MainActor final class RecoveredPress: NSObject, @MainActor UIEditMenuInteractionDelegate {
    /// The page's word to the reader that its selection is no longer the recovered word.
    nonisolated static let goneMessage = "gatefoldRecoveredGone"
    /// How long after the word is selected the press's own click is kept off it (`ReaderJS.selectWord`).
    nonisolated static let ownClickWindow: TimeInterval = 0.5
    /// How near the press's point, in points each way, a mousedown must be to be its own click.
    nonisolated static let ownClickRadius: CGFloat = 20

    private struct Word {
        let text: String
        /// Where the word stands, in the host's coordinates.
        let rect: CGRect
        weak var web: WKWebView?
    }

    private weak var host: UIViewController?
    private let highlight: () -> Void
    private let note: () -> Void
    private var menu: UIEditMenuInteraction?
    private var word: Word?
    /// Whether the shown menu's word was acted on or given way, so its going leaves the page's selection alone.
    private var settled = false

    init(host: UIViewController, highlight: @escaping () -> Void, note: @escaping () -> Void) {
        self.host = host
        self.highlight = highlight
        self.note = note
    }

    /// Whether a recovered word's menu is up.
    var isShown: Bool { word != nil }
    /// Called as its menu is about to show (`editMenuInteraction(_:willPresentMenuFor:animator:)`).
    var presented: () -> Void = {}

    /// Selects the word at `point` (in `web`'s own coordinates) and offers its menu. The word, or nil when the point
    /// holds none. With `clearsOnDismiss`, the menu going with nothing chosen takes the selection with it; without, the
    /// selection is left, as it was WebKit's before the reader offered its menu. With `clickToCome` (a press WebKit
    /// dropped), the press's own click, which WebKit sends just after, is kept off the word (`ReaderJS.selectWord`).
    func recover(at point: CGPoint, in web: WKWebView, clearsOnDismiss: Bool, clickToCome: Bool) async -> String? {
        guard let host, let hostView = host.viewIfLoaded else { return nil }
        listen(to: web)
        guard let json = try? await web.evaluateJavaScript(ReaderJS.selectWord(x: point.x, y: point.y, clickToCome: clickToCome)) as? String,
              let found = try? JSONDecoder().decode(Found.self, from: Data(json.utf8)), found.r.count == 4,
              !found.w.isEmpty else { return nil }
        let rect = web.convert(CGRect(x: found.r[0], y: found.r[1], width: found.r[2], height: found.r[3]), to: hostView)
        if word != nil { menu?.dismissMenu() }
        word = Word(text: found.w, rect: rect, web: web)
        settled = !clearsOnDismiss
        let menu = menu ?? {
            let made = UIEditMenuInteraction(delegate: self)
            hostView.addInteraction(made)
            self.menu = made
            return made
        }()
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: rect.midX, y: rect.minY)))
        return found.w
    }

    /// WebKit's selection came, or its press began, or the page turned: the menu goes and the page's selection is
    /// left as it is.
    func giveWay() {
        guard word != nil else { return }
        settled = true
        word = nil
        menu?.dismissMenu()
    }

    private struct Found: Decodable {
        let w: String
        let r: [Double]
    }

    // MARK: The page's word

    /// Lets `web`'s page say its selection is no longer the word. Readium takes every handler off a web view it hands
    /// to the next chapter (`prepareForReuse`), so it is added at each recovery; a name added twice throws, so the old
    /// one goes first (taking off a name that isn't there does nothing).
    private func listen(to web: WKWebView) {
        let controller = web.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Self.goneMessage, contentWorld: .page)
        controller.add(WeakHandler(self), contentWorld: .page, name: Self.goneMessage)
    }

    private final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: RecoveredPress?
        init(_ target: RecoveredPress) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let target, let web = message.webView, target.word?.web === web else { return }
                readerLog.notice("long press: the recovered word's selection gave way to the page's")
                target.giveWay()
            }
        }
    }

    // MARK: The menu

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let word else { return nil }
        return UIMenu(children: [
            UIAction(title: "Highlight") { [weak self] _ in self?.act { $0.highlight() } },
            UIAction(title: "Note") { [weak self] _ in self?.act { $0.note() } },
            UIAction(title: "Copy") { [weak self] _ in
                self?.act(clearing: true) { _ in UIPasteboard.general.string = word.text }
            },
            UIAction(title: "Look Up") { [weak self] _ in
                self?.act(clearing: true) { $0.lookUp(word) }
            },
        ])
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        word?.rect ?? .null
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willPresentMenuFor configuration: UIEditMenuConfiguration,
                             animator: any UIEditMenuInteractionAnimating) {
        presented()
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration,
                             animator: any UIEditMenuInteractionAnimating) {
        animator.addCompletion { [weak self] in
            MainActor.assumeIsolated {
                // Dismissed with nothing chosen (a tap elsewhere): the word's selection goes with its menu.
                guard let self, !self.settled, let web = self.word?.web else { self?.word = nil; return }
                self.word = nil
                web.evaluateJavaScript(ReaderJS.clearRecovered)
            }
        }
    }

    /// Acts on the word: Highlight and Note clear the selection themselves (`gatefoldHighlight`, `gatefoldNote`); Copy
    /// and Look Up clear it here.
    private func act(clearing: Bool = false, _ action: (RecoveredPress) -> Void) {
        let web = word?.web
        settled = true
        action(self)
        if clearing { web?.evaluateJavaScript(ReaderJS.clearRecovered) }
    }

    private func lookUp(_ word: Word) {
        guard let host, let hostView = host.viewIfLoaded else { return }
        let reference = UIReferenceLibraryViewController(term: word.text)
        reference.modalPresentationStyle = .popover
        reference.popoverPresentationController?.sourceView = hostView
        reference.popoverPresentationController?.sourceRect = word.rect
        host.present(reference, animated: true)
    }
}
