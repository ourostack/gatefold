/// The page count behind an open book, for counts-only telemetry (gatefold#832): how long it took in all and per
/// chapter, and the book's chapters, each in wide steps, so a device's cores show against the bench's. On a quiet
/// simulator 3 counters counted 16 chapters in 6.7 to 7.3 s (8 runs): about 430 ms a chapter. Nothing about the book.
public enum PageCountTime {
    /// The whole count: under 5 s, 5-10, 10-20, 20-40, 40-80 or 80 s and over.
    public enum Bucket: String, CaseIterable, Sendable {
        case lt5 = "lt5s", to10 = "5_10s", to20 = "10_20s", to40 = "20_40s", to80 = "40_80s", over80 = "ge80s"
    }

    /// A chapter's share: under 250 ms, 250-500, 500-1000, 1000-2000 or 2000 ms and over.
    public enum PerChapter: String, CaseIterable, Sendable {
        case lt250 = "lt250ms", to500 = "250_500ms", to1000 = "500_1000ms", to2000 = "1000_2000ms", over2000 = "ge2000ms"
    }

    /// The book's chapters: under 10, 10-20, 20-40, 40-80 or 80 and over.
    public enum Chapters: String, CaseIterable, Sendable {
        case lt10 = "lt10", to20 = "10_20", to40 = "20_40", to80 = "40_80", over80 = "ge80"
    }

    public static func bucket(ms: Int) -> Bucket {
        switch ms {
        case ..<5_000: .lt5
        case ..<10_000: .to10
        case ..<20_000: .to20
        case ..<40_000: .to40
        case ..<80_000: .to80
        default: .over80
        }
    }

    /// The count's time over its chapters; nil for a count of none.
    public static func perChapter(ms: Int, chapters: Int) -> PerChapter? {
        guard chapters > 0 else { return nil }
        switch ms / chapters {
        case ..<250: return .lt250
        case ..<500: return .to500
        case ..<1_000: return .to1000
        case ..<2_000: return .to2000
        default: return .over2000
        }
    }

    public static func chapters(_ n: Int) -> Chapters {
        switch n {
        case ..<10: .lt10
        case ..<20: .to20
        case ..<40: .to40
        case ..<80: .to80
        default: .over80
        }
    }
}
