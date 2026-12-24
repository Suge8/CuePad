import CueStore
import CueSync
import SwiftUI

struct SyncRows: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        SyncRow()
        if services.syncing.state.filesOverQuota {
            SettingRow(title: "附件", tone: .notice, status: Dotted(FileStatus.overQuota)) { EmptyView() }
        }
        if !services.syncing.conflicts.isEmpty { ConflictsRow() }
    }
}

private struct SyncRow: View {
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @State private var choices = SyncChoices()
    @State private var decision = BubbleSwitch()
    @State private var issues = BubbleSwitch()
    @State private var confirmErase = false

    private enum Fix { case decide, openSettings, issues }

    var body: some View {
        let shown = ShownSync(services), summary = shown.summary
        SettingRow(title: .verbatim(title(summary)), tone: tone(summary), busy: shown.busy, status: status(summary), titleIsState: true) {
            switch fix {
            case .decide:
                Button("处理…") { decision.toggle() }
                    .settingAction()
                    .bubble($decision) { decisionBubble(summary) }
            case .openSettings:
                Button(SyncSummary.settingsTitle) { openURL(SyncSummary.settings) }.settingAction()
            case .issues:
                Button("查看") { issues.toggle() }
                    .settingAction()
                    .bubble($issues) { issuesBubble }
            case nil:
                EmptyView()
            }
            if services.syncing.canSyncNow {
                Button("立即同步") { Task { await services.syncing.syncNow() } }
                    .settingAction()
                    .disabled(services.syncing.isSyncingNow)
            }
        }
        .animation(Motion.fade, value: shown)
    }

    private var fix: Fix? {
        switch services.syncing.state.status {
        case .needsDecision: .decide
        case .noAccount: .openSettings
        default: services.syncing.state.issues.isEmpty ? nil : .issues
        }
    }

    private func tone(_ summary: SyncSummary) -> StatusTone {
        choices.failure != nil || !services.syncing.state.issues.isEmpty ? .failure : summary.tone
    }

    /// 组标题已是"iCloud 同步"，行名直接写现状。
    private func title(_ summary: SyncSummary) -> String {
        if fix == .issues { return String(localized: "\(summary.title)，\(services.syncing.state.issues.count) 条记录没能同步") }
        if summary == .syncing, let fraction = services.syncing.state.catchUpProgress { return String(localized: "正在同步 \(SyncPercent.text(fraction))") }
        return summary.title
    }

    private func status(_ summary: SyncSummary) -> Dotted? {
        (choices.failure ?? summary.detail).map { Dotted($0) }
    }

    /// 丢掉本机的那一条就地确认：气泡里换成后果与确认钮，不另弹框。
    @ViewBuilder private func decisionBubble(_ summary: SyncSummary) -> some View {
        if case .needsDecision(let kind) = services.syncing.state.status {
            let (upload, erase, warning, confirm) = SyncChoices.choices(for: kind)
            SettingBubble(title: confirmErase ? .verbatim(confirm) : "同步已暂停") {
                if confirmErase {
                    Text(verbatim: warning)
                    HStack(spacing: Spacing.item) {
                        Spacer()
                        Button("取消") { confirmErase = false }.buttonStyle(ControlButtonStyle(size: .compact))
                        Button(role: .destructive) {
                            decision.open = false
                            confirmErase = false
                            choices.resolve(.eraseLocal, services)
                        } label: { Text(verbatim: confirm) }
                        .buttonStyle(ControlButtonStyle(kind: .primary, size: .compact))
                    }
                } else {
                    if let detail = summary.detail { Text(detail) }
                    choice(upload, primary: true) {
                        decision.open = false
                        choices.resolve(.uploadLocal, services)
                    }
                    choice(erase, destructive: true) { confirmErase = true }
                }
            }
            .disabled(choices.working || services.libraryWork != nil)
            .onDisappear { confirmErase = false }
        }
    }

    private func choice(
        _ choice: SyncChoices.Choice, primary: Bool = false, destructive: Bool = false, action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            Button(action: action) { Text(choice.title).foregroundStyle(destructive ? palette.failure : primary ? palette.onAction : palette.ink) }
                .buttonStyle(ControlButtonStyle(kind: primary ? .primary : .secondary, size: .compact))
            Text(choice.consequence).font(Typography.meta).foregroundStyle(palette.ink3).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var issuesBubble: some View {
        SettingBubble(title: "\(services.syncing.state.issues.count) 条记录没能同步", width: 400) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.group) {
                    ForEach(Array(services.syncing.state.issues.enumerated()), id: \.offset) { _, issue in
                        VStack(alignment: .leading, spacing: Spacing.hair) {
                            Text(issue.text).font(Typography.meta).foregroundStyle(palette.ink).fixedSize(horizontal: false, vertical: true)
                            if let detail = issue.detail {
                                DisclosureGroup("详情") {
                                    Text(detail).font(Typography.meta.monospaced()).alwaysSelectable()
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .font(Typography.meta).foregroundStyle(palette.ink3)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 有冲突副本时的那一行，开到两个版本选一份的那一页（`ConflictsScreen`）。
private struct ConflictsRow: View {
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace

    var body: some View {
        SettingRow(
            title: "同步冲突", tone: .notice,
            status: Dotted(String(localized: "\(services.syncing.conflicts.count) 条灵感或任务有两个版本"))
        ) {
            Button("选一份…") { workspace.push(.conflicts) }.settingAction()
        }
    }
}
