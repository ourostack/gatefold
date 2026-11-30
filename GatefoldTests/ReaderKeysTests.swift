import Testing
import UIKit
import WebKit
@testable import Gatefold

/// The keys that turn the reader's pages are the reader's own: →, ← and space (shift-space back), answered by the host
/// whoever inside the reader holds first responder. On main's Readium pin only a key the page's web view heard turned
/// anything, and after a turn none did (gatefold probe run 46346664772: 0 of 5 keys from the open, 0 of 3 after a tap
/// turn, 1 of 3 after a long press). They give way to typing, and take nothing else: Tab, Escape, shift-arrows (a
/// selection's) and VoiceOver's keys stay with whoever had them.
@MainActor
struct ReaderKeysTests {
    @Test func arrowsAndSpaceTurnAndNothingElse() {
        let keys = ReaderKeys.turns.map { "\($0.input)|\($0.modifiers.rawValue)|\($0.forward)" }
        #expect(keys == [
            "\(UIKeyCommand.inputRightArrow)|0|true",
            "\(UIKeyCommand.inputLeftArrow)|0|false",
            " |0|true",
            " |\(UIKeyModifierFlags.shift.rawValue)|false",
        ])
    }

    @Test func aSelectionsKeysAndTabAreLeftAlone() {
        let taken = Set(ReaderKeys.turns.map { "\($0.input)|\($0.modifiers.rawValue)" })
        for input in [UIKeyCommand.inputRightArrow, UIKeyCommand.inputLeftArrow, UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow] {
            #expect(!taken.contains("\(input)|\(UIKeyModifierFlags.shift.rawValue)"), "shift-arrow extends a selection")
        }
        let tab = taken.contains { $0.hasPrefix("\t|") }
        let escape = taken.contains { $0.hasPrefix("\(UIKeyCommand.inputEscape)|") }
        #expect(!tab, "Tab moves Full Keyboard Access's focus")
        #expect(!escape, "Escape clears a selection")
        // VoiceOver's keys hold control and option.
        let voiceOvers = ReaderKeys.turns.contains { !$0.modifiers.isDisjoint(with: [.control, .alternate, .command]) }
        #expect(!voiceOvers)
    }

    @Test func thePageAndTheReaderTurn() {
        let page = WKWebView(frame: .zero)
        let commands = ReaderKeys.commands(firstResponder: page, forward: #selector(UIResponder.copy(_:)), back: #selector(UIResponder.paste(_:)))
        #expect(commands.count == ReaderKeys.turns.count)
        // Ahead of WebKit's own handling of the page, which on main's pin passed on only a key it heard itself.
        let first = commands.allSatisfy { $0.wantsPriorityOverSystemBehavior }
        #expect(first)
        #expect(ReaderKeys.commands(firstResponder: nil, forward: #selector(UIResponder.copy(_:)), back: #selector(UIResponder.paste(_:))).count == 4)
    }

    @Test func typingKeepsItsArrowsAndSpace() {
        let field = UITextField()
        let note = UITextView()
        note.isEditable = true
        for typing in [field as UIResponder, note] {
            #expect(ReaderKeys.isTyping(typing))
            #expect(ReaderKeys.commands(firstResponder: typing, forward: #selector(UIResponder.copy(_:)), back: #selector(UIResponder.paste(_:))).isEmpty)
        }
        let shown = UITextView()
        shown.isEditable = false
        #expect(!ReaderKeys.isTyping(shown), "a text view only shown takes no typing")
        #expect(!ReaderKeys.isTyping(WKWebView(frame: .zero)))
        #expect(!ReaderKeys.isTyping(nil))
    }
}
