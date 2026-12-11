import SwiftUI

/// 诊断：最近一次崩溃或卡住、把最近日志发到 Mac（手机与 iPad，连着 iCloud 时）、启动时出的问题；都没有时这一组不出现。
struct DiagnosticRows: View {
    @Environment(AppServices.self) private var services

    static func shown(_ services: AppServices) -> Bool {
        services.diagnostics.latest != nil || canSend(services) || !services.startupIssues.isEmpty
    }

    private static func canSend(_ services: AppServices) -> Bool {
        #if os(iOS)
        services.diagnostics.canSend
        #else
        false
        #endif
    }

    var body: some View {
        if let report = services.diagnostics.latest { CrashRow(report: report) }
        #if os(iOS)
        if services.diagnostics.canSend { SendLogsRow() }
        #endif
        ForEach(services.startupIssues) { IssueRow(issue: $0) }
    }
}

/// 后台停了的一块：那句人话是名字，原始错误进问号气泡，发给开发者时能整段复制。
private struct IssueRow: View {
    let issue: AppServices.StartupIssue
    @Environment(AppServices.self) private var services

    var body: some View {
        if let detail = issue.detail {
            SettingRow(title: .verbatim(issue.text), tone: .failure, titleIsState: true) { retry } help: {
                SettingBubble(title: "详情") {
                    Text(detail).font(Typography.caption.monospaced()).alwaysSelectable()
                }
            }
        } else {
            SettingRow(title: .verbatim(issue.text), tone: .failure, titleIsState: true) { retry }
        }
    }

    @ViewBuilder private var retry: some View {
        if issue.restart != nil { Button("重试") { services.restart(issue) }.settingAction() }
    }
}

private struct CrashRow: View {
    let report: CrashReport
    @State private var showing = BubbleSwitch(open: DebugHooks.args.crashSheet)
    #if os(iOS)
    @State private var sheet = DebugHooks.args.crashSheet
    #endif

    var body: some View {
        SettingRow(
            title: report.kind.label, tone: .failure,
            status: Dotted(report.date.formatted(date: .abbreviated, time: .shortened))
        ) {
            #if os(macOS)
            Button("查看") { showing.toggle() }
                .settingAction()
                .bubble($showing) { CrashReportView(report: report) }
            #else
            Button("查看") { sheet = true }
                .settingAction()
                .panel(isPresented: $sheet) { CrashReportView(report: report) }
            #endif
        }
    }
}

#if os(iOS)
private struct SendLogsRow: View {
    @Environment(AppServices.self) private var services
    @State private var phase = Phase.idle

    private enum Phase: Equatable {
        case idle, sending
        case sent(Date)
        case pending
        case failed(String)
    }

    private static let note: LocalizedStringResource = "只有 CuePad 最近 15 分钟的日志，标成私密的内容系统已打码。经你自己的 iCloud 送到你的 Mac（~/Library/Logs/CuePad），不经别人。"

    private var status: Dotted? {
        switch phase {
        case .idle: nil
        case .sending: Dotted(String(localized: "正在发送…"))
        case .sent(let at): Dotted(String(localized: "已发出 \(at.formatted(date: .omitted, time: .shortened))"))
        case .pending: Dotted(String(localized: "已存下，连上 iCloud 后自动发出"))
        case .failed(let reason): Dotted(String(localized: "没发出去：\(reason)"))
        }
    }

    private var tone: StatusTone {
        if case .failed = phase { .failure } else { .calm }
    }

    var body: some View {
        SettingRow(
            title: "把最近日志发到 Mac", tone: tone, busy: phase == .sending, status: status
        ) {
            Button("发送", action: send).settingAction().disabled(phase == .sending)
        } help: {
            SettingBubble(title: "把最近日志发到 Mac") { Text(verbatim: String(localized: Self.note)) }
        }
    }

    private func send() {
        phase = .sending
        Task {
            do {
                try await services.diagnostics.sendRecentLogs()
                phase = .sent(.now)
            } catch is Diagnostics.Queued {
                phase = .pending
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
#endif
