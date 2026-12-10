import CueStore
import SwiftUI

/// 两个版本选一份（三端同一页）：设置里的同步冲突、冲突副本卡上的“两个版本”都开到这里。
/// Mac 与 iPad 宽屏的栏头是 `WideColumnHead`，手机是推入页。
struct ConflictsScreen: View {
    @Environment(AppServices.self) private var services
    @State private var choices = SyncChoices()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.section) {
                if let failure = choices.failure {
                    Label { Text(failure).font(Typography.meta) } icon: { FailureMark() }
                }
                if services.syncing.conflicts.isEmpty {
                    EmptyState(mascot: .clean, title: "没有待处理的冲突")
                        .padding(.top, Spacing.vacant)
                }
                ForEach(services.syncing.conflicts, id: \.copy.id) { ConflictPair(conflict: $0, choices: choices) }
            }
            .padding(Spacing.block)
            .animation(Motion.fade, value: services.syncing.conflicts.map(\.copy.id))
        }
        #if os(iOS)
        .floatingHeader("两个版本", detail: services.syncing.conflicts.isEmpty ? nil : Dotted(String(localized: "\(services.syncing.conflicts.count) 处")))
        #else
        .safeAreaPadding(.top, Bars.contentGap)
        .underGlass()
        #endif
    }
}

private struct ConflictPair: View {
    let conflict: CardConflict
    let choices: SyncChoices
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            Text(conflict.original.title)
                .font(Typography.bodyStrong).foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Spacing.group) { versions }
                VStack(spacing: Spacing.group) { versions }
            }
        }
    }

    @ViewBuilder private var versions: some View {
        ForEach(conflict.versions, content: version)
    }

    private func version(_ version: ConflictVersion) -> some View {
        VStack(alignment: .leading, spacing: Spacing.item) {
            Text(Dotted(version.label, DateLabel.short(version.card.modifiedAt))).font(Typography.captionBold).foregroundStyle(palette.ink3)
            Text(Outgoing.text(of: version.card)).font(Typography.secondary).foregroundStyle(palette.ink2)
                .lineLimit(12).frame(maxWidth: .infinity, alignment: .leading)
            Button(SyncChoices.keep) { choices.keep(version.keep, of: conflict, services) }
                .buttonStyle(.bordered)
                .disabled(choices.working)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(Spacing.group)
        .frame(minWidth: 280, maxWidth: .infinity, alignment: .topLeading)
        .paper()
        .accessibilityElement(children: .contain)
    }
}
