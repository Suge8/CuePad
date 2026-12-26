#if os(macOS) && DEBUG
import AppKit

/// 造 `DebugGestures+Mac` 要发的事件，与发出去的几条路：进本进程的事件队列、直接交给那一点的视图、在 HID 层发给窗口服务器。
extension DebugScene {
    static let gestureType = CGEventType(rawValue: 29)!
    static let gestureSubtype = CGEventField(rawValue: 110)!
    private static let gesturePhase = CGEventField(rawValue: 132)!
    private static let magnification = CGEventField(rawValue: 113)!

    static func queue(_ event: NSEvent?) {
        if let event { NSApp.postEvent(event, atStart: false) }
    }

    /// 捏合与智能缩放直接交给那一点的视图：窗口派发手势要认触控板上的手指，合成的没有。
    static func send(_ event: NSEvent?) {
        guard let event, let view = event.window?.contentView?.superview?.hitTest(event.locationInWindow) else { return }
        if event.type == .magnify { view.magnify(with: event) } else { view.smartMagnify(with: event) }
    }

    static func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double, in window: NSWindow, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: window.frame.height - y), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
    }

    static func magnify(_ x: Double, _ y: Double, in window: NSWindow, phase: Int64, by amount: Double) -> NSEvent? {
        cgEvent(x, y, in: window) { event in
            event.type = gestureType
            event.setIntegerValueField(gestureSubtype, value: 8)
            event.setIntegerValueField(gesturePhase, value: phase)
            event.setDoubleValueField(magnification, value: amount)
        }
    }

    static func scroll(_ x: Double, _ y: Double, in window: NSWindow, phase: Int64, dx: Double, dy: Double, detached: Bool = false) -> NSEvent? {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
        else { return nil }
        if detached { placeDetached(event, x, y, in: window) } else { place(event, x, y, in: window) }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
        return NSEvent(cgEvent: event)
    }

    static func cgEvent(_ x: Double, _ y: Double, in window: NSWindow, _ configure: (CGEvent) -> Void) -> NSEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        configure(event)
        place(event, x, y, in: window)
        return NSEvent(cgEvent: event)
    }

    /// 事件属于这扇窗、落在窗口里这一点（左上为原点）。窗口里的位置只有私有的 `CGEventSetWindowLocation` 设得了（只用在调试构建）：
    /// 公开的只有全局位置，挂上窗口号（51）后 `locationInWindow` 不再从它换算。
    private static func place(_ event: CGEvent, _ x: Double, _ y: Double, in window: NSWindow) {
        let screen = window.convertPoint(toScreen: NSPoint(x: x, y: window.frame.height - y))
        event.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
        event.setIntegerValueField(windowNumber, value: Int64(window.windowNumber))
        setWindowLocation?(event, CGPoint(x: x, y: y))
        // 合成的事件时刻是 0：滚动视图按相邻几下的时刻算速度
        event.timestamp = CGEventTimestamp(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    }

    /// 不挂窗口的事件，`locationInWindow` 就是屏幕坐标（主屏左下为原点）：让它等于窗口里这一点。
    private static func placeDetached(_ event: CGEvent, _ x: Double, _ y: Double, in window: NSWindow) {
        event.location = CGPoint(x: x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - (window.frame.height - y))
        event.timestamp = CGEventTimestamp(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
    }

    private static let windowNumber = CGEventField(rawValue: 51)!

    static func global(_ x: Double, _ y: Double, in window: NSWindow) -> CGPoint {
        let screen = window.convertPoint(toScreen: NSPoint(x: x, y: window.frame.height - y))
        return CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - screen.y)
    }

    static func hid(_ event: CGEvent?) { event?.post(tap: .cghidEventTap) }

    static func deliver(_ event: CGEvent?, _ x: Double, _ y: Double, in window: NSWindow, hid: Bool) {
        guard let event else { return }
        if hid { return self.hid(event) }
        place(event, x, y, in: window)
        queue(NSEvent(cgEvent: event))
    }

    static func gesture(_ at: CGPoint, phase: Int64, by amount: Double) -> CGEvent? {
        guard let event = CGEvent(source: nil) else { return nil }
        event.type = gestureType
        event.location = at
        event.setIntegerValueField(gestureSubtype, value: 8)
        event.setIntegerValueField(gesturePhase, value: phase)
        event.setDoubleValueField(magnification, value: amount)
        return event
    }

    static func wheel(_ at: CGPoint, phase: Int64, momentum: Int64, dx: Double, dy: Double) -> CGEvent? {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
        else { return nil }
        event.location = at
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
        return event
    }
    private static let setWindowLocation = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation")
        .map { unsafeBitCast($0, to: (@convention(c) (CGEvent, CGPoint) -> Void).self) }

    static func key(_ name: String, in window: NSWindow) {
        let (code, character, flags): (UInt16, Int, NSEvent.ModifierFlags) = switch name {
        case "left": (123, NSLeftArrowFunctionKey, [.function, .numericPad])
        case "right": (124, NSRightArrowFunctionKey, [.function, .numericPad])
        case "esc": (53, 0x1B, [])
        default: (49, 0x20, [])
        }
        let text = String(Character(UnicodeScalar(character)!))
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            queue(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
        }
    }
}
#endif
