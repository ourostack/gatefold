import Darwin
import Foundation

/// CPU time against wall time, so a launch's wait can be told apart from its work: a phase whose wall time far outruns
/// its CPU time was waiting (for a CPU on a loaded machine, a lock, another process), and one whose CPU time keeps pace
/// with its wall time was working. Release-visible in the launch's log lines.
enum CPUClock {
    /// The whole process's CPU time so far, user and system, in ms.
    static func processMs() -> Int {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return -1 }
        let user = Double(usage.ru_utime.tv_sec) * 1_000 + Double(usage.ru_utime.tv_usec) / 1_000
        let system = Double(usage.ru_stime.tv_sec) * 1_000 + Double(usage.ru_stime.tv_usec) / 1_000
        return Int((user + system).rounded())
    }

    /// The calling thread's CPU time so far, in ms.
    static func threadMs() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }

    /// Another thread's CPU time so far, user and system, in ms (nil if the kernel won't say).
    static func threadMs(_ thread: thread_act_t) -> Double? {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let seconds = Double(info.user_time.seconds + info.system_time.seconds)
        let micros = Double(info.user_time.microseconds + info.system_time.microseconds)
        return seconds * 1_000 + micros / 1_000
    }

    /// The machine's 1-minute load and its active CPUs, as `load 8.9 on 3 CPUs` (a simulator's are its Mac's).
    static var machine: String {
        var loads = [0.0, 0.0, 0.0]
        let load = getloadavg(&loads, 3) > 0 ? loads[0] : 0
        return String(format: "load %.1f on %d CPUs", load, ProcessInfo.processInfo.activeProcessorCount)
    }

    /// `process CPU P ms, main CPU M ms, load L on N CPUs`, read on main.
    static func launchText() -> String {
        "process CPU \(processMs()) ms, main CPU \(Int(threadMs().rounded())) ms, \(machine)\(probeText())"
    }

    /// Probe only: user against system time, waits against preemptions, and page faults.
    static func probeText() -> String {
        var u = rusage()
        guard getrusage(RUSAGE_SELF, &u) == 0 else { return "" }
        let user = Int(u.ru_utime.tv_sec) * 1_000 + Int(u.ru_utime.tv_usec) / 1_000
        let system = Int(u.ru_stime.tv_sec) * 1_000 + Int(u.ru_stime.tv_usec) / 1_000
        return "; user \(user) ms, system \(system) ms, waited \(u.ru_nvcsw) times, preempted \(u.ru_nivcsw) times, faults \(u.ru_majflt) major \(u.ru_minflt) minor"
    }
}
