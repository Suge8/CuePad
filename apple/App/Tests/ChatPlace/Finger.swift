#if os(iOS)
import Testing
import UIKit
@testable import CuePad

/// 一根真手指：事件从系统收触摸的那个口子进来，按住、甩出去的惯性、系统手势都是真的。程序滚的没有惯性，也不算他动手。
struct Finger {
    let window: UIWindow
    private static let hid = HID()

    func tap(_ point: CGPoint, for time: Duration = .milliseconds(50)) async {
        press(point)
        try? await Task.sleep(for: time)
        send(.up, point)
    }

    /// 划过去，到头就松手，快的带着惯性；给了 `held` 就停在那里做完它再松手，没有惯性
    func swipe(from start: CGPoint, to end: CGPoint, over time: Duration, held: (() async throws -> Void)? = nil) async rethrows {
        press(start)
        let began = ContinuousClock.now
        while true {
            await NextFrame.wait()
            let part = min(1, (ContinuousClock.now - began) / time)
            send(.move, CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part))
            if part == 1 { break }
        }
        defer { send(.up, end) }
        try await held?()
        // 停住的手指也在微微地动。一点不动的系统不收，松手时还照停住之前的快慢算惯性
        for step in 0..<(held == nil ? 0 : 8) {
            await NextFrame.wait()
            send(.move, CGPoint(x: end.x, y: end.y + (step.isMultiple(of: 2) ? 0.5 : 0)))
        }
    }

    /// 一起跑着的别的用例也摆着窗：叠着的几扇里，触摸落在最上面那扇
    private func press(_ point: CGPoint) {
        if !window.isKeyWindow { window.makeKeyAndVisible() }
        send(.down, point)
    }

    private enum Phase { case down, move, up }

    private func send(_ phase: Phase, _ point: CGPoint) {
        guard let hid = Self.hid else {
            Issue.record("这版系统里没有造触摸的那几个函数")
            return
        }
        // 按下、抬起：碰没碰着变了；挪动：位置变了
        let mask: UInt32 = phase == .move ? 1 << 2 | 1 << 6 : 1 << 1 | 1 << 5, touching = phase != .up, now = mach_absolute_time()
        let hand = hid.hand(nil, now, 3, 0, 0, mask, 0, 0, 0, 0, 0, 0, false, touching, 0).takeRetainedValue()
        let finger = hid.finger(nil, now, 2, 2, mask, point.x, point.y, 0, 0, 0, touching, touching, 0).takeRetainedValue()
        hid.integer(hand, 0xB0019, 1)  // 触摸屏上的，不是外接触控板
        hid.append(hand, finger, 0)
        hid.aim(hand, window.value(forKey: "contextId") as? UInt32 ?? 0, false, false, nil, 0, 0)
        UIApplication.shared.perform(NSSelectorFromString("_enqueueHIDEvent:"), with: hand)
    }

    private struct HID {
        typealias Event = Unmanaged<AnyObject>
        let hand: @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, UInt32, UInt32, UInt32, Double, Double, Double, Double, Double, Bool, Bool, UInt32) -> Event
        let finger: @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, UInt32, Double, Double, Double, Double, Double, Bool, Bool, UInt32) -> Event
        let integer: @convention(c) (AnyObject, UInt32, Int) -> Void
        let append: @convention(c) (AnyObject, AnyObject, UInt32) -> Void
        let aim: @convention(c) (AnyObject, UInt32, Bool, Bool, CFString?, Double, Float) -> Void

        init?() {
            guard let io = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
                  let back = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_NOW),
                  let hand = dlsym(io, "IOHIDEventCreateDigitizerEvent"), let finger = dlsym(io, "IOHIDEventCreateDigitizerFingerEvent"),
                  let integer = dlsym(io, "IOHIDEventSetIntegerValue"), let append = dlsym(io, "IOHIDEventAppendEvent"),
                  let aim = dlsym(back, "BKSHIDEventSetDigitizerInfo") else { return nil }
            self.hand = unsafeBitCast(hand, to: type(of: self.hand))
            self.finger = unsafeBitCast(finger, to: type(of: self.finger))
            self.integer = unsafeBitCast(integer, to: type(of: self.integer))
            self.append = unsafeBitCast(append, to: type(of: self.append))
            self.aim = unsafeBitCast(aim, to: type(of: self.aim))
        }
    }
}
#endif
