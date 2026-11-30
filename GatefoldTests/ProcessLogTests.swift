import Foundation
import os
import Testing
@testable import Gatefold

/// The hang guards' starvation note reads WebKit's lines from this process's own log: a line the app logs is
/// there to read back.
@Suite struct ProcessLogTests {
    @Test func aLineThisProcessLogsCanBeReadBack() async throws {
        let began = Date()
        let mark = "process log read-back \(UUID().uuidString)"
        Logger(subsystem: "bot.ouro.gatefold", category: "tests").notice("\(mark, privacy: .public)")
        var found = false
        let read = HangGuard(.seconds(10))
        while !found, !read.hasPassed {
            found = ProcessLog.messages(since: began).contains(mark)
            if !found { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(found, "the line this test logged is in the process's log")
    }
}
