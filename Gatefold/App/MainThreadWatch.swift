#if DEBUG
import Darwin
import Foundation
import QuartzCore
import GatefoldCore

/// Tests only: logs each time the main thread goes a second or more without running a queued block,
/// and what it was running, so a UI query that times out (gatefold#28) can be laid against what the
/// app was doing. A query waits on the app's main thread.
///
/// A timer on its own queue sends the main queue a ping every 250 ms, one at a time. When a ping comes
/// back a second or more late, the hold is logged with its length; while one is still out it is logged
/// as still held at 1 s and every 5 s after, so a hold the app doesn't outlive (a test relaunching it)
/// still shows. Pings go out on the 250 ms tick, so lengths read up to 250 ms short.
///
/// While a ping is out, main's stack is sampled at the first tick 700 ms or more after it went (about 750 ms), and
/// every 2 s after 1 s (up to 6 a hold), and logged as `main: sample` lines, so a hold names its work. The first
/// sample is kept back until the hold reaches 1 s, and dropped if it doesn't, so only logged holds log samples. It
/// used to wait for the tick that read 1 s, which often read 999 ms: a hold that ended before the next tick, 1.0 to
/// 1.25 s, was logged with no sample. A tick of the watch's own timer that comes a second or more late is logged too:
/// then the whole process wasn't run (a loaded machine), not just main.
/// Debug builds only (UI tests run the Debug configuration, `project.yml`), and only in a UI-test launch.
final class MainThreadWatch: @unchecked Sendable {
    // Everything below is touched only on `queue`, after `startIfUITest` hands it over.
    private let queue = DispatchQueue(label: "bot.ouro.gatefold.main-watch", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var outstanding: DispatchTime?
    /// Main's CPU time when the outstanding ping was sent, so a hold says how much of it main spent working.
    private var outstandingCPU: Double?
    private var nextStillHeldMark = MainThreadWatch.logAtMs
    private var nextSampleMark = MainThreadWatch.firstSampleMs
    private var samplesThisHold = 0
    /// The hold's first sample, in `frames`, until the hold reaches `logAtMs`.
    private var firstSample: Sample?
    private var samples = 0
    private var lastTick: DispatchTime?
    private var lastGapWasLate = false
    private var mainThread: thread_act_t = 0
    private var stackLow: UInt = 0
    private var stackHigh: UInt = 0
    /// Filled while main is suspended, so nothing there allocates (main may hold malloc's lock).
    private let frames = UnsafeMutablePointer<UInt>.allocate(capacity: MainThreadWatch.maxFrames)
    /// Main's registers as `thread_get_state` writes them (`arm_thread_state64_t`: x0–x28, fp, lr, sp, pc,
    /// cpsr, pad), read at fixed offsets: nothing in the suspend window asks the runtime for a C struct's
    /// metadata, which a Debug build's first request would register under a lock main may hold.
    private let registers: UnsafeMutableRawPointer = {
        let raw = UnsafeMutableRawPointer.allocate(byteCount: MainThreadWatch.stateBytes, alignment: 16)
        raw.bindMemory(to: natural_t.self, capacity: Int(MainThreadWatch.stateCount))
        return raw
    }()

    /// Where the watch's lines go: reader.log in the app, a test's own list in a unit test.
    private let note: @Sendable (String) -> Void

    private static let shared = MainThreadWatch()
    private static let logAtMs = 1_000
    /// Below the tick at about 750 ms by more than its jitter, so that tick takes the first sample: a hold that
    /// reaches `logAtMs` is always still on then, and the tick at about 1 s may read 999 ms.
    private static let firstSampleMs = 700
    private static let maxFrames = 64
    private static let framesPerLine = 3
    private static let stateBytes = 272
    private static let stateCount = mach_msg_type_number_t(272 / 4)

    init(note: @escaping @Sendable (String) -> Void = { readerLog.notice("\($0, privacy: .public)") }) {
        self.note = note
    }

    deinit {
        frames.deallocate()
        registers.deallocate()
        profileFrames?.deallocate()
        profileSample?.deallocate()
    }

    /// Starts the watch in a UI-test launch; does nothing otherwise.
    @MainActor
    static func startIfUITest() {
        guard LaunchOptions.isUITest else { return }
        shared.watchMain()
    }

    /// Starts watching main, from main: the thread it samples is the one this is called on.
    @MainActor
    func watchMain() {
        let main = mach_thread_self()
        let thread = pthread_self()
        let top = UInt(bitPattern: pthread_get_stackaddr_np(thread))
        let size = UInt(pthread_get_stacksize_np(thread))
        queue.async { [self] in
            mainThread = main
            stackHigh = top
            stackLow = top - size
            start()
        }
    }

    /// Unit tests: stops the watch's timer, so the watch can go once the test is done with it.
    func stop() {
        queue.sync { timer?.cancel(); timer = nil }
    }

    private func start() {
        guard timer == nil else { return }
        #if arch(arm64)
        // The offsets `sampleMain` reads at, checked here, outside any suspend, against the SDK's layout.
        typealias State = arm_thread_state64_t
        if MemoryLayout<State>.size != Self.stateBytes || MemoryLayout<State>.offset(of: \State.__fp) != 232
            || MemoryLayout<State>.offset(of: \State.__lr) != 240 || MemoryLayout<State>.offset(of: \State.__sp) != 248
            || MemoryLayout<State>.offset(of: \State.__pc) != 256 {
            readerLog.error("main: the register layout isn't the one sampled; stack samples are off")
            mainThread = 0
        }
        #endif
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(20))
        timer.setEventHandler { [unowned self] in tick() }
        self.timer = timer
        timer.resume()
        note("main: watch started")
    }

    private func tick() {
        let now = DispatchTime.now()
        lastGapWasLate = false
        if let last = lastTick {
            let gap = Self.ms(from: last, to: now)
            if gap >= Self.logAtMs {
                lastGapWasLate = true
                note("main: watch tick late \(gap) ms (the process wasn't run)")
            }
        }
        lastTick = now
        let late = lastGapWasLate
        if let sent = outstanding {
            let waited = Self.ms(from: sent, to: now)
            if waited >= Self.logAtMs { logFirstSample() }
            if waited >= nextStillHeldMark {
                note("main: still held after \(waited) ms")
                nextStillHeldMark = waited + 5_000
            }
            // Not on a late tick: the process itself wasn't being run, and main's stack says nothing then.
            if waited >= nextSampleMark, samplesThisHold < 6, !late {
                samplesThisHold += 1
                let sample = takeSample(after: waited)
                if waited < Self.logAtMs { firstSample = sample } else { log(sample) }
                nextSampleMark = max(waited, Self.logAtMs) + 2_000
            }
            return
        }
        outstanding = now
        outstandingCPU = mainThread == 0 ? nil : CPUClock.threadMs(mainThread)
        nextStillHeldMark = Self.logAtMs
        nextSampleMark = Self.firstSampleMs
        samplesThisHold = 0
        firstSample = nil
        DispatchQueue.main.async { [self] in
            let answered = DispatchTime.now()
            queue.async { self.answered(sent: now, at: answered) }
        }
    }

    private func answered(sent: DispatchTime, at answered: DispatchTime) {
        outstanding = nil
        let held = Self.ms(from: sent, to: answered)
        if held >= Self.logAtMs {
            logFirstSample()
            let used = outstandingCPU.flatMap { start in CPUClock.threadMs(mainThread).map { Int(($0 - start).rounded()) } }
            note("main: held \(held) ms (main CPU \(used.map(String.init) ?? "?") ms, \(CPUClock.machine))")
        }
        firstSample = nil
    }

    private struct Sample {
        let waited: Int
        let frames: Int
        let suspendedUs: UInt64
        let resumed: Bool
    }

    /// Main's stack now, in `frames`, for `log`.
    private func takeSample(after waited: Int) -> Sample {
        let began = DispatchTime.now()
        let (count, resumed) = sampleMain()
        let suspendedUs = (DispatchTime.now().uptimeNanoseconds &- began.uptimeNanoseconds) / 1_000
        return Sample(waited: waited, frames: count, suspendedUs: suspendedUs, resumed: resumed)
    }

    /// Logs the hold's first sample, kept back until the hold reached `logAtMs`, once.
    private func logFirstSample() {
        guard let sample = firstSample else { return }
        firstSample = nil
        log(sample)
    }

    /// Logs main's stack, innermost frame first, a few frames a line: each `image+0xoffset` (for `atos`
    /// against the build's products), then the nearest exported symbol and its offset when there is one.
    /// The suspend time is an upper bound: it includes the suspend and resume calls themselves.
    private func log(_ sample: Sample) {
        samples += 1
        let number = samples, waited = sample.waited, count = sample.frames
        note("main: sample \(number) at \(waited) ms: \(count) frames, main suspended at most \(sample.suspendedUs) us\(sample.resumed ? "" : "; resume failed")")
        guard count > 0 else { return }
        let described = (0..<count).map { Self.describe(frames[$0], isReturn: $0 > 0) }
        var line = 0
        for start in stride(from: 0, to: described.count, by: Self.framesPerLine) {
            line += 1
            let part = described[start..<min(start + Self.framesPerLine, described.count)].joined(separator: " < ")
            note("main: sample \(number).\(line) at \(waited) ms: \(part)")
        }
    }

    /// Suspends main, reads its registers and walks its frame pointers into `frames` (at most
    /// `maxFrames`), and resumes it. Between suspend and resume it only reads memory into buffers made
    /// beforehand: no allocation, no lock, no runtime metadata. Frame 1 is `lr`: the caller when main is in
    /// a leaf (a kernel trap, as when it waits), otherwise a stale address inside frame 0's function.
    private func sampleMain() -> (frames: Int, resumed: Bool) { sampleMain(into: frames, limit: Self.maxFrames) }

    private func sampleMain(into frames: UnsafeMutablePointer<UInt>, limit: Int) -> (frames: Int, resumed: Bool) {
        #if arch(arm64)
        let flavor = thread_state_flavor_t(ARM_THREAD_STATE64)
        var stateCount = Self.stateCount
        let state = registers.assumingMemoryBound(to: natural_t.self)
        guard mainThread != 0, thread_suspend(mainThread) == KERN_SUCCESS else { return (0, true) }
        var count = 0
        if thread_get_state(mainThread, flavor, state, &stateCount) == KERN_SUCCESS {
            let fp0 = UInt(registers.load(fromByteOffset: 232, as: UInt64.self))
            let lr = UInt(registers.load(fromByteOffset: 240, as: UInt64.self))
            let sp = UInt(registers.load(fromByteOffset: 248, as: UInt64.self))
            frames[0] = UInt(registers.load(fromByteOffset: 256, as: UInt64.self))
            frames[1] = lr
            count = 2
            var fp = fp0
            let low = max(stackLow, sp)
            while count < limit, fp >= low, fp <= stackHigh &- 16, fp % 16 == 0,
                  let pair = UnsafePointer<UInt>(bitPattern: fp) {
                let next = pair[0], back = pair[1]
                guard back != 0 else { break }
                frames[count] = back
                count += 1
                guard next > fp else { break }
                fp = next
            }
        }
        let resumed = thread_resume(mainThread) == KERN_SUCCESS
        return (count, resumed)
        #else
        return (0, true)
        #endif
    }

    // MARK: Profile (UI tests only)

    /// Tests only: main's stack every 2 ms between `profileStart` and `profileStop` (the hitch census's frame log,
    /// `FrameLog`, when the test asks for a profile), named by function and summed as a `StackProfile`: what main
    /// spends a turn doing. Each sample suspends main for tens of microseconds, so a profiled move is not measured
    /// for hitches at the same time.
    static func profileStart() { shared.queue.async { shared.beginProfile() } }

    /// Ends the profile and hands its text (`StackProfile.text`) to `done`, on the watch's queue.
    static func profileStop(_ done: @escaping @Sendable (String) -> Void) {
        shared.queue.async { done(shared.endProfile()) }
    }

    private static let profileEvery = 0.002
    /// System functions whose callers a profile lists (`StackProfile.paths`): a first-responder change (the keyboard's
    /// input views reload), the render server's synchronous snapshots, and SwiftUI rendering a layer on main.
    private static let profilePaths = ["__ulock_wait2", "mach_msg2_trap", "dlopen", "_CFBundleLoadExecutableAndReturnError"]
    /// What these ran, for a hold that is mostly the system's: whose layout, which keyboard restore, which observers.
    private static let profileBeneath = ["-[WKWebView initWithFrame:configuration:]", "createWebPage",
                                         "-[WKContentView _commonInitializationWithProcessPool", "-[UIView(Hierarchy) insertSubview:atIndex:]",
                                         "fetchDataRecordsOfTypes"]
    /// The parts a hold's time is split into (`StackProfile.parts`), the first that a sample's frames match: XCTest's
    /// own look, then the system's work a move sets off, then ours, then rendering by whose view. In this order a
    /// sample in our snapshot under a layout pass counts for the snapshot.
    private static let profilePhases: [StackProfile.Phase] = [
        .init("XCTest's snapshot", ["(XCTAutomationSupport)", "_accessibilityUserTestingSnapshot"]),
        .init("keyboard restore", ["_restoreInputViewsWithId", "_reloadInputViewsForResponder", "-[UIResponder becomeFirstResponder]"]),
        // A sheet opening or closing: these frames run under both. It was named "sheet close" until profile run
        // 47472578113, whose 586 ms in it came from opening Contents.
        .init("sheet presentation", ["SheetBridge", "UISheetPresentationController", "-[UIPresentationController",
                                     "dismissViewControllerWithTransition"]),
        .init("page picture (ours)", ["ReaderHostControllerC8snapshot", "ReaderHostControllerC16renderedSnapshot",
                                      "PageSignatureV", "takeSnapshotWithConfiguration", "CARenderServerSnapshot"]),
        .init("Readium move", ["EPUBNavigatorViewController", "PaginationView", "EPUBSpreadView", "EPUBReflowableSpreadView"]),
        .init("WebKit", ["(WebKit)", "(WebCore)", "(JavaScriptCore)"]),
        .init("library render", ["LibraryViewV"]),
        .init("search sheet render", ["SearchSheetV"]),
        .init("contents sheet render", ["ContentsSheetV"]),
        .init("reader screen render", ["ReaderScreenV"]),
        .init("SwiftUI render (system views)", ["ViewGraphRootValueUpdater", "AG5Graph"]),
        .init("drawing", ["-[RBLayer display]", "(RenderBox)"]),
        .init("UIKit layout", ["layoutSublayersOfLayer"]),
        .init("waiting on another process", ["mach_msg2_trap"]),
        .init("ours (other)", ["(Gatefold"], except: ["$main", "_entry_point"]),
        .init("Core Animation commit", ["CA11Transaction6commit"]),
    ]
    /// 60 s of samples at 2 ms; a profile that runs longer keeps its first minute.
    private static let profileCapacity = 30_000
    private var profileTimer: DispatchSourceTimer?
    private var profileFrames: UnsafeMutablePointer<UInt>?
    private var profileDepths: [Int] = []
    /// Each sample's time (`CACurrentMediaTime`), so a hold the whole process stalled in is as long as the clock says.
    private var profileTimes: [Double] = []
    /// When the profile began, so its holds (timed from its start) can be laid against reader.log's lines.
    private var profileStarted = Date()
    /// One profile sample's frames, as `frames` is the watch's own: filled while main is suspended.
    private var profileSample: UnsafeMutablePointer<UInt>?
    /// Deeper than the watch's own samples: SwiftUI's and Core Animation's frames sit above ours, and a profile's
    /// `ours` list reads only the frames it kept.
    private static let profileMaxFrames = 128

    private func beginProfile() {
        profileTimer?.cancel()
        profileStarted = Date()
        if profileFrames == nil { profileFrames = .allocate(capacity: Self.profileCapacity * Self.profileMaxFrames) }
        if profileSample == nil { profileSample = .allocate(capacity: Self.profileMaxFrames) }
        profileDepths = []
        profileDepths.reserveCapacity(Self.profileCapacity)
        profileTimes = []
        profileTimes.reserveCapacity(Self.profileCapacity)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .microseconds(Int(Self.profileEvery * 1_000_000)), leeway: .microseconds(200))
        timer.setEventHandler { [unowned self] in profileTick() }
        profileTimer = timer
        timer.resume()
    }

    private func profileTick() {
        guard let store = profileFrames, let sample = profileSample, profileDepths.count < Self.profileCapacity else { return }
        let (count, _) = sampleMain(into: sample, limit: Self.profileMaxFrames)
        let base = store + profileDepths.count * Self.profileMaxFrames
        for i in 0..<count { base[i] = sample[i] }
        profileDepths.append(count)
        profileTimes.append(CACurrentMediaTime())
        sampleHolder(mainPC: count > 0 ? sample[0] : 0)
    }

    // MARK: Probe: who holds the lock main waits on

    /// `__ulock_wait2`'s address: main's pc just past its trap means main is blocked on an unfair lock.
    private static let ulockWait2: UInt = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__ulock_wait2") else { return 0 }
        return UInt(bitPattern: symbol)
    }()
    private static let holderCapacity = 4_000
    private var holderFrames: UnsafeMutablePointer<UInt>?
    private var holderDepths: [Int] = []
    private var holderTimes: [Double] = []
    private var holderMisses = 0
    private var ulockSamples = 0
    private let holderRegisters: UnsafeMutableRawPointer = .allocate(byteCount: 272, alignment: 16)

    /// When main is blocked in `__ulock_wait2`, its x2 is the lock's value: the owner's thread port with the
    /// no-waiters bit cleared (libplatform's `OS_ULOCK_OWNER`). That thread's stack is sampled too.
    private func sampleHolder(mainPC: UInt) {
        #if arch(arm64)
        guard Self.ulockWait2 != 0, mainPC >= Self.ulockWait2, mainPC < Self.ulockWait2 + 64 else { return }
        ulockSamples += 1
        let value = UInt32(truncatingIfNeeded: registers.load(fromByteOffset: 16, as: UInt64.self))
        let owner = thread_act_t(value | 1)
        guard owner != mainThread, holderDepths.count < Self.holderCapacity,
              let pthread = pthread_from_mach_thread_np(owner) else { holderMisses += 1; return }
        let top = UInt(bitPattern: pthread_get_stackaddr_np(pthread))
        let low = top &- UInt(pthread_get_stacksize_np(pthread))
        if holderFrames == nil { holderFrames = .allocate(capacity: Self.holderCapacity * Self.profileMaxFrames) }
        guard let store = holderFrames else { return }
        let frames = store + holderDepths.count * Self.profileMaxFrames
        guard thread_suspend(owner) == KERN_SUCCESS else { holderMisses += 1; return }
        var stateCount = Self.stateCount
        var count = 0
        if thread_get_state(owner, thread_state_flavor_t(ARM_THREAD_STATE64),
                            holderRegisters.assumingMemoryBound(to: natural_t.self), &stateCount) == KERN_SUCCESS {
            var fp = UInt(holderRegisters.load(fromByteOffset: 232, as: UInt64.self))
            let sp = UInt(holderRegisters.load(fromByteOffset: 248, as: UInt64.self))
            frames[0] = UInt(holderRegisters.load(fromByteOffset: 256, as: UInt64.self))
            frames[1] = UInt(holderRegisters.load(fromByteOffset: 240, as: UInt64.self))
            count = 2
            let floor = max(low, sp)
            while count < Self.profileMaxFrames, fp >= floor, fp <= top &- 16, fp % 16 == 0,
                  let pair = UnsafePointer<UInt>(bitPattern: fp) {
                let next = pair[0], back = pair[1]
                guard back != 0 else { break }
                frames[count] = back
                count += 1
                guard next > fp else { break }
                fp = next
            }
        }
        thread_resume(owner)
        holderDepths.append(count)
        holderTimes.append(CACurrentMediaTime())
        #endif
    }

    private func holderText(name: (UInt, Bool) -> String) -> String {
        guard let store = holderFrames else { return "lock holders: main blocked on an unfair lock in \(ulockSamples) samples, none sampled (\(holderMisses) missed)\n" }
        let stacks = holderDepths.enumerated().map { sample, depth in
            (0..<depth).map { name(store[sample * Self.profileMaxFrames + $0], $0 > 0) }
        }
        let text = "lock holders: main blocked on an unfair lock in \(ulockSamples) samples, \(stacks.count) holders sampled (\(holderMisses) missed)\n"
            + StackProfile(samples: stacks, every: Self.profileEvery, times: holderTimes).text(top: 120, ours: "(Gatefold")
        holderDepths = []
        holderTimes = []
        ulockSamples = 0
        holderMisses = 0
        return text
    }

    /// Tests only: ends the profile and hands `done`, on the watch's queue, the ms main spent in samples with a frame
    /// that holds one of `marks`, the samples taken, and the first such sample's frames, innermost first.
    static func profileStop(matching marks: [String],
                            _ done: @escaping @Sendable (_ ms: Int, _ samples: Int, _ first: [String]) -> Void) {
        shared.queue.async {
            let stacks = shared.endProfileStacks().stacks
            let matched = stacks.filter { stack in stack.contains { frame in marks.contains { frame.contains($0) } } }
            done(Int((Double(matched.count) * profileEvery * 1_000).rounded()), stacks.count, matched.first ?? [])
        }
    }

    private func endProfile() -> String {
        let started = profileStarted.formatted(.iso8601.time(includingFractionalSeconds: true).timeZone(separator: .omitted))
        let (stacks, times) = endProfileStacks()
        var names: [UInt: String] = [:]
        let holders = holderText { address, isReturn in
            let lookup = isReturn && address > 0 ? address - 1 : address
            if let known = names[lookup] { return known }
            var info = Dl_info()
            var found = "0x" + String(address, radix: 16)
            if dladdr(UnsafeRawPointer(bitPattern: lookup), &info) != 0 {
                let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
                found = info.dli_sname.map { "\(String(cString: $0)) (\(image))" }
                    ?? "\(image)+0x" + String(lookup &- UInt(bitPattern: info.dli_fbase), radix: 16)
            }
            names[lookup] = found
            return found
        }
        let first = times.first ?? 0
        return "started \(started) UTC, media clock \(String(format: "%.3f", first))\n" + StackProfile(samples: stacks, every: Self.profileEvery, times: times)
            .text(top: 80, ours: "(Gatefold", holds: 6, paths: Self.profilePaths, beneath: Self.profileBeneath,
                  phases: Self.profilePhases) + "\n" + holders
    }

    /// Stops the profile and hands back its samples' stacks, each frame named `symbol (image)`, and their times.
    private func endProfileStacks() -> (stacks: [[String]], times: [Double]) {
        profileTimer?.cancel()
        profileTimer = nil
        guard let store = profileFrames else { return ([], []) }
        var names: [UInt: String] = [:]
        func name(_ address: UInt, isReturn: Bool) -> String {
            let lookup = isReturn && address > 0 ? address - 1 : address
            if let known = names[lookup] { return known }
            var info = Dl_info()
            var found = "0x" + String(address, radix: 16)
            if dladdr(UnsafeRawPointer(bitPattern: lookup), &info) != 0 {
                let image = info.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
                found = info.dli_sname.map { "\(String(cString: $0)) (\(image))" }
                    ?? "\(image)+0x" + String(lookup &- UInt(bitPattern: info.dli_fbase), radix: 16)
            }
            names[lookup] = found
            return found
        }
        let stacks = profileDepths.enumerated().map { sample, depth in
            (0..<depth).map { name(store[sample * Self.profileMaxFrames + $0], isReturn: $0 > 0) }
        }
        let times = profileTimes
        profileDepths = []
        profileTimes = []
        return (stacks, times)
    }

    private static func describe(_ address: UInt, isReturn: Bool) -> String {
        // A return address points past its call; look up the call itself.
        let lookup = isReturn && address > 0 ? address - 1 : address
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: lookup), &info) != 0 else { return "0x" + String(address, radix: 16) }
        let image = info.dli_fname.map { String(cString: $0) }.map { ($0 as NSString).lastPathComponent } ?? "?"
        // Always the image offset, for `atos` against the build's products; the nearest exported symbol too.
        let offset = "\(image)+0x" + String(lookup &- UInt(bitPattern: info.dli_fbase), radix: 16)
        if let name = info.dli_sname, let symbol = info.dli_saddr {
            return "\(offset) \(String(String(cString: name).prefix(120)))+\(lookup &- UInt(bitPattern: symbol))"
        }
        return offset
    }

    private static func ms(from start: DispatchTime, to end: DispatchTime) -> Int {
        Int((end.uptimeNanoseconds &- start.uptimeNanoseconds) / 1_000_000)
    }
}
#endif
