import Testing
@testable import Gatefold

/// gatefold#832: how many counters count pages behind the open page. On a quiet simulator, 8 opens each: with 6, main
/// was held 100 ms or more after the page was ready in 2 opens (3 holds each, the worst 349 and 938 ms), the count
/// taking 4.5 to 5.7 s; with 3, never, the count taking 6.7 to 7.3 s, inside the 10 s the numbers may take to fill in.
@MainActor struct PageCountersTests {
    @Test func threeCountersCountBehindThePage() {
        #expect(ReaderHostController.counters == 3)
    }
}
