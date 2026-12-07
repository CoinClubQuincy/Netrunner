import Foundation

/// Physical-device latency marks for the performance certification. Each mark is printed
/// (visible with `devicectl … process launch --console`) and, in debug builds or when launched
/// with `-NRPerfLog YES`, appended to Documents/nr-perf.log (copy with `devicectl device copy
/// from`). The file has complete protection, is excluded from backup and is rotated at 1 MiB
/// (one previous file kept). Times are milliseconds since process start. No conversation
/// content is recorded, only event names and numbers.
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

    static let logLimit = 1 << 20

    static var fileLogEnabled: Bool {
        #if DEBUG
        return true
        #else
        // Launch arguments only, never a stored preference.
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        return (arguments["NRPerfLog"] as? String) == "YES"
        #endif
    }

    private static func append(_ line: String) {
        guard fileLogEnabled,
              let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("nr-perf.log")
        let stamped = Data((ISO8601DateFormatter().string(from: Date()) + " " + line + "\n").utf8)
        appendCapped(stamped, to: url, limit: logLimit)
    }

    /// Appends to `url`, moving it to `url.1` first when the write would pass `limit`.
    static func appendCapped(_ data: Data, to url: URL, limit: Int) {
        let fm = FileManager.default
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > 0, size + data.count > limit {
            let previous = url.appendingPathExtension("1")
            try? fm.removeItem(at: previous)
            try? fm.moveItem(at: url, to: previous)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            guard (try? data.write(to: url, options: [.completeFileProtection])) != nil else { return }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var target = url
            try? target.setResourceValues(values)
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
