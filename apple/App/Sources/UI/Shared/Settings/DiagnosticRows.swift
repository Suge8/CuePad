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

/// 后台停了的一块：那句人话是名字，原始错误进「详情」，发给开发者时能整段复制。
private struct IssueRow: View {
    let issue: AppServices.StartupIssue
    @Environment(AppServices.self) private var services

    var body: some View {
        SettingRow(title: .verbatim(issue.text), tone: .failure, titleIsState: true) {
            if let detail = issue.detail { SettingDetails(text: detail) }
            retry
        }
    }

    @ViewBuilder private var retry: some View {
        if issue.restart != nil { Button("重试") { services.restart(issue) }.settingAction() }
    }
}

private struct CrashRow: View {
    let report: CrashReport
    @State private var showing = BubbleSwitch(open: DebugHooks.crashSheet)
    #if os(iOS)
    @State private var sheet = DebugHooks.crashSheet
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

    private var status: Dotted? {
        switch phase {
        case .idle: nil
        case .sending: Dotted(String(localized: "正在发送…"))
        case .sent(let at): Dotted(String(localized: "已发送 \(at.formatted(date: .omitted, time: .shortened))"))
        case .pending: Dotted(String(localized: "已保存，连接 iCloud 后自动发送"))
        case .failed(let reason): Dotted(String(localized: "发送失败：\(reason)"))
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
