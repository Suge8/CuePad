#if os(macOS)
import AppKit
import CueStore
import SwiftUI

/// 卸载前用：一下移除 CuePad 往这台 Mac 里装的东西（`AppServices.installed`）。资料库、附件与日志归"删除全部数据"。
struct FootprintRow: View {
    @Environment(AppServices.self) private var services
    @State private var failure: String?
    @State private var checked = 0

    var body: some View {
        let installed = { _ = checked; return services.installed }()
        SettingRow(title: "移除 CuePad 装的东西", tone: failure == nil ? .calm : .failure, status: status(installed)) {
            Button("移除", action: remove).settingAction().disabled(installed.isEmpty)
        } help: {
            SettingBubble(title: "移除 CuePad 装的东西", width: 400) {
                Text(verbatim: String(localized: "CuePad 往系统里装的只有 cuepad 命令（\(UserHome.shown(services.commandLineTool.link.path))）与登录项；各家 Agent 的配置它不改"))
                Text(verbatim: String(localized: "资料库、附件与日志用「我的数据」里的「删除全部数据」删。之后把 CuePad 拖进废纸篓即可"))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in checked += 1 }
    }

    private func status(_ installed: [AppServices.Installed]) -> Dotted? {
        if let failure { return Dotted(failure) }
        return installed.isEmpty ? Dotted(String(localized: "什么都没装")) : Dotted(installed.map(\.name).formatted(.list(type: .and)))
    }

    private func remove() {
        failure = nil
        Task {
            do { try await services.removeInstalled() } catch { failure = error.localizedDescription }
            checked += 1
        }
    }
}
#endif
