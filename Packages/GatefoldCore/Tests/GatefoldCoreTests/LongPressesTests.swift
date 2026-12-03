import Foundation
import Testing
@testable import GatefoldCore

/// Long presses are counted for counts-only telemetry: a press the glass held a long press's time without dragging,
/// on words, and whether the page then held a selection. On CI a first long press sometimes selected nothing and was
/// taken for a tap (main run 47035371719); these counts say how often a reader's press is dropped.
struct LongPressesTests {
    @Test func aTouchIsAPressOnlyIfHeldLongEnoughWithoutDragging() {
        #expect(LongPresses.isPress(heldFor: TurnZoneCatch.longPress, dragged: false))
        #expect(LongPresses.isPress(heldFor: 1.2, dragged: false))
        #expect(!LongPresses.isPress(heldFor: TurnZoneCatch.longPress - 0.01, dragged: false))
        #expect(!LongPresses.isPress(heldFor: 1.2, dragged: true))
    }

    @Test func pressesOnWordsCountTheirDropsAndTheFirstSinceLaunchApart() {
        var presses = LongPresses()
        presses.add(.dropped, firstSinceLaunch: true)
        presses.add(.selected, firstSinceLaunch: false)
        presses.add(.selected, firstSinceLaunch: false)
        presses.add(.dropped, firstSinceLaunch: false)
        presses.add(.offWords, firstSinceLaunch: false)
        let counts = presses.take()
        #expect(counts.total == 4)
        #expect(counts.dropped == 2)
        #expect(counts.firstTotal == 1)
        #expect(counts.firstDropped == 1)
        #expect(counts.offWords == 1)
        #expect(!counts.isEmpty)
    }

    @Test func aPressOffTheWordsIsNoPressOnWords() {
        var presses = LongPresses()
        presses.add(.offWords, firstSinceLaunch: true)
        let counts = presses.take()
        #expect(counts.total == 0)
        #expect(counts.firstTotal == 0)
        #expect(counts.offWords == 1)
        #expect(!counts.isEmpty, "a press off the words is still sent")
    }

    @Test func takeHandsBackWhatIsCountedAndStartsAfresh() {
        var presses = LongPresses()
        #expect(presses.take().isEmpty)
        presses.add(.selected, firstSinceLaunch: false)
        #expect(presses.take().total == 1)
        #expect(presses.take().isEmpty)
    }
}
