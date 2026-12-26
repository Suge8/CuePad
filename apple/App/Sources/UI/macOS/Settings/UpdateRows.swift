#if os(macOS)
import SwiftUI

/// 设置的"更新"：第一行是手上这一版和更新到了哪一步，行尾一颗钮就是下一步（`UpdateService.act`，与侧栏底下的更新钮同一颗）。
/// 开着自动更新时，翻到这一页就看一眼更新源；菜单里的"检查更新…"也开到这里。
struct UpdateRows: View {
    static let group = "updates"

    @Environment(AppServices.self) private var services
    @PageActive private var pageActive

    var body: some View {
        @Bindable var updates = services.updates
        let state = updates.state, mine: LocalizedStringResource = .verbatim("CuePad \(AppServices.version)")
        if !updates.isAvailable {
            SettingRow(title: mine, status: Dotted(String(localized: "自己编译的版本，不会自动更新"))) { EmptyView() }
        } else {
            if let version = state.version, let notes = version.notes {
                SettingRow(title: mine, tone: tone(state), busy: state.busy, status: line(state)) { step(state) } help: {
                    SettingBubble(title: "\(version.name) 改了什么", width: 400) { ReleaseNotes(text: notes) }
                }
            } else {
                SettingRow(title: mine, tone: tone(state), busy: state.busy, status: line(state)) { step(state) }
            }
            SettingRow(title: "自动更新") {
                Toggle("自动更新", isOn: $updates.automatic).labelsHidden()
            } help: {
                SettingBubble(title: "自动更新") {
                    Text(verbatim: String(localized: "有新版就在后台下好，退出 CuePad 时装上；想马上用就点「重启更新」，工作中的会话不会断"))
                }
            }
            .onChange(of: pageActive, initial: true) { if pageActive, updates.automatic { updates.check() } }
        }
    }

    @ViewBuilder private func step(_ state: UpdateService.State) -> some View {
        if let step = state.step {
            Button(step) { services.updates.act() }
                .buttonStyle(ControlButtonStyle(kind: state.version == nil ? .secondary : .primary, size: .compact))
                .disabled(state.busy)
        }
    }

    private func tone(_ state: UpdateService.State) -> StatusTone {
        switch state {
        case .unreachable, .failed: .failure
        case .available, .ready, .waiting: .notice
        case .idle, .checking, .latest, .downloading, .preparing: .calm
        }
    }

    private func line(_ state: UpdateService.State) -> Dotted {
        let detail: String? = switch state {
        case .unreachable(let reason), .failed(_, let reason, _): reason
        case .waiting: String(localized: "它们空下来就自动重启更新")
        default: state.version?.name
        }
        return Dotted(String(localized: state.title), detail)
    }
}

/// 更新源里带着的更新说明：几条改动，长了在气泡里滚。
private struct ReleaseNotes: View {
    let text: String

    var body: some View {
        ScrollView {
            Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 320)
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
