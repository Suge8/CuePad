#if DEBUG && (os(macOS) || os(iOS))
import Darwin
import QuartzCore
#if os(macOS)
import AppKit
#endif


func jsonLine(_ tag: String, _ row: [String: Any]) -> String {
    tag + " " + String(decoding: try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]), as: UTF8.self)
}

func instructionsMillions() -> Double { Double(processCounters().instructions) / 1_000_000 }

/// 调用它的线程累计执行的指令（百万）：内核的每线程计数器（`thread_selfcounts`，取指令与周期两项）。线程的计数跨 exec 不清零。
func threadInstructionsMillions() -> Double { threadCountersMillions().instructions }

func threadCountersMillions() -> (instructions: Double, cycles: Double) {
    let counts = threadCounters()
    return (Double(counts.instructions) / 1_000_000, Double(counts.cycles) / 1_000_000)
}

func threadCounters() -> (instructions: UInt64, cycles: UInt64) {
    var counts: (instructions: UInt64, cycles: UInt64) = (0, 0)
    _ = withUnsafeMutablePointer(to: &counts) { threadSelfCounts(1, $0, MemoryLayout<(UInt64, UInt64)>.size) }
    return counts
}

/// xnu 的 `thread_selfcounts`（类型 1 是指令与周期）：SDK 头文件里没有，符号在系统库里，只给测量用。
@_silgen_name("thread_selfcounts")
private func threadSelfCounts(_ type: Int32, _ buffer: UnsafeMutableRawPointer, _ size: Int) -> Int32

func processCounters() -> (instructions: UInt64, cycles: UInt64) {
    var usage = rusage_info_v4()
    _ = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { pidRusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return (usage.ri_instructions, usage.ri_cycles)
}

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? (Double(info.phys_footprint) / 1_048_576 * 10).rounded() / 10 : 0
}

func energyMillijoules() -> Double {
    var usage = rusage_info_v6()
    _ = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { pidRusage(getpid(), RUSAGE_INFO_V6, $0) }
    }
    return Double(usage.ri_energy_nj) / 1_000_000
}

#if os(macOS)
/// `-CuePadTraceWait YES`（perf.py 带着 CUEPAD_TRACE 时）：写 `AWAIT trace <PID>` 停着，等脚本按 PID 开录了发来 SIGUSR1。
/// 按 PID 开录要好几秒，不等的话短的测量还没开录就量完了。在主线程上同步等（冷启动在进 run loop 之前就等）：开录之前什么都不做。
/// 信号先忽略、经 kqueue 收：进程里哪个线程接到都不会被它结束；先登记再写这一行，信号不会在没人接的时候到。
func waitForTracer() {
    guard DebugScene.args.driveOpts.traceWait else { return }
    signal(SIGUSR1, SIG_IGN)
    let queue = kqueue()
    var change = kevent(ident: UInt(SIGUSR1), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil)
    _ = kevent(queue, &change, 1, nil, 0, nil)
    print("AWAIT trace \(getpid())")
    fflush(stdout)
    var fired = kevent()
    _ = kevent(queue, nil, 0, &fired, 1, nil)
    close(queue)
}

private func pidRusage(_ pid: Int32, _ flavor: Int32, _ buffer: UnsafeMutablePointer<rusage_info_t?>) -> Int32 {
    proc_pid_rusage(pid, flavor, buffer)
}
#else
/// iOS 的 SDK 头文件里没有 `proc_pid_rusage`（libproc），符号在系统库里：只给测量用。
@_silgen_name("proc_pid_rusage")
private func pidRusage(_ pid: Int32, _ flavor: Int32, _ buffer: UnsafeMutablePointer<rusage_info_t?>) -> Int32
#endif

func mainCPUSeconds(_ port: mach_port_t) -> Double {
    var info = thread_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
    }
    return Double(info.user_time.seconds + info.system_time.seconds) + Double(info.user_time.microseconds + info.system_time.microseconds) / 1e6
}

final class FrameRecorder: NSObject {
    struct Hitches {
        var count = 0
        var worstMs = 0.0
        var at: [[Double]] = []
    }

    private var link: CADisplayLink?
    private var stamps: [CFTimeInterval] = []
    private var refresh: CFTimeInterval = 1.0 / 60

    #if os(macOS)
    func start(in view: NSView) { begin(view.displayLink(target: self, selector: #selector(tick))) }
    #else
    func start() { begin(CADisplayLink(target: self, selector: #selector(tick))) }
    #endif

    private func begin(_ link: CADisplayLink) {
        stamps = []
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        stamps.append(link.timestamp)
        refresh = link.duration > 0 ? link.duration : refresh
    }

    func stop() -> Hitches {
        link?.invalidate()
        link = nil
        let intervals = zip(stamps.dropFirst(), stamps).map { $0 - $1 }
        let slow = zip(stamps.dropFirst(), intervals).filter { $0.1 > refresh * 1.5 }
        return Hitches(
            count: slow.count, worstMs: ((intervals.max() ?? 0) * 10_000).rounded() / 10,
            at: slow.map { [(($0.0 - (stamps.first ?? 0)) * 1000).rounded(), ($0.1 * 10_000).rounded() / 10] })
    }
}

final class TurnLog {
    struct Turn {
        var dur: CFTimeInterval
        var cpu: Double
        var at: CFTimeInterval
        var instructions: UInt64
        var cycles: UInt64
    }

    private let port = mach_thread_self()
    private var woke: CFTimeInterval = 0
    private var wokeCPU = 0.0
    private var wokeCounters: (instructions: UInt64, cycles: UInt64) = (0, 0)
    private var since: CFTimeInterval = 0
    private var log: [Turn] = []
    private var recording = false
    private var root: CALayer?
    private var baseline = 0
    private var changedAt: Int?

    init() {
        let wake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, Int.min) { _, _ in
            MainActor.assumeIsolated {
                self.woke = CACurrentMediaTime()
                self.wokeCPU = mainCPUSeconds(self.port)
                self.wokeCounters = threadCounters()
            }
        }
        let sleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, Int.max) { _, _ in
            MainActor.assumeIsolated {
                guard self.recording else { return }
                let counters = threadCounters()
                self.log.append(Turn(
                    dur: CACurrentMediaTime() - max(self.woke, self.since), cpu: mainCPUSeconds(self.port) - self.wokeCPU, at: max(self.woke, self.since),
                    instructions: counters.instructions - self.wokeCounters.instructions, cycles: counters.cycles - self.wokeCounters.cycles))
                if self.changedAt == nil, let root = self.root, Self.fingerprint(root) != self.baseline { self.changedAt = self.log.count - 1 }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), wake, .commonModes)
        CFRunLoopAddObserver(CFRunLoopGetMain(), sleep, .commonModes)
    }

    func begin(_ time: CFTimeInterval, root: CALayer?) {
        log = []
        since = time
        self.root = root
        baseline = root.map(Self.fingerprint) ?? 0
        changedAt = nil
        wokeCPU = mainCPUSeconds(port)
        wokeCounters = threadCounters()
        recording = true
    }

    var began: CFTimeInterval { since }

    func finish() -> (log: [Turn], changedAt: Int?, start: CFTimeInterval) {
        recording = false
        return (log, changedAt, since)
    }

    private static func fingerprint(_ layer: CALayer) -> Int {
        var hasher = Hasher()
        func visit(_ layer: CALayer) {
            guard !layer.isHidden, layer.opacity > 0 else { return }
            if layer.bounds.isEmpty, layer.contents == nil, layer.sublayers?.isEmpty != false { return }
            hasher.combine(layer.position.x)
            hasher.combine(layer.position.y)
            hasher.combine(layer.bounds.origin.x)
            hasher.combine(layer.bounds.origin.y)
            hasher.combine(layer.bounds.width)
            hasher.combine(layer.bounds.height)
            hasher.combine(layer.opacity)
            let t = layer.transform
            for value in [t.m11, t.m12, t.m13, t.m14, t.m21, t.m22, t.m23, t.m24, t.m31, t.m32, t.m33, t.m34, t.m41, t.m42, t.m43, t.m44] {
                hasher.combine(value)
            }
            hasher.combine(layer.backgroundColor)
            hasher.combine(layer.borderWidth)
            hasher.combine(layer.borderColor)
            hasher.combine(layer.cornerRadius)
            hasher.combine(layer.shadowOpacity)
            hasher.combine(layer.shadowRadius)
            if let contents = layer.contents { hasher.combine(ObjectIdentifier(contents as AnyObject)) }
            for sublayer in layer.sublayers ?? [] { visit(sublayer) }
        }
        visit(layer)
        return hasher.finalize()
    }

    /// 一次交互的指标行（两端同一份键名）：
    /// - clickMs：动作发出到画面第一次变（含这次变化的第一帧提交）为止，主线程的全部 CPU 毫秒，跨多圈求和；挪到下一圈的活照样算进去，直到画面第一次变
    ///   （CPU 不会比墙钟长，每圈取两者小的）。画面在量的这段时间里一直没变时 `seen` 为 false，clickMs 是整段的合计。
    /// - visibleTurns：clickMs 里有几圈。
    /// - clickInstructionsM、clickGHz：clickMs 那几圈里主线程执行的指令（百万）与每 CPU 毫秒跑了多少周期（只算主线程：别的线程同时在跑的活，如被交互勾起的后台读盘，算在 instructionsM 里）：活一样多时 clickMs 翻倍而指令不变、
    ///   GHz 减半，是这台机器那一刻跑得慢（空闲一会儿后的第一下，性能核常还没升频），不是多做了活。
    /// - totalMs、maxTurnMs：动作后量的这段时间里主线程 CPU 的总数与最重的一圈；heavy 是 ≥3ms 的各圈（几毫秒醒来、几毫秒 CPU）。
    /// - mainM：主线程在这段时间里执行的指令（百万）。
    /// - instructionsM：进程在这段时间里执行的指令数（百万）。
    private static func ghz(_ turns: some Collection<Turn>) -> Double {
        let cpu = turns.reduce(0) { $0 + $1.cpu }
        return cpu > 0 ? (Double(turns.reduce(0) { $0 + $1.cycles }) / cpu / 1e7).rounded() / 100 : 0
    }

    static func metrics(_ turns: (log: [Turn], changedAt: Int?, start: CFTimeInterval), instructions: Double, frames: FrameRecorder.Hitches) -> [String: Any] {
        func ms(_ value: Double) -> Double { (value * 10_000).rounded() / 10 }
        let log = turns.log
        let visible = log.prefix((turns.changedAt ?? log.count - 1) + 1)
        return [
            "clickMs": ms(visible.reduce(0) { $0 + min($1.cpu, $1.dur) }),
            "visibleTurns": visible.count,
            "clickInstructionsM": (Double(visible.reduce(0) { $0 + $1.instructions }) / 100_000).rounded() / 10,
            "clickGHz": ghz(visible),
            "seen": turns.changedAt != nil,
            "totalMs": ms(log.reduce(0) { $0 + min($1.cpu, $1.dur) }),
            "maxTurnMs": ms(log.map { min($0.cpu, $0.dur) }.max() ?? 0),
            "heavy": log.filter { min($0.cpu, $0.dur) >= 0.003 }.map { [((($0.at - turns.start) * 1000).rounded()), ms(min($0.cpu, $0.dur))] },
            "mainM": (Double(log.reduce(0) { $0 + $1.instructions }) / 100_000).rounded() / 10,
            "instructionsM": ((instructionsMillions() - instructions) * 10).rounded() / 10,
            "hitches": frames.count,
            "worstMs": frames.worstMs,
            "hitchesAt": frames.at,
        ]
    }
}

enum PerfProbe {
    private static var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    private(set) static var firstSeen: [String: Date] = [:]
    private(set) static var lastSeen: [String: CFTimeInterval] = [:]

    static func mark(_ event: String) {
        if firstSeen[event] == nil { firstSeen[event] = .now }
        lastSeen[event] = CACurrentMediaTime()
        for continuation in waiting.removeValue(forKey: event) ?? [] { continuation.resume() }
    }

    static func wait(for event: String) async {
        await withCheckedContinuation { waiting[event, default: []].append($0) }
    }

    static func freezes(_ diagnostics: Diagnostics) -> Int {
        let start = processStart.addingTimeInterval(-1)
        return diagnostics.reports.count { $0.kind == .freeze && $0.date >= start }
    }

    static var processStart: Date {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }
}
#endif
