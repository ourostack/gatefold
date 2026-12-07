import QuartzCore
import XCTest
@testable import Gatefold

/// The watch names what each hold of a second or more was doing (`MainThreadWatch`). Holds of 1.0 to 1.25 s were
/// logged with no sample: the 1 s sample waited for the 250 ms tick that read 1000 ms, that tick often read 999 ms, and
/// the hold was over before the next. In the hold census of four green main runs, 27 Contents holds went unexplained.
@MainActor
final class MainThreadWatchTests: XCTestCase {
    func testEveryHoldOfASecondOrMoreHasASampleOfMain() async throws {
        let lines = Lines()
        let watch = MainThreadWatch(note: { lines.append($0) })
        watch.watchMain()
        defer { watch.stop() }
        try await Task.sleep(for: .milliseconds(600))
        // Holds of about 1.1 s, each starting at another point of the watch's 250 ms tick.
        for i in 0..<16 {
            try await Task.sleep(for: .milliseconds(300 + (i * 61) % 250))
            let until = CACurrentMediaTime() + 1.1
            while CACurrentMediaTime() < until {}
        }
        try await Task.sleep(for: .milliseconds(600))

        // As the hold census reads reader.log: a hold's samples are the ones logged since the hold before it.
        let sampleHeader = try Regex(#"^main: sample \d+ at \d+ ms: (\d+) frames"#)
        let heldLine = try Regex(#"^main: held (\d+) ms"#)
        var holds: [(ms: Int, sampleFrames: [Int])] = []
        var sampleFrames: [Int] = []
        for line in lines.all {
            if let match = line.firstMatch(of: sampleHeader), let frames = match.output[1].substring.flatMap({ Int($0) }) {
                sampleFrames.append(frames)
            } else if let match = line.firstMatch(of: heldLine), let ms = match.output[1].substring.flatMap({ Int($0) }) {
                holds.append((ms, sampleFrames))
                sampleFrames = []
            }
        }
        let log = lines.all.joined(separator: "\n")
        XCTAssertGreaterThanOrEqual(holds.count, 3, "holds of a second or more were logged:\n\(log)")
        for hold in holds {
            XCTAssertTrue(hold.sampleFrames.contains { $0 > 0 },
                          "the \(hold.ms) ms hold was logged with a sample of main's stack (frames \(hold.sampleFrames)):\n\(log)")
        }
    }
}

/// The watch's lines, written on its queue and read on main.
private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}
