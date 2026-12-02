import CueStore
import CueSync
import SwiftUI

struct SyncRows: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        SyncRow()
        if services.syncing.state.filesOverQuota {
            SettingRow(title: "附件", icon: Image(.syncPaused), tone: .notice, status: Dotted(FileStatus.overQuota)) { EmptyView() }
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
        SettingRow(
            title: "iCloud 同步", icon: Image(summary.icon), tone: tone(summary), busy: shown.busy, status: status(summary),
            note: summary.detail.map { Dotted($0) }
        ) {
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
        .confirmsErase($confirmErase, choices: choices, services: services)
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

    private func status(_ summary: SyncSummary) -> Dotted {
        if let failure = choices.failure { return Dotted(failure) }
        if fix == .issues { return Dotted(String(localized: "\(summary.title)，\(services.syncing.state.issues.count) 条记录没能同步")) }
        return Dotted(summary.title)
    }

    private func decisionBubble(_ summary: SyncSummary) -> some View {
        SettingBubble(title: "同步已暂停") {
            if let detail = summary.detail { Text(detail) }
            choice(SyncChoices.upload, primary: true) {
                decision.open = false
                choices.resolve(.uploadLocal, services)
            }
            choice(SyncChoices.erase, destructive: true) {
                decision.open = false
                confirmErase = true
            }
        }
        .disabled(choices.working)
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
                                    Text(detail).font(Typography.meta.monospaced()).textSelection(.enabled)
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

/// 两个版本选一份：Mac 在气泡里选，手机与 iPad 推入一页（`ConflictsScreen`）并排看两份。
private struct ConflictsRow: View {
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @State private var showing = BubbleSwitch()
    @State private var choices = SyncChoices()

    var body: some View {
        SettingRow(
            title: "同步冲突", icon: Image(.conflict), tone: .notice,
            status: Dotted(String(localized: "\(services.syncing.conflicts.count) 条灵感或任务有两个版本"))
        ) {
            #if os(macOS)
            Button("选一份…") { showing.toggle() }
                .settingAction()
                .bubble($showing) { versions }
            #else
            Button("选一份…") { workspace.push(.conflicts) }.settingAction()
            #endif
        }
    }

    #if os(macOS)
    private var versions: some View {
        SettingBubble(title: "选一份保留", width: 420) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.block) {
                    ForEach(services.syncing.conflicts, id: \.copy.id) { conflict in
                        VStack(alignment: .leading, spacing: Spacing.item) {
                            Text(conflict.original.title).font(Typography.bodyStrong).foregroundStyle(palette.ink)
                            ForEach(conflict.versions) { version($0, of: conflict) }
                        }
                    }
                }
            }
            .frame(maxHeight: 480)
            .fixedSize(horizontal: false, vertical: true)
            if let failure = choices.failure { Text(failure).font(Typography.meta).foregroundStyle(palette.failure) }
        }
    }

    private func version(_ version: ConflictVersion, of conflict: CardConflict) -> some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            HStack {
                Text(Dotted(version.label, DateLabel.short(version.card.modifiedAt))).font(Typography.metaBold).foregroundStyle(palette.ink3)
                Spacer()
                Button(SyncChoices.keep) { choices.keep(version.keep, of: conflict, services) }
                    .settingAction()
                    .disabled(choices.working)
            }
            Text(Outgoing.text(of: version.card)).font(Typography.secondary).foregroundStyle(palette.ink2)
                .lineLimit(6).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Spacing.item)
        .paper(cornerRadius: Radius.block)
    }
    #endif
}
