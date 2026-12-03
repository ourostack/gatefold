import Darwin
import QuartzCore
import UIKit

/// Measurement only (UI tests, never merged): what the shelf, left in the window under the reader's full-screen
/// cover, costs while reading. The reader's time is cut into 5 s spans, from 10 s after it appears, that take turns: the shelf as it is, then the
/// shelf's view hidden. Each span logs its frames, the late ones, the longest gap, the render server's CPU time
/// (this simulator's backboardd, the one that shares the app's parent) and the app's own CPU time.
@MainActor
final class ShelfProbe: NSObject {
    static var shared: ShelfProbe?

    static func start(window: UIWindow?) {
        guard LaunchOptions.isUITest, shared == nil, let window, let root = window.rootViewController,
              root.presentedViewController != nil else { return }
        let probe = ShelfProbe(window: window, root: root)
        shared = probe
        probe.begin()
    }

    static func stop() {
        shared?.end()
        shared = nil
    }

    private weak var window: UIWindow?
    private weak var root: UIViewController?
    private var link: CADisplayLink?
    private var hidden = false
    private var spanStart: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var frames = 0
    private var late = 0
    private var longest: CFTimeInterval = 0
    private var serverStart: UInt64 = 0
    private var appStart: UInt64 = 0
    private var span = 0
    private static let length: CFTimeInterval = 5
    /// The open's own work is over by then: spans start this long after the reader appears.
    private static let settle: CFTimeInterval = 10
    private var opened: CFTimeInterval = 0

    private init(window: UIWindow, root: UIViewController) {
        self.window = window
        self.root = root
    }

    private func begin() {
        logLayers()
        opened = CACurrentMediaTime()
        startSpan()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func end() {
        link?.invalidate()
        link = nil
        if frames > 0 { logSpan(ended: "the reader closed") }
        root?.view.isHidden = false
    }

    private func startSpan() {
        root?.view.isHidden = hidden
        spanStart = CACurrentMediaTime()
        last = 0
        frames = 0
        late = 0
        longest = 0
        serverStart = Self.cpuTicks(pid: Self.renderServer())
        appStart = Self.cpuTicks(pid: getpid())
    }

    @objc private func tick(_ link: CADisplayLink) {
        if link.timestamp - opened < Self.settle { startSpan(); return }
        if last > 0 {
            let gap = link.timestamp - last
            if gap > link.duration * 1.5 { late += 1 }
            longest = max(longest, gap)
        }
        last = link.timestamp
        frames += 1
        guard link.timestamp - spanStart >= Self.length else { return }
        logSpan(ended: "")
        span += 1
        hidden.toggle()
        startSpan()
    }

    private func logSpan(ended: String) {
        let seconds = CACurrentMediaTime() - spanStart
        let server = Self.ms(Self.cpuTicks(pid: Self.renderServer()) &- serverStart)
        let app = Self.ms(Self.cpuTicks(pid: getpid()) &- appStart)
        let perFrame = frames > 0 ? server * 1000 / Double(frames) : 0
        let line = String(format: "shelf probe: span %d, shelf %@, %.1f s, frames %d, late %d, longest %.0f ms, render server cpu %.0f ms (%.0f us a frame), app cpu %.0f ms%@",
                          span, hidden ? "hidden" : "shown", seconds, frames, late, longest * 1000, server, perFrame, app,
                          ended.isEmpty ? "" : ", \(ended)")
        readerLog.notice("\(line, privacy: .public)")
    }

    /// How many shadowed layers without a path are the shelf's (under the root's view) and the reader's.
    private func logLayers() {
        func count(_ layer: CALayer) -> (all: Int, shadowed: Int) {
            guard !layer.isHidden, layer.opacity > 0.01 else { return (0, 0) }
            var all = 1
            var shadowed = layer.shadowOpacity > 0 && layer.shadowRadius > 0 && layer.shadowPath == nil ? 1 : 0
            for sub in layer.sublayers ?? [] {
                let c = count(sub)
                all += c.all
                shadowed += c.shadowed
            }
            return (all, shadowed)
        }
        let shelf = root.map { count($0.view.layer) } ?? (all: 0, shadowed: 0)
        let whole = window.map { count($0.layer) } ?? (all: 0, shadowed: 0)
        let server = Self.renderServer()
        readerLog.notice("shelf probe: the shelf's view has \(shelf.all, privacy: .public) visible layers, \(shelf.shadowed, privacy: .public) shadowed without a path; the window \(whole.all, privacy: .public) and \(whole.shadowed, privacy: .public); render server pid \(server, privacy: .public)")
    }

    // MARK: CPU time

    private typealias PidRusage = @convention(c) (Int32, Int32, UnsafeMutableRawPointer?) -> Int32
    private static let pidRusage: PidRusage? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "proc_pid_rusage") else { return nil }
        return unsafeBitCast(symbol, to: PidRusage.self)
    }()

    /// User and system CPU time of `pid`, in Mach ticks; 0 when it can't be read.
    private static func cpuTicks(pid: Int32) -> UInt64 {
        guard pid > 0, let pidRusage else { return 0 }
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pidRusage(pid, RUSAGE_INFO_V2, UnsafeMutableRawPointer($0)) }
        return result == 0 ? info.ri_user_time + info.ri_system_time : 0
    }

    private static let timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return t
    }()

    private static func ms(_ ticks: UInt64) -> Double {
        Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1_000_000
    }

    /// This simulator's backboardd: the process of that name with the app's parent (the device's launchd_sim).
    private static var cachedServer: Int32 = 0
    private static func renderServer() -> Int32 {
        if cachedServer > 0 { return cachedServer }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return 0 }
        let count = size / MemoryLayout<kinfo_proc>.stride + 16
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        size = count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 3, &procs, &size, nil, 0) == 0 else { return 0 }
        let parent = getppid()
        for var p in procs.prefix(size / MemoryLayout<kinfo_proc>.stride) where p.kp_eproc.e_ppid == parent {
            let name = withUnsafePointer(to: &p.kp_proc.p_comm) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) { String(cString: $0) }
            }
            if name == "backboardd" {
                cachedServer = p.kp_proc.p_pid
                return cachedServer
            }
        }
        return 0
    }
}
