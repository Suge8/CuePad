#if os(macOS)
import SwiftUI

struct CommandLineToolRow: View {
    @Environment(AppServices.self) private var services
    @State private var error: String?
    @State private var copied = false

    private var tool: CommandLineToolInstaller { services.commandLineTool }

    var body: some View {
        let (tone, status) = describe
        SettingRow(title: "cuepad 命令", tone: tone, status: status) {
            if error == nil {
                if tool.state == .stale {
                    Button("修复") { apply(true) }.settingAction()
                } else if tool.state == .installed, tool.pathIncludesLinkDirectory == false {
                    Button(copied ? "已复制" : "复制命令") {
                        Clipboard.copy(tool.pathExport)
                        copied = true
                    }
                    .settingAction()
                    .help("把这一行加进 shell 配置：\(tool.pathExport)")
                }
            }
            Toggle("cuepad 命令", isOn: Binding(get: { tool.state == .installed }, set: { apply($0) }))
                .labelsHidden()
                .toggleStyle(.brandSwitch)
                .disabled(!canToggle)
        } help: {
            SettingBubble(title: "cuepad 命令") {
                Text(verbatim: String(localized: "在 \(tool.linkDirectoryDisplay) 建一个指向 App 内命令行工具的 cuepad 链接，不需要管理员权限"))
            }
        }
        .task { await tool.refresh() }
    }

    private var canToggle: Bool {
        switch tool.state {
        case .unavailable, .blocked: false
        case .notInstalled, .installed, .stale: true
        }
    }

    private var describe: (StatusTone, Dotted?) {
        if let error { return (.failure, Dotted(error)) }
        switch tool.state {
        case .notInstalled: return (.calm, nil)
        case .unavailable: return (.calm, Dotted(String(localized: "这个构建里没有命令行工具")))
        case .stale: return (.notice, Dotted(String(localized: "App 移动过，链接失效了")))
        case .blocked(let link?):
            return (.failure, Dotted(String(localized: "\(tool.linkDirectoryDisplay)/cuepad 已有一个指向 \(link) 的链接，没有覆盖")))
        case .blocked(nil): return (.failure, Dotted(String(localized: "\(tool.linkDirectoryDisplay)/cuepad 已有一个文件，没有覆盖")))
        case .installed:
            return switch tool.pathIncludesLinkDirectory {
            case true?: (.calm, Dotted("\(tool.linkDirectoryDisplay)/cuepad"))
            case false?: (.notice, Dotted(String(localized: "\(tool.linkDirectoryDisplay) 不在 PATH 里")))
            case nil: (.notice, Dotted(String(localized: "没能读取 shell 的 PATH，请确认 \(tool.linkDirectoryDisplay) 在其中")))
            }
        }
    }

    private func apply(_ install: Bool) {
        error = nil
        Task {
            do {
                if install { try await tool.install() } else { try await tool.uninstall() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
#endif
