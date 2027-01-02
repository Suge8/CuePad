import SwiftUI

/// 这扇窗口在不在人眼前（手机、iPad 由 `AppWindow` 照场景的回调记；Mac 一直是 active，看不看得见走 `PageActivity`）。
/// 不读 SwiftUI 的 `scenePhase`：那是环境里的一个值，它一变，整棵图凡是读环境的（每段字、每颗钮、每块平台视图）都重新核对一遍，回前台变两次就是两遍。
/// 这里环境里放的是这个对象，从头到尾不换，变了只叫醒真读它的那几处。
@Observable final class WindowPhase {
    var now: ScenePhase

    init(_ now: ScenePhase) { self.now = now }

    fileprivate static let shown = WindowPhase(.active)
}

extension EnvironmentValues {
    @Entry var windowPhase = WindowPhase.shown
}
