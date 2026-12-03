import Foundation
import Synchronization
#if os(iOS)
import UIKit
#endif

/// 主线程卡住（一轮事件循环超过 `threshold` 没回去等事件）时记下的一条：何时起、在哪一页、之前做了什么。
/// 用户看到的是"整屏冻住、摸哪都没反应，动画还在动"（动画在渲染服务里画），之后多半从后台划掉，系统 5 秒等不到退出就记一份 0x8BADF00D：
/// 只记 App 在前台时的：在后台（刚切走的收尾、推送叫醒、后台冷启动）系统压着它的优先级，一轮拖上一两秒是常态、也没人看着，
/// 记下来只会把真卡住的那几条埋掉（真机一天 6 条里 5 条起于后台）。
/// 那份崩溃只说明退出时主线程在忙，这一条说明它是在哪、做了什么之后卡住的。卡住期间写一次，恢复了再写上时长；没恢复（被结束）就没有时长。
nonisolated struct FreezeNote: Codable, Equatable, Sendable {
    var start: Date
    var seconds: Double?
    var page: String
    var actions: [String]
    var version: String
    var device: String
    var os: String

    struct File: Codable {
        static let key = "cuepadFreeze"
        let cuepadFreeze: FreezeNote
    }
}

nonisolated final class MainThreadWatch: Sendable {
    static let shared = MainThreadWatch()
    static let threshold: UInt64 = 1_000_000_000
    static let interval = DispatchTimeInterval.milliseconds(500)
    static let recent = 8

    private struct State {
        var entered: UInt64 = 0
        var watching = false
        var background = false
        var checked: UInt64 = 0
        var page = "?"
        var actions: [String] = []
        var open: (entered: UInt64, note: FreezeNote)?
        var archive: DiagnosticArchive?
        var meta = (version: "", device: "", os: "")
        var recorded: (@Sendable (FreezeNote) -> Void)?
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "CuePad.main-thread-watch", qos: .utility)
    private let timer: any DispatchSourceTimer

    private init() {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Self.interval, leeway: .milliseconds(100))
        timer.setEventHandler { [unowned self] in check() }
    }

    @MainActor
    func start(archive: DiagnosticArchive, version: String, recorded: @escaping @MainActor @Sendable (FreezeNote) -> Void) {
        let started = state.withLock { state in
            defer { state.archive = archive }
            state.meta = (version, Self.device, ProcessInfo.processInfo.operatingSystemVersionString)
            state.recorded = { note in Task { @MainActor in recorded(note) } }
            return state.archive != nil
        }
        guard !started else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) {
            [unowned self] _, activity in turn(awake: activity == .afterWaiting)
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        #if os(iOS)
        background(UIApplication.shared.applicationState == .background)
        for (name, gone) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [unowned self] _ in background(gone) }
        }
        #endif
        turn(awake: true)
    }

    func page(_ page: String) { state.withLock { $0.page = page } }

    func action(_ action: String) {
        let stamp = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).time(includingFractionalSeconds: false))
        state.withLock { state in
            state.actions.append("\(stamp) \(action)")
            if state.actions.count > Self.recent { state.actions.removeFirst() }
        }
    }

    /// 回到前台时还没走完的那一轮从此刻重新计：之前那段在后台，不算。
    private func background(_ gone: Bool) {
        state.withLock { state in
            state.background = gone
            if !gone, state.entered != 0 { state.entered = DispatchTime.now().uptimeNanoseconds }
        }
    }

    private func turn(awake: Bool) {
        state.withLock { state in
            state.entered = awake ? DispatchTime.now().uptimeNanoseconds : 0
            guard awake, !state.watching else { return }
            state.watching = true
            state.checked = state.entered
            timer.resume()
        }
    }

    private func check() {
        let (write, archive, recorded) = state.withLock { state -> (FreezeNote?, DiagnosticArchive?, (@Sendable (FreezeNote) -> Void)?) in
            let now = DispatchTime.now().uptimeNanoseconds
            var write: FreezeNote?
            // 看守隔了这么久才醒：这段时间进程没在跑（iOS 挂起了它），不算主线程忙。主线程常在结束后台任务的那一轮里就被挂起，
            // 恢复后那一轮才走完；不扣掉就记成一次卡住，时长是整段挂起（实机记过 181 秒）。挂起前已在卡的记到挂起为止，还没走完的这一轮从此刻重新计。
            let suspended = now - state.checked > Self.threshold
            let lastRan = state.checked
            state.checked = now
            if suspended {
                if let open = state.open {
                    var note = open.note
                    note.seconds = Double(lastRan - open.entered) / 1e9
                    write = note
                    state.open = nil
                }
                if state.entered != 0 { state.entered = now }
            } else if let open = state.open, open.entered != state.entered {
                var note = open.note
                note.seconds = Double(now - open.entered) / 1e9
                write = note
                state.open = nil
            } else if state.open == nil, !state.background, state.entered != 0, now - state.entered > Self.threshold {
                let note = FreezeNote(
                    start: .now.addingTimeInterval(-Double(now - state.entered) / 1e9), page: state.page, actions: state.actions,
                    version: state.meta.version, device: state.meta.device, os: state.meta.os)
                state.open = (state.entered, note)
                write = note
            }
            if state.entered == 0, state.open == nil {
                state.watching = false
                timer.suspend()
            }
            return (write, state.archive, state.recorded)
        }
        guard let write, let archive else { return }
        do { try archive.store(write) } catch { AppServices.log.error("卡住记录没存下：\(String(describing: error))") }
        recorded?(write)
    }

    /// 型号代号（iPhone18,1、Mac16,11）。模拟器里 uname 给的是主机的 arm64，用它模拟的型号。
    static var device: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
