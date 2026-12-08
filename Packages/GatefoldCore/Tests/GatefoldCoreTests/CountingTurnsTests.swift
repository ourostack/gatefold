import Testing
@testable import GatefoldCore

/// A book's page count lays its chapters out in several web views behind the page. Three books warm behind
/// the shelf counted at once on CI's iPad (13, 17 and 32 chapters, 168 to 219 s each, overlapping), and
/// the app stopped answering a UI query until it timed out (gatefold#113, job 129506115262). One at a time,
/// they still held the shelf's frames for up to 1.4 s while he flicked it on a fresh launch (probe run
/// 47941870937), so a book behind the shelf counts nothing until he opens it.
@MainActor
private final class Book {
    let name: String
    var started = 0
    init(_ name: String) { self.name = name }
}

@MainActor
private func ask(_ turns: CountingTurns, _ book: Book, opened: Bool = false) {
    turns.ask(book, opened: opened, start: { book.started += 1 })
}

@MainActor
struct CountingTurnsTests {
    @Test func booksBehindTheShelfCountNothingUntilHeOpensOne() {
        let turns = CountingTurns()
        let a = Book("a"), b = Book("b"), c = Book("c")
        ask(turns, a); ask(turns, b); ask(turns, c)
        #expect([a.started, b.started, c.started] == [0, 0, 0])
        #expect(turns.counting == nil)
        // He opens the second: it counts, and the others still wait behind the shelf, after it too.
        turns.opened(b)
        #expect([a.started, b.started, c.started] == [0, 1, 0])
        #expect(turns.holds(a) && turns.holds(b))
        turns.done(b)
        #expect([a.started, c.started] == [0, 0])
        #expect(turns.counting == nil)
        #expect(!turns.holds(b))
    }

    @Test func aBookOpenedOnScreenCountsAtOnce() {
        let turns = CountingTurns()
        let warm = Book("warm"), opened = Book("opened")
        ask(turns, warm)
        ask(turns, opened, opened: true)
        #expect(opened.started == 1)
        #expect(warm.started == 0)
        #expect(turns.counting == ObjectIdentifier(opened))
    }

    @Test func askingAgainWhileCountingStartsAgainAtOnce() {
        // A reflow or a run of turns stops a count and starts it again: the book keeps its turn.
        let turns = CountingTurns()
        let a = Book("a"), b = Book("b")
        ask(turns, a, opened: true); ask(turns, b, opened: true)
        ask(turns, a, opened: true)
        #expect(a.started == 2)
        #expect(b.started == 0)
    }

    @Test func aBookThatGoesWhileWaitingIsNeverStarted() {
        let turns = CountingTurns()
        let a = Book("a"), b = Book("b"), c = Book("c")
        ask(turns, a, opened: true); ask(turns, b, opened: true); ask(turns, c, opened: true)
        turns.done(b)
        turns.done(a)
        #expect(b.started == 0)
        #expect(c.started == 1)
        // Nor started by an open once it has gone.
        turns.opened(b)
        #expect(b.started == 0)
    }

    @Test func aWaitingBooksSecondAskReplacesItsFirst() {
        let turns = CountingTurns()
        let a = Book("a"), b = Book("b")
        ask(turns, a, opened: true); ask(turns, b); ask(turns, b, opened: true)
        turns.done(a)
        #expect(b.started == 1)
    }

    @Test func twoOpenedBooksNeverStopEachOther() {
        let turns = CountingTurns()
        let a = Book("a"), b = Book("b")
        ask(turns, a, opened: true)
        ask(turns, b, opened: true)
        #expect(b.started == 0)
        turns.done(a)
        #expect(b.started == 1)
    }

    @Test func aBookTappedWhileAnotherCountsGoesNext() {
        let turns = CountingTurns()
        let reading = Book("reading"), warm = Book("warm")
        ask(turns, reading, opened: true)
        ask(turns, warm)
        turns.opened(warm)
        #expect(warm.started == 0)
        turns.done(reading)
        #expect(warm.started == 1)
    }
}
