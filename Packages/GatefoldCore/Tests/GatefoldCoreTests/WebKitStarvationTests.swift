import Testing
@testable import GatefoldCore

/// Log lines as WebKit writes them in the app's own process (copied from main's unit job in run 46300269134, where a
/// starved runner left NavigatorReleaseTests waiting until the step budget killed it).
struct WebKitStarvationTests {
    let slowLaunch = "[Process] WebContent process (0x1150d0680) took 18.965596 seconds to launch"
    let quickLaunch = "[Process] WebContent process (0x1150d2340) took 1.586563 seconds to launch"
    let gpuKilled = "[Process] 0x115124200 - GPUProcessProxy::gpuProcessExited: reason=Unresponsive"
    let gpuKilledAsSeenByAPage = "[Process] 0x1150d00c0 - [PID=7096] WebProcessProxy::gpuProcessExited: reason=Unresponsive"
    let gpuIdle = "[Process] 0x115124200 - GPUProcessProxy::gpuProcessExited: reason=IdleExit"

    @Test func aHealthyLogShowsNoStarvation() {
        #expect(WebKitStarvation.signs(in: [quickLaunch, gpuIdle, "[reader] host size 820x1180"]).isEmpty)
        #expect(WebKitStarvation.note(in: [quickLaunch, gpuIdle]) == "")
    }

    /// Over 10 s to launch a web content process is starvation; the slowest one is named.
    @Test func aSlowWebContentLaunchIsStarvation() {
        let twelve = "[Process] WebContent process (0x1) took 12.400000 seconds to launch"
        #expect(WebKitStarvation.signs(in: [quickLaunch, twelve, slowLaunch]) == ["a WebContent process took 19.0 s to launch"])
        #expect(WebKitStarvation.signs(in: ["[Process] WebContent process (0x1) took 10.000000 seconds to launch"]).isEmpty)
    }

    /// The GPU process killed as unresponsive is starvation, counted once per kill, not once per page that saw it.
    @Test func theGPUProcessKilledAsUnresponsiveIsStarvation() {
        let signs = WebKitStarvation.signs(in: [gpuKilled, gpuKilledAsSeenByAPage, gpuKilledAsSeenByAPage, gpuKilled])
        #expect(signs == ["the GPU process was killed as unresponsive 2 times"])
        #expect(WebKitStarvation.signs(in: [gpuKilled]) == ["the GPU process was killed as unresponsive once"])
    }

    /// The note a failing test appends to its message: CI matches "starved" to call it the machine's fault.
    @Test func theNoteSaysStarvedAndWhy() {
        #expect(WebKitStarvation.note(in: [slowLaunch, gpuKilled])
            == " (starved: a WebContent process took 19.0 s to launch; the GPU process was killed as unresponsive once)")
    }
}
