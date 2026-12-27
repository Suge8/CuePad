#if os(macOS) && DEBUG
import AppKit
import QuartzCore

/// 长对话里滚轮与触控板滚动的开销（`-CuePadBench chatscroll`，配 session 画面打开 marathon，或 `-CuePadScene cue` 量 Cue 页）：先往上翻几趟把对话排开、量过高度，
/// 再各量三组手势（慢速触控板 600px/s、快速触控板 2400px/s、鼠标滚轮），每组下上下上共四趟，一组一行 `CHATSCROLL {json}`，量完退出。
/// 指标：主线程每圈 CPU（≥0.2ms 的圈）的 p50/p90/p99（毫秒；144Hz 一帧 6.9ms）、超 6.9ms 与 16ms 的圈数、总 CPU、进程指令数（百万，前后对比以它为准）、
/// `movedPx`；前台时还有 display link 掉帧。一点没滚动、事件没投全（工作量和别组不同）就报错退出，不交数字。
/// 别人在编译时 CPU 时间会被拖歪，指令数基本不动。每遍滚过的是同一段：热身完停到离末尾 `parked` 处才开始量，分段也固定（perf.py 的 scroll）。
/// 跑法：`xc.sh perf scroll mac`；要自己起实例时 `-CuePadDemo YES -CuePadLongChat YES -CuePadScene session -CuePadSession marathon -CuePadWindowSize 1440x900 -CuePadOffscreen YES`（Cue 页把后两项场景换成 `-CuePadScene cue`），
/// 本机构建怎么起都在后台；Time Profiler 按这次启动的 PID `--attach`。
/// 默认不碰真实指针、不把窗口调到前台、不向系统发事件，配 `-CuePadOffscreen YES` 在屏幕外跑：直接挪滚动视图的裁剪区原点（不经 AppKit 的滚轮事件与动画，
/// 那条路靠 display link，屏幕外不走），补发 `willStartLiveScroll` 与 `didEndLiveScroll` 两个通知（滚动区据此知道"用户在滚"）。屏幕外量不到：滚轮事件与动画那一段、
/// 指针在窗口里时每帧重设光标的成本（自定义指针的机器上很贵）、合成与掉帧。
/// 前台的两种驱动（要占前台，配 `-CuePadForeground YES`，只在没人用电脑时跑，量完把前台与指针还回去；`pointerInWindow` 记录量的时候真实指针是否在窗口里，两种数字不能混着比）：
/// - `-CuePadScrollDriver process`：滚轮事件在进程内直接交给对话的滚动视图（`scrollWheel(with:)`），经 AppKit 的滚轮与动画，不碰指针；
/// - `-CuePadScrollDriver hid`：经窗口服务器发真实滚轮事件（本窗口不在指针下的最上层时一个事件也不发，量不了就报错退出）。
/// `-CuePadScrollPointer in|out` 在热身之后把指针移到对话区中央（in）或窗口外的屏幕角落（out），量完放回；hid 要配 in。
/// 定预算以 hid 加 in 为准：旧新各跑三遍、交替，同口径比指令数、p90/p99、超 6.9ms 与 16ms 的圈数、掉帧。
enum ChatScrollBench {
    private static let turns = TurnLog()
    private static let parked: CGFloat = 24_000

    private struct Event {
        var at: Double
        var dy: Double
        var phase: Int64 = 0
        var momentum: Int64 = 0
        var lines = false

        /// 直接挪滚动视图时挪多远
        var travel: Double { dy * (lines ? 10 : 1) }
    }

    private struct Gesture {
        let name: String
        let speed: Double
        let wheel: Bool
    }

    private enum Driver: String { case direct, process, hid }

    static func run() async {
        let args = DebugScene.args
        let driver = Driver(rawValue: args.driveOpts.scrollDriver ?? "") ?? .direct
        let pointer = args.driveOpts.scrollPointer
        var found: (NSWindow, NSScrollView)?
        for _ in 0..<90 {
            await Task.wait(for: .seconds(1))
            if let window = DebugScene.mainWindow,
               let content = window.contentView, let scroll = chatScroll(in: content) { found = (window, scroll); break }
        }
        guard let (window, scroll) = found else { print("CHATSCROLL-ERR 找不到对话的滚动视图"); fflush(stdout); exit(1) }
        await Task.wait(for: .seconds(3))
        if driver != .direct {
            DebugForeground.require(window, for: "CuePadScrollDriver \(driver.rawValue)")
            await Task.wait(for: .seconds(1))
        }
        let primaryHeight = NSScreen.screens[0].frame.height
        let center = window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        let corners = [CGPoint(x: 20, y: 60), CGPoint(x: NSScreen.screens[0].frame.width - 20, y: 60)]
        let spot = pointer == "out"
            ? corners.max { abs($0.x - center.midX) < abs($1.x - center.midX) } ?? .zero
            : CGPoint(x: center.midX, y: primaryHeight - center.midY)
        func finish(_ code: Int32) -> Never {
            DebugForeground.giveBack()
            fflush(stdout)
            exit(code)
        }
        var attempted = 0, delivered = 0

        func deliver(_ event: Event, real: Bool) {
            attempted += 1
            let clip = scroll.contentView
            switch driver {
            case .direct:
                var origin = clip.bounds.origin
                origin.y -= event.travel
                clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
                scroll.reflectScrolledClipView(clip)
                delivered += 1
            case .process, .hid:
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: event.lines ? .line : .pixel, wheelCount: 1, wheel1: Int32(event.dy.rounded()), wheel2: 0, wheel3: 0)
                else { return }
                if !event.lines {
                    cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                    cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: event.phase)
                    cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: event.momentum)
                }
                if real, driver == .hid {
                    guard NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber else { return }
                    cg.location = spot
                    cg.post(tap: .cghidEventTap)
                    delivered += 1
                } else if let ns = NSEvent(cgEvent: cg) {
                    scroll.scrollWheel(with: ns)
                    delivered += 1
                }
            }
        }
        func play(up: Bool, _ gesture: Gesture, real: Bool = false) async {
            let clock = ContinuousClock()
            let start = clock.now
            if driver == .direct {
                NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            }
            defer { if driver == .direct { NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll) } }
            for event in Self.events(up: up, gesture) {
                do { try await clock.sleep(until: start + .seconds(event.at)) } catch { break }
                deliver(event, real: real)
            }
            await Task.wait(for: .milliseconds(200))
        }

        let warm = Gesture(name: "warm", speed: 2400, wheel: false)
        for _ in 0..<7 { await play(up: true, warm) }
        for _ in 0..<2 { await play(up: false, warm) }
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: scroll.documentView!.frame.height - Self.parked), size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
        await viewTypesReady()
        await Task.wait(for: .seconds(1))
        let movesPointer = driver != .direct && (pointer == "in" || pointer == "out")
        if movesPointer {
            DebugForeground.movePointer(to: spot)
            await Task.wait(for: .milliseconds(500))
        }
        if driver == .hid {
            var ready = false
            for _ in 0..<20 {
                ready = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
                if ready { break }
                DebugForeground.require(window, for: "CuePadScrollDriver hid")
                await Task.wait(for: .milliseconds(500))
            }
            guard ready else {
                print("CHATSCROLL-ERR 本窗口不在指针下的最上层")
                finish(1)
            }
        }
        let pointerInWindow = window.frame.contains(NSEvent.mouseLocation)

        for gesture in [Gesture(name: "slow", speed: 600, wheel: false), Gesture(name: "fast", speed: 2400, wheel: false), Gesture(name: "wheel", speed: 0, wheel: true)] {
            let recorder = FrameRecorder()
            if driver != .direct { recorder.start(in: window.contentView!) }
            let instructions = instructionsMillions()
            let started = CACurrentMediaTime()
            turns.begin(started, root: nil)
            attempted = 0
            delivered = 0
            var moved = 0.0
            for index in 0..<4 {
                let before = scroll.contentView.bounds.origin.y
                await play(up: index % 2 == 1, gesture, real: true)
                moved += abs(scroll.contentView.bounds.origin.y - before)
            }
            let log = turns.finish()
            // 经 AppKit 的滚轮挪多远由它定，只看挪没挪
            let planned = driver == .direct ? 4 * abs(Self.events(up: true, gesture).map(\.travel).reduce(0, +)) : 1
            guard moved >= planned * 0.9, delivered == attempted else {
                print("CHATSCROLL-ERR \(gesture.name) 没滚够：挪了 \(Int(moved)) 点、应挪 \(Int(planned)) 点，应投 \(attempted) 个事件、投出 \(delivered) 个")
                finish(1)
            }
            var row = TurnLog.metrics(log, instructions: instructions, frames: driver == .direct ? FrameRecorder.Hitches() : recorder.stop())
            ["clickMs", "visibleTurns", "seen", "heavy", "hitchesAt"].forEach { row[$0] = nil }
            if driver == .direct { ["hitches", "worstMs"].forEach { row[$0] = nil } }
            let cpu = log.log.map { min($0.cpu, $0.dur) * 1000 }.filter { $0 >= 0.2 }.sorted()
            func percentile(_ p: Double) -> Double { cpu.isEmpty ? 0 : (cpu[min(cpu.count - 1, Int(Double(cpu.count) * p))] * 100).rounded() / 100 }
            row["set"] = gesture.name
            row["footprintMB"] = footprintMB()
            row["turns"] = cpu.count
            row["p50"] = percentile(0.5)
            row["p90"] = percentile(0.9)
            row["p99"] = percentile(0.99)
            row["over6.9"] = cpu.filter { $0 > 6.9 }.count
            row["over16"] = cpu.filter { $0 > 16 }.count
            row["movedPx"] = moved.rounded()
            row["wallS"] = ((CACurrentMediaTime() - started) * 10).rounded() / 10
            row["driver"] = driver.rawValue
            row["pointerInWindow"] = pointerInWindow
            row["frontmostIsMe"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
            print(jsonLine("CHATSCROLL", row))
            fflush(stdout)
            await Task.wait(for: .milliseconds(500))
        }
        finish(0)
    }

    /// 要量的那段对话，排出两屏以上才算排好：会话页在主区，Cue 页是右边那一栏。按在哪一块、是不是对话认，不挑最大的滚动区：
    /// 机器慢时会话还没排好，那时最大的是先排好的 Cue 那一栏，量的就成了它。
    private static func chatScroll(in root: NSView) -> NSScrollView? {
        let slot: WideSlot = DebugScene.args.scene == "cue" ? .cue : .pane(.main)
        func first<Kind: NSView>(_ kind: Kind.Type, in view: NSView, where fits: (Kind) -> Bool = { _ in true }) -> Kind? {
            guard view.isShown else { return nil }
            if let view = view as? Kind, fits(view) { return view }
            for child in view.subviews { if let found = first(kind, in: child, where: fits) { return found } }
            return nil
        }
        guard let column = first(WideColumnView.self, in: root, where: { $0.slot == slot }),
              let scroll = first(ContentLift.Probe.self, in: column)?.enclosingScrollView,
              let document = scroll.documentView, document.frame.height > 2 * scroll.contentView.bounds.height else { return nil }
        return scroll
    }

    private static func events(up: Bool, _ gesture: Gesture) -> [Event] {
        let sign = up ? 1.0 : -1.0
        if gesture.wheel { return (0..<40).map { Event(at: Double($0) * 0.03, dy: sign * 3, lines: true) } }
        let step = 1.0 / 120
        var events: [Event] = [], carry = 0.0, time = 0.0
        func push(_ velocity: Double, phase: Int64 = 0, momentum: Int64 = 0) {
            carry += velocity * step
            let dy = carry.rounded()
            carry -= dy
            events.append(Event(at: time, dy: dy, phase: phase, momentum: momentum))
            time += step
        }
        for index in 0..<Int(1.2 / step) { push(sign * gesture.speed, phase: index == 0 ? 1 : 2) }
        events.append(Event(at: time, dy: 0, phase: 4))
        time += step
        var velocity = sign * gesture.speed, first = true
        while abs(velocity) * step > 0.7 {
            push(velocity, momentum: first ? 1 : 2)
            first = false
            velocity *= exp(-step / 0.3)
        }
        events.append(Event(at: time, dy: 0, momentum: 3))
        return events
    }
}
#endif
