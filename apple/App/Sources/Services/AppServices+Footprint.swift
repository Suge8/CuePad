#if os(macOS)
import Foundation

/// 设置里"移除装在这台 Mac 上的东西"（卸载前用）。CuePad 往系统里装的只有两样，装与删都在它们自己那里：
/// 命令行链接（`CommandLineToolInstaller`）与登录项（`LoginItem`）。各家 Agent 的配置目录 CuePad 不写——托管的会话启动时用参数带上桥扩展
/// （`PiRuntime`），大脑的配置放在用完即删的临时目录——没有要删的。资料库、附件与日志归"删除全部数据"（`eraseAllData`）。
extension AppServices {
    enum Installed: CaseIterable {
        case commandLineTool, loginItem

        var name: String {
            switch self {
            case .commandLineTool: String(localized: "终端命令 cuepad")
            case .loginItem: String(localized: "登录项")
            }
        }
    }

    /// 此刻装着的（链接失效了的也算：它还在磁盘上）。
    var installed: [Installed] {
        Installed.allCases.filter { piece in
            switch piece {
            case .commandLineTool: [.installed, .stale].contains(commandLineTool.state)
            case .loginItem: location.touchesRealWorld && LoginItem.installed
            }
        }
    }

    func removeInstalled() async throws {
        try await commandLineTool.uninstall()
        if location.touchesRealWorld, LoginItem.installed { try LoginItem.set(false) }
    }
}
#endif
