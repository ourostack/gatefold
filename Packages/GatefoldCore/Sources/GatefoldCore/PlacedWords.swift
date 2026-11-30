/// A landing's words that its settle put at the top of the left page with a column break (`SpreadSettler`, a
/// `.restore`): from then on the left page's first words begin with them, so a read of the first words that doesn't
/// was made of the page as it was before that move.
///
/// gatefold#562 (main run 44739070531, a starved iPad): the settle reported the Cloud's words placed on the left
/// page after its 2 moves, and 113 ms later the read of his first words found the left page as it was before the
/// break. Those words were kept as his place, and the reopen came back one spread early, though the screen had
/// shown the right spread all along. Counted in reads, never seconds.
@MainActor
public enum PlacedWords {
    /// How many reads one look may make before it gives up on the page showing the placed words.
    public static let reads = 8

    /// How much of the words is compared: enough to tell two pages apart, short enough that a read cut at a
    /// paragraph's end still compares.
    static let probeLength = 24

    /// Whether `firstWords` (the left page's first words, as read) begin with `placed`, whatever the whitespace.
    public static func begin(_ firstWords: String?, with placed: String) -> Bool {
        let f = normalized(firstWords ?? ""), p = normalized(placed)
        let n = min(probeLength, f.count, p.count)
        return n > 0 && f.prefix(n) == p.prefix(n)
    }

    /// Reads the left page's first words until they begin with `placed`, at most `reads` reads with a `beat`
    /// between them; stops early once `current` turns false. Returns the last words read, how many reads it took and
    /// whether they begin with `placed`.
    public static func read(_ read: () async -> String?, placed: String, beat: () async -> Void,
                            current: () -> Bool = { true },
                            reads: Int = PlacedWords.reads) async -> (words: String?, reads: Int, begun: Bool) {
        var words = await read()
        var made = 1
        while !begin(words, with: placed), made < reads, current() {
            await beat()
            guard current() else { break }
            words = await read()
            made += 1
        }
        return (words, made, begin(words, with: placed))
    }

    /// What a landing keeps as his place once its settle put the landing's words on top (`keep`).
    public enum Kept: Equatable, Sendable {
        /// The page showed the placed words after this many reads.
        case shown(reads: Int)
        /// The page stayed on other words; settled again, it showed the placed words after this many reads in all.
        case shownAfterSettlingAgain(reads: Int)
        /// The page stayed on other words through both looks: those words, as read, are his place.
        case onScreen(String, reads: Int)
        /// No words could be read: the landing's own words are his place.
        case landing(reads: Int)
        /// He moved, another jump came or the book closed: the landing keeps nothing.
        case overtaken
    }

    /// Reads the left page's first words (`read`) until they begin with `placed`. Reads of the page before the
    /// settle's move find them once it has laid out (gatefold#562). A page that shows other words through all its
    /// reads is really elsewhere: on a starved iPad it stayed on the spread before until he left, and the landing's
    /// own words, kept as his place, reopened a spread later than the page he left (gatefold#793). So it is settled
    /// again once (`settleAgain`, false when it couldn't run) and read again; if it still shows other words, those
    /// are his place, since the place must be the page he reads.
    public static func keep(_ read: () async -> String?, placed: String, beat: () async -> Void,
                            settleAgain: () async -> Bool, current: () -> Bool = { true },
                            reads: Int = PlacedWords.reads) async -> Kept {
        let first = await self.read(read, placed: placed, beat: beat, current: current, reads: reads)
        guard current() else { return .overtaken }
        if first.begun { return .shown(reads: first.reads) }
        let settled = await settleAgain()
        guard current() else { return .overtaken }
        // A settle that couldn't run left the page as it was: one look says what it shows.
        let again = await self.read(read, placed: placed, beat: beat, current: current, reads: settled ? reads : 1)
        guard current() else { return .overtaken }
        let made = first.reads + again.reads
        if again.begun { return .shownAfterSettlingAgain(reads: made) }
        guard let words = again.words, !normalized(words).isEmpty else { return .landing(reads: made) }
        return .onScreen(words, reads: made)
    }

    static func normalized(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
