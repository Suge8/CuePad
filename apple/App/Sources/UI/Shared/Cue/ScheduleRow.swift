import CueStore
import SwiftUI

/// 一条定时：几点、做什么、哪天做。
struct ScheduleRow: View {
    let item: CueScheduled
    /// 挂在哪件任务上
    let task: String?
    let leading: RowAction
    let trailing: RowAction
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let line = item.line, late = item.last.flatMap { $0.late ? ScheduleText.missed($0) : nil }
        let note = Dotted(ScheduleText.days(line), ScheduleText.overdue(line), task.map { String(localized: "开工「\($0)」") }, late)
        let meta = Dotted(ScheduleText.time(line), note.visible)
        content(line, note)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, ScheduleMetrics.inset)
            .padding(.vertical, ScheduleMetrics.vertical)
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(line.text)
            .accessibilityValue(meta.spoken)
            #if os(iOS)
            // 长按抬起的预览与左右滑时露出的缝是这一行的快照：没有底色时抬起来是透明的一条。形状要写明：不写时 iOS 26 按所在容器取同心圆角
            .background(palette.desk, in: .rect)
            .contentShape(.contextMenuPreview, .rect(cornerRadius: Radius.card))
            .contextMenu { menu(meta) }
            .rowSwipes(RowSwipes(leading: [leading], trailing: [trailing]))
            #else
            .hoverReveal(.bottomTrailing) { ScheduleHoverActions(actions: [leading, trailing]) }
            .row()
            .contextMenu { menu(meta) }
            .accessibilityActions { RowActionButtons(actions: actions, place: .spoken) }
            #endif
    }

    private var actions: [RowAction] { [.copy(item.line.text, workspace), leading, trailing] }

    private func menu(_ meta: Dotted) -> some View {
        Section(meta.visible) { RowActionButtons(actions: actions, place: .menu) }.menuIcons()
    }

    private func content(_ line: CueMemoryLine, _ note: Dotted) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
            ZStack(alignment: .leading) {
                ForEach([10, 22], id: \.self) { Text(verbatim: ScheduleText.clock(hour: $0, minute: 58)).hidden() }
                Text(verbatim: ScheduleText.time(line)).foregroundStyle(palette.ink)
            }
            .font(ScheduleMetrics.time)
            VStack(alignment: .leading, spacing: Spacing.hair) {
                Text(verbatim: line.text).font(Typography.body).foregroundStyle(palette.ink)
                Text(unwidowed: note).font(Typography.meta).foregroundStyle(palette.ink3)
            }
        }
    }
}

#if os(macOS)
private struct ScheduleHoverActions: View {
    let actions: [RowAction]
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.hair) {
            ForEach(actions.keyed, id: \.key) { item in
                Button(action: item.action.run) {
                    Label(item.action.title, icon: item.action.icon).labelStyle(.iconOnly)
                        .font(Typography.metaBold)
                        .foregroundStyle(item.action.tone == .destructive ? palette.failure : palette.ink2)
                        .frame(width: ControlSize.target, height: ControlSize.target)
                        .pressFace(.circle)
                }
                .buttonStyle(PressStyle(.button))
                .help(item.action.title)
            }
        }
        .padding(.leading, Spacing.tight)
    }
}
#endif

enum ScheduleMetrics {
    #if os(macOS)
    static let time = Typography.bodyStrong
    static let top: CGFloat = 48
    static let margin = Spacing.panel
    static let inset: CGFloat = 0
    static let vertical: CGFloat = 7
    static let field: CGFloat = 44
    static let fieldBottom = Spacing.block
    #else
    static let time = Typography.title
    static let margin = Spacing.tight
    static let inset = Spacing.inset
    static let vertical: CGFloat = 9
    static let field: CGFloat = 50
    static let fieldBottom = Spacing.item
    #endif
}
