import SwiftUI

/// 系统的"减弱动态效果"，全 App 只这一处问；界面经 `Motion.reduced` 读。设置一变，读过它的视图跟着重算。
@Observable final class ReduceMotion {
    static let shared = ReduceMotion()
    private var system: Bool
    /// 验收时当作开着（`debugAccessibility`），不碰系统设置。
    @ObservationIgnored var forced = false

    var isOn: Bool { system || forced }

    private init() {
        system = Self.current
        #if os(macOS)
        let changes = NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
        #else
        let changes = NotificationCenter.default.notifications(named: UIAccessibility.reduceMotionStatusDidChangeNotification)
        #endif
        Task { for await _ in changes { system = Self.current } }
    }

    private static var current: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }
}
