import Testing
@testable import GatefoldCore

/// The reader's last pictures and their main time, so a kept one can be counted as used (`PictureCost.markUsed`).
/// Matched by `ObjectIdentifier`, a freed picture's entry matched a new picture at the same address: a wait whose one
/// picture was kept logged "26 used, 39 judging" (verify run 47040124896, ipad-place-rest).
struct RecentPicturesTests {
    private final class Picture {}

    @Test func aKeptPictureIsFoundOnceByItself() {
        var recent = RecentPictures<Picture>(limit: 4)
        let a = Picture(), b = Picture()
        recent.add(a, mainMs: 10)
        recent.add(b, mainMs: 20)
        #expect(recent.take(b) == 20)
        #expect(recent.take(b) == nil, "taken once")
        #expect(recent.take(a) == 10)
    }

    @Test func aFreedPicturesEntryMatchesNothing() {
        var recent = RecentPictures<Picture>(limit: 4)
        weak var gone: Picture?
        do {
            let a = Picture()
            gone = a
            recent.add(a, mainMs: 10)
        }
        #expect(gone == nil, "the list holds its pictures weakly")
        #expect(recent.live == 0)
        #expect(recent.take(Picture()) == nil)
    }

    @Test func onlyTheLastFewAreKept() {
        var recent = RecentPictures<Picture>(limit: 2)
        let a = Picture(), b = Picture(), c = Picture()
        recent.add(a, mainMs: 1)
        recent.add(b, mainMs: 2)
        recent.add(c, mainMs: 3)
        #expect(recent.take(a) == nil)
        #expect(recent.take(c) == 3)
    }
}
