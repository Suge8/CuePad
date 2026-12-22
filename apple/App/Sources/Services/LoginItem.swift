#if os(macOS)
import Foundation
import ServiceManagement

/// 登录时打开：走 `SMAppService.mainApp`，CuePad 不另装启动代理。按 bundle id 记，本机构建登记的是它自己（`.dev`，见 Signing.xcconfig），登录时起来的就是那份调试构建，所以不碰真实世界时（`LibraryLocation.touchesRealWorld`）不碰它。
/// 装与删都在这里（设置里的开关、"移除装的东西"）。
enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static let changed = Notification.Name("CuePadLoginItemChanged")

    static func set(_ on: Bool) throws {
        defer { NotificationCenter.default.post(name: changed, object: nil) }
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    static var installed: Bool { [.enabled, .requiresApproval].contains(status) }
}
#endif
