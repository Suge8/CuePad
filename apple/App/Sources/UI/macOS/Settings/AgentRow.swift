#if os(macOS)
import CueBridge
import CueStore
import SwiftUI

struct AgentRows: View {
    var body: some View {
        ForEach(AgentKind.allCases) { AgentRow(kind: $0) }
    }
}

struct AgentRow: View {
    let kind: AgentKind
    @Environment(AppServices.self) private var services
    @State private var outcome: Outcome?

    private enum Outcome: Equatable {
        case failed(String)
    }

    var body: some View {
        let status = services.agents.status(kind)
        let (tone, line) = describe(status)

        SettingRow(title: .verbatim(kind.name), icon: kind.mark.image, tone: tone, busy: installing, status: line, help: help) {
            Toggle(kind.name, isOn: Binding(get: { services.isConnected(kind) }, set: apply))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!(status.map(canToggle) ?? false))
        } fix: {
            if let installingSince {
                InstallClock(since: installingSince)
            } else if let status, Self.needsSetup(status) {
                if let prerequisite = status.lacking {
                    Link("去官网", destination: prerequisite.site).settingFix().accessibilityLabel("\(prerequisite.name) 官网")
                } else {
                    Button(kind.facts.upgrades(status.presence) ? "升级" : "安装", action: install).settingFix()
                }
            }
        }
        .task { await services.agents.detect(kind) }
    }

    private func canToggle(_ status: AgentStatus) -> Bool {
        services.agents.integration.touches(kind) && (status.isAvailable || services.isConnected(kind))
    }

    private static func needsSetup(_ status: AgentStatus) -> Bool {
        switch status.presence {
        case .found, .unresponsive: false
        case .tooOld, .notFound: true
        }
    }

    private var installingSince: Date? { if case .installing(let since) = services.agents.jobs[kind] { since } else { nil } }
    private var installing: Bool { installingSince != nil }

    private func describe(_ status: AgentStatus?) -> (StatusTone, Dotted?) {
        if case .failed(let message) = outcome { return (.failure, Dotted(message)) }
        if installing { return (.calm, Dotted(AgentLine.installing)) }
        if let status, Self.needsSetup(status) {
            if case .failed(let why) = services.agents.jobs[kind] { return (.failure, Dotted(AgentLine.notInstalled(why))) }
            if let prerequisite = status.lacking { return (.notice, Dotted(AgentLine.needs(prerequisite))) }
        }
        return AgentLine.of(kind, status, connected: services.isConnected(kind), touches: services.agents.integration.touches(kind))
    }

    private var help: LocalizedStringResource {
        let name = kind.name
        let lines = [
            kind.readsAllSessions
                ? String(localized: "接入后，这台 Mac 上的 \(name) 会话记录都能在 CuePad 里翻看，终端里开的也在；对其中一个发话，CuePad 在后台接着它。")
                : kind == .dsh ? String(localized: "CuePad 里只有它在后台开过的 \(name) 会话，网页与桌面版里开的不会出现。")
                : String(localized: "CuePad 里只有它在后台开过的 \(name) 会话，终端里开的不会出现。"),
            String(localized: "不接入也能让 CuePad 在后台开 \(name) 会话。"),
            String(localized: "CuePad 开的会话都知道用 cuepad 把页面、文档和截图发到你手机上看。"),
            kind == .codex ? String(localized: "Codex 在沙箱里跑命令，写入 CuePad 时会请你批准。") : nil,
            kind == .opencode ? String(localized: "会话直连 OpenCode 的后台服务，不用另装。") : nil,
            services.agents.status(kind).map { String(localized: "安装、升级在后台运行官方命令：\(kind.facts.installCommand($0.presence))") },
        ]
        return "\(lines.compactMap { $0 }.joined(separator: "\n"))"
    }

    private func apply(_ on: Bool) {
        outcome = nil
        if on { services.connectAgents([kind]) } else { services.disconnectAgent(kind) }
    }

    private func install() {
        outcome = nil
        let services = services, kind = kind
        Task {
            do { try await services.installAgent(kind) } catch { outcome = .failed(error.localizedDescription) }
        }
    }
}

/// 官方安装脚本不报进度（装一家要几分钟）：给一只走着的表，看得出没卡住。
struct InstallClock: View {
    let since: Date
    @Environment(\.palette) private var palette

    var body: some View {
        Text(since, style: .timer).font(Typography.secondary).foregroundStyle(palette.ink2).accessibilityHidden(true)
    }
}

enum AgentLine {
    static var installing: String { String(localized: "安装中，可能要几分钟") }
    static func notInstalled(_ why: String) -> String { String(localized: "没装上：\(why)") }

    static func needs(_ prerequisite: InstallPrerequisite) -> String {
        let version = "\(prerequisite.minimum.major).\(prerequisite.minimum.minor)"
        return String(localized: "需要 \(prerequisite.name) \(version) 以上")
    }

    static func of(_ kind: AgentKind, _ status: AgentStatus?, connected: Bool, touches: Bool) -> (StatusTone, Dotted?) {
        guard let status else { return (.calm, Dotted(String(localized: "检测中…"))) }
        guard touches else { return (.calm, Dotted(String(localized: "正式版在用，先用 \(kind.facts.homeVariable) 指定目录"))) }
        switch status.presence {
        case .tooOld(let version) where kind == .opencode: return (.notice, Dotted(String(localized: "需要 OpenCode 2，现在是 \(version.description)")))
        case .tooOld(let version): return (.notice, Dotted(String(localized: "\(version.description) 太旧，需要 \(kind.facts.minimumVersion.map(\.description) ?? "") 或更新")))
        case .unresponsive: return (.notice, Dotted(String(localized: "找到了，但问版本没有回应，稍后再看")))
        case .notFound: return (.calm, Dotted(String(localized: "没有检测到")))
        case .found(let version) where connected: return (.calm, Dotted(String(localized: "已接入"), version.map { "\(kind.name) \($0)" }))
        case .found: return (.calm, kind.readsAllSessions ? Dotted(String(localized: "读进它的会话记录")) : nil)
        }
    }
}

extension AgentKind {
    var readsAllSessions: Bool { self != .opencode && self != .dsh }
}

#endif
