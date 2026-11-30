import UIKit

/// The keys that turn the reader's pages, answered by the reader's host whoever inside the reader holds first
/// responder. Readium passed on only a key the page's web view heard itself, and after a turn the page heard none
/// (gatefold probe run 46346664772: 0 of 5 keys turned from the open, 0 of 3 after a tap turn, 1 of 3 after a long
/// press). They give way while he types, and take nothing else: Tab, Escape, shift-arrows and VoiceOver's keys stay
/// with whoever had them.
enum ReaderKeys {
    struct Turn {
        let input: String
        let modifiers: UIKeyModifierFlags
        let forward: Bool
    }

    static let turns: [Turn] = [
        Turn(input: UIKeyCommand.inputRightArrow, modifiers: [], forward: true),
        Turn(input: UIKeyCommand.inputLeftArrow, modifiers: [], forward: false),
        Turn(input: " ", modifiers: [], forward: true),
        Turn(input: " ", modifiers: .shift, forward: false),
    ]

    /// Whether this first responder takes typed text, so arrows and space are its own: a search field, a note.
    static func isTyping(_ responder: UIResponder?) -> Bool {
        switch responder {
        case let field as UITextField: field.isEnabled
        case let text as UITextView: text.isEditable
        default: false
        }
    }

    /// The text input he is typing in, if it holds first responder: a search field or a note, wherever it is.
    @MainActor static var typingResponder: UIResponder? {
        TypingWatch.shared.editing.flatMap { $0.isFirstResponder ? $0 : nil }
    }

    /// The window's first responder, found by sending an action down the responder chain; nil when nothing holds
    /// it. A responder that turns the action down (WebKit's page does) is found as the nearest one above it.
    @MainActor static func firstResponder() -> UIResponder? {
        FirstResponderFinder.found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.gatefoldNoteFirstResponder(_:)), to: nil, from: nil, for: nil)
        return FirstResponderFinder.found
    }

    /// The host's key commands with this first responder: none while he types, else the turns, ahead of WebKit's
    /// own handling of the page.
    static func commands(firstResponder: UIResponder?, forward: Selector, back: Selector) -> [UIKeyCommand] {
        guard !isTyping(firstResponder) else { return [] }
        return turns.map { turn in
            let command = UIKeyCommand(input: turn.input, modifierFlags: turn.modifiers, action: turn.forward ? forward : back)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }
}

/// Which text field or text view last began editing, from UIKit's own notices (SwiftUI's search fields and text
/// editors are these underneath).
@MainActor private final class TypingWatch {
    static let shared = TypingWatch()
    weak var editing: UIResponder?
    private var tokens: [NSObjectProtocol] = []

    private init() {
        let center = NotificationCenter.default
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let responder = note.object as? UIResponder
                MainActor.assumeIsolated { TypingWatch.shared.editing = responder }
            })
        }
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let responder = note.object as? UIResponder
                MainActor.assumeIsolated { if TypingWatch.shared.editing === responder { TypingWatch.shared.editing = nil } }
            })
        }
    }

    /// Starts watching; the reader calls it as it comes up, before he can type.
    static func start() { _ = shared }
}

extension ReaderKeys {
    @MainActor static func watchTyping() { TypingWatch.start() }
}

@MainActor private enum FirstResponderFinder {
    static weak var found: UIResponder?
}

extension UIResponder {
    /// Sent to nil, it reaches the first responder, which notes itself (`ReaderKeys.firstResponder()`).
    @MainActor @objc func gatefoldNoteFirstResponder(_ sender: Any?) {
        FirstResponderFinder.found = self
    }
}
