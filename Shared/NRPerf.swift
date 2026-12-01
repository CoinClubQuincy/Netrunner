import Foundation

/// Physical-device latency marks for the performance certification. Each mark is printed
/// (visible with `devicectl … process launch --console`) and appended to
/// Documents/nr-perf.log (copy with `devicectl device copy from`). Times are milliseconds
/// since process start. No conversation content is recorded, only event names and numbers.
enum NRPerf {
    private static let processStart: Double = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        if sysctl(&mib, 4, &info, &size, nil, 0) == 0 {
            let t = info.kp_proc.p_starttime
            return Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000
        }
        return Date().timeIntervalSince1970
    }()
    private static let queue = DispatchQueue(label: "netrunner.perf")
    private static var marks: [String: Double] = [:]

    static var sinceLaunchMs: Int { Int((Date().timeIntervalSince1970 - processStart) * 1000) }

    /// Records `event` with optional detail; `since` adds the interval from an earlier mark.
    static func mark(_ event: String, _ detail: String = "", since: String? = nil) {
        let now = Date().timeIntervalSince1970
        queue.async {
            marks[event] = now
            var line = "[NRPerf] t=\(Int((now - processStart) * 1000))ms \(event)"
            if let since, let start = marks[since] { line += " +\(Int((now - start) * 1000))ms_since_\(since)" }
            if !detail.isEmpty { line += " " + detail }
            print(line)
            append(line)
        }
    }

    private static func append(_ line: String) {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("nr-perf.log")
        let stamped = ISO8601DateFormatter().string(from: Date()) + " " + line + "\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(stamped.utf8)); try? h.close()
        } else {
            try? Data(stamped.utf8).write(to: url)
        }
    }
}

#if DEBUG
/// Debug-only main-thread hang detector: a background thread pings the main queue and records
/// stalls over 250 ms as `main.hang` marks (taps arriving during a stall are dropped; runs 24-36).
enum NRHangWatch {
    private static var started = false
    static func start() {
        guard !started else { return }
        started = true
        let thread = Thread {
            while true {
                let sem = DispatchSemaphore(value: 0)
                let t0 = DispatchTime.now()
                DispatchQueue.main.async { sem.signal() }
                if sem.wait(timeout: .now() + .milliseconds(250)) == .timedOut {
                    sem.wait()
                    let ms = (DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000
                    NRPerf.mark("main.hang", "ms=\(ms)")
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        thread.qualityOfService = .utility
        thread.start()
    }
}
#endif
