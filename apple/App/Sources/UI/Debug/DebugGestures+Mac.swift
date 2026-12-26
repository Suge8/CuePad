#if os(macOS) && DEBUG
import AppKit

/// `-CuePadClick` 里除点按外的几步（录全屏预览的缩放、看图、翻页用；坐标同点按，主窗口里的点、左上为原点）：
/// - `dbl:x,y` 双击；`cmdclick:x,y` 按住 ⌘ 点；`drag:x1,y1,x2,y2` 按住拖过去（约半秒）；
/// - `pinch:x,y,倍数` 触控板捏合（大于 1 是放大，约半秒）；`smart:x,y` 智能缩放（双指轻点两下）；
/// - `swipe:x,y,dx,dy` 触控板双指滑动（dx、dy 是手指走的点数，往右、往下为正；约 0.3 秒，没有惯性）：翻页照真的走；
///   滚动视图自己的滚动（放大后的图双指看图）在进程内合成不了——系统的滚动视图在别的线程按窗口服务器送来的滑动滚（responsive scrolling），
///   不认合成的；后台看图用 `drag`，要真滚走下面占前台的 `hidscroll`；`jump:x,y,dy[,dx]` 让那一点的滚动视图一下往下挪 dy 点、往右挪 dx 点（负数往上、往左；只为把内容摆到要看的地方，如 PDF 翻到后页、对话翻回前面、看板横滚到中间）；
/// - `notch:x,y,格数` 鼠标滚轮一格一格滚（往上为正，每格隔 0.15 秒；没有手指按着这回事的那种事件）；`fingers:x,y,到1,到2,…` 触控板上手指依次走到离起点
///   这么远（往下为正，每段 0.4 秒），停住再松手（没有惯性）：排进本进程的事件队列，照真的先过本地事件监听，监听没接下的滚动视图不认；
/// - `left`、`right`、`space`、`esc` 按一下那个键；`uncover` 合上盖在页上的那一层（灵感、规则文件，录飞到一半关）；`wait:秒` 多等一会儿；`width:宽,秒` 像拖窗口右边那样逐帧把窗口改到这么宽（左上角不动）；
/// - 占前台的真实输入（要 `-CuePadForeground YES`，`DebugForeground`）：`front:x,y` 借前台、把指针放到那一点；`hidpinch:x,y,倍数`、
///   `hidscroll:x,y,dx,dy`（手指走 0.5 秒、松手后惯性约 0.6 秒）、`hidnotch`、`hidfingers`（同 `notch`、`fingers`）、`hiddrag:x1,y1,x2,y2,秒`（按住鼠标拖过去，拖窗口边就是真的改窗口宽）、
///   `hidmove:x1,y1,x2,y2,秒`（指针移过去，悬停照真的进出；`front` 只放指针、不算移动）在 HID 层发给窗口服务器（同触控板，经它派给指针下的窗口、系统滚动视图自己的线程）；
///   `back` 还前台与指针；`probe:x,y` 把那一点的滚动视图放大倍数与可见区原点写进日志（`PREVIEW-PROBE`，看事件进没进去）；
/// - `measure:标签` 起量、`measure` 收：这一段主线程的掉帧（display link 的回调间隔，`FrameRecorder`）与进程执行的指令数，
///   写一行 `PREVIEW-MEASURE 标签 {json}` 进日志（前后两个检出跑同一串步骤对比）。
/// 捏合、智能缩放与滑动是窗口服务器发来的同一种事件（`CGEvent` 的手势与带阶段的滚动），在本进程里合成后交给那一点的视图
/// （`NSScrollView` 的放大与回弹都走系统自己的那一套）；滑动先过全屏页的翻页（`scrollGate`）。
/// 物理触控板的力度与惯性合成不了：惯性滚动、手指停住再松开这类节奏只能人工验。
extension DebugScene {
    static var scrollGate: ((NSEvent) -> Bool)?

    static func gesture(_ step: String, in window: NSWindow) async -> Bool {
        let (name, rest) = step.contains(":") ? (String(step.prefix { $0 != ":" }), step.drop { $0 != ":" }.dropFirst()) : (step, Substring())
        let n = rest.split(separator: ",").compactMap { Double($0) }
        switch (name, n.count) {
        case ("wait", 1): await Task.wait(for: .seconds(n[0]))
        case ("width", 2):
            let from = window.frame.width, steps = max(1, Int(n[1] / 0.016))
            for step in 1...steps {
                var frame = window.frame
                frame.size.width = from + (n[0] - from) * Double(step) / Double(steps)
                window.setFrame(frame, display: true)
                await Task.wait(for: Self.frame)
            }
        case ("measure", _): measure(rest.isEmpty ? nil : String(rest), in: window)
        case ("left", 0), ("right", 0), ("space", 0), ("esc", 0): key(name, in: window)
        case ("cmdclick", 2):
            queue(mouse(.leftMouseDown, n[0], n[1], in: window, flags: .command))
            await Task.wait(for: .milliseconds(90))
            queue(mouse(.leftMouseUp, n[0], n[1], in: window, flags: .command))
        case ("dbl", 2):
            for count in 1...2 {
                queue(mouse(.leftMouseDown, n[0], n[1], in: window, clicks: count))
                queue(mouse(.leftMouseUp, n[0], n[1], in: window, clicks: count))
                await Task.wait(for: .milliseconds(80))
            }
        case ("drag", 4):
            queue(mouse(.leftMouseDown, n[0], n[1], in: window))
            for i in 1...Self.frames {
                let t = Double(i) / Double(Self.frames)
                await Task.wait(for: Self.frame)
                queue(mouse(.leftMouseDragged, n[0] + (n[2] - n[0]) * t, n[1] + (n[3] - n[1]) * t, in: window))
            }
            queue(mouse(.leftMouseUp, n[2], n[3], in: window))
        case ("pinch", 3):
            let per = pow(n[2], 1 / Double(Self.frames)) - 1
            send(magnify(n[0], n[1], in: window, phase: 1, by: 0))
            for _ in 0..<Self.frames {
                await Task.wait(for: Self.frame)
                send(magnify(n[0], n[1], in: window, phase: 2, by: per))
            }
            send(magnify(n[0], n[1], in: window, phase: 4, by: 0))
        case ("jump", 3), ("jump", 4):
            guard let target = window.contentView?.superview?.hitTest(NSPoint(x: n[0], y: window.frame.height - n[1]))?.enclosingScrollView else { break }
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: target)
            let steps = Self.frames / 2, dx = n.count > 3 ? -n[3] / Double(steps) : 0
            for (phase, dy, dx) in [(Int64(1), 0.0, 0.0)] + Array(repeating: (Int64(2), -n[2] / Double(steps), dx), count: steps) + [(4, 0, 0)] {
                scroll(n[0], n[1], in: window, phase: phase, dx: dx, dy: dy, detached: true).map { target.scrollWheel(with: $0) }
                await Task.wait(for: Self.frame)
            }
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: target)
        case ("front", 2):
            DebugForeground.require(window, for: "front")
            await Task.wait(for: .milliseconds(600))
            DebugForeground.movePointer(to: global(n[0], n[1], in: window))
            await Task.wait(for: .milliseconds(300))
        case ("back", 0): DebugForeground.giveBack()
        case ("probe", 2):
            let scroll = window.contentView?.superview?.hitTest(NSPoint(x: n[0], y: window.frame.height - n[1]))?.enclosingScrollView
            NSLog("%@", jsonLine("PREVIEW-PROBE", [
                "magnification": ((scroll?.magnification ?? 0) * 100).rounded() / 100,
                "x": (scroll?.contentView.bounds.origin.x ?? 0).rounded(), "y": (scroll?.contentView.bounds.origin.y ?? 0).rounded(),
                "front": NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid(),
            ]))
        case ("hidpinch", 3):
            let at = global(n[0], n[1], in: window), steps = 60
            let per = pow(n[2], 1 / Double(steps)) - 1
            hid(gesture(at, phase: 1, by: 0))
            for _ in 0..<steps {
                await Task.wait(for: Self.hidFrame)
                hid(gesture(at, phase: 2, by: per))
            }
            hid(gesture(at, phase: 4, by: 0))
        case ("hidscroll", 4):
            let at = global(n[0], n[1], in: window), steps = 60
            let dx = n[2] / Double(steps), dy = n[3] / Double(steps)
            hid(wheel(at, phase: 1, momentum: 0, dx: 0, dy: 0))
            for _ in 0..<steps {
                await Task.wait(for: Self.hidFrame)
                hid(wheel(at, phase: 2, momentum: 0, dx: dx, dy: dy))
            }
            hid(wheel(at, phase: 4, momentum: 0, dx: 0, dy: 0))
            var (mx, my) = (dx, dy)
            for index in 0..<72 {
                await Task.wait(for: Self.hidFrame)
                mx *= 0.92
                my *= 0.92
                hid(wheel(at, phase: 0, momentum: index == 0 ? 1 : index == 71 ? 3 : 2, dx: mx, dy: my))
            }
        case ("notch", 3), ("hidnotch", 3):
            for _ in 0..<Int(abs(n[2])) {
                deliver(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: n[2] > 0 ? 1 : -1, wheel2: 0, wheel3: 0), n[0], n[1], in: window, hid: name == "hidnotch")
                await Task.wait(for: .milliseconds(150))
            }
        case ("fingers", 3...), ("hidfingers", 3...):
            let at = global(n[0], n[1], in: window), steps = 48, hid = name == "hidfingers"
            deliver(wheel(at, phase: 1, momentum: 0, dx: 0, dy: 0), n[0], n[1], in: window, hid: hid)
            for (from, to) in zip([0] + n[2...], n[2...]) {
                for _ in 0..<steps {
                    await Task.wait(for: Self.hidFrame)
                    deliver(wheel(at, phase: 2, momentum: 0, dx: 0, dy: (to - from) / Double(steps)), n[0], n[1], in: window, hid: hid)
                }
            }
            await Task.wait(for: .milliseconds(200))
            deliver(wheel(at, phase: 4, momentum: 0, dx: 0, dy: 0), n[0], n[1], in: window, hid: hid)
        case ("hidmove", 5):
            let from = global(n[0], n[1], in: window), to = global(n[2], n[3], in: window), steps = max(1, Int(n[4] * 120))
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                hid(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), mouseButton: .left))
                await Task.wait(for: Self.hidFrame)
            }
        case ("hiddrag", 5):
            let from = global(n[0], n[1], in: window), to = global(n[2], n[3], in: window), steps = max(1, Int(n[4] * 120))
            hid(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: from, mouseButton: .left))
            await Task.wait(for: .milliseconds(300))
            hid(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left))
            for i in 1...steps {
                await Task.wait(for: Self.hidFrame)
                let t = Double(i) / Double(steps)
                let at = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                hid(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: at, mouseButton: .left))
            }
            await Task.wait(for: .milliseconds(150))
            hid(CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: to, mouseButton: .left))
        case ("smart", 2):
            send(cgEvent(n[0], n[1], in: window) { $0.type = Self.gestureType; $0.setIntegerValueField(Self.gestureSubtype, value: 22) })
        case ("swipe", 4):
            // 先过全屏页的翻页（`scrollGate`，同它的本地事件监听），没接下的交给开始时指针下的视图（同系统：一次滑动不换人接）。
            // 窗口不派发合成的滚动、滚动视图也不接挂在窗口上的、从它的内容视图一路传上来的合成滚动（它们按触控板上的手指认一次滑动）：
            // 直接交给那里的滚动视图一份不挂窗口的同样的滚动
            var target: NSView?
            let steps = Self.frames / 2
            for i in 0...steps + 1 {
                let phase: Int64 = i == 0 ? 1 : i == steps + 1 ? 4 : 2
                let dx = phase == 2 ? n[2] / Double(steps) : 0, dy = phase == 2 ? n[3] / Double(steps) : 0
                guard let event = scroll(n[0], n[1], in: window, phase: phase, dx: dx, dy: dy) else { break }
                let gated = scrollGate?(event)
                if gated != true {
                    target = target ?? window.contentView?.superview?.hitTest(event.locationInWindow).map { $0.enclosingScrollView ?? $0 }
                    scroll(n[0], n[1], in: window, phase: phase, dx: dx, dy: dy, detached: true).map { target?.scrollWheel(with: $0) }
                }
                await Task.wait(for: Self.frame)
            }
        default: return false
        }
        return true
    }

    private static var measuring: (label: String, frames: FrameRecorder, instructions: Double)?

    private static func measure(_ label: String?, in window: NSWindow) {
        if let label, let view = window.contentView {
            let frames = FrameRecorder()
            frames.start(in: view)
            measuring = (label, frames, instructionsMillions())
            return
        }
        guard let (label, frames, instructions) = measuring else { return }
        measuring = nil
        let hitches = frames.stop()
        NSLog("%@", jsonLine("PREVIEW-MEASURE \(label)", [
            "hitches": hitches.count, "worstMs": hitches.worstMs, "instructionsM": (instructionsMillions() - instructions).rounded(),
        ]))
    }

    private static let frames = 30
    private static let frame = Duration.milliseconds(16)
    private static let hidFrame = Duration.microseconds(8333)
}
#endif
