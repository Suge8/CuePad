import CueStore
import SwiftUI

/// 顶上那个大数：最要紧的一段有几件（`TaskBoard.lead`）；右边是别的几段各几件，不用往下滚就知道全局。
struct BoardHeadline: View {
    let board: TaskBoard
    @Environment(\.palette) private var palette
    @Environment(\.boardMetrics) private var metrics
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if let lead = board.lead {
            VStack(alignment: .leading, spacing: Spacing.item) {
                HStack(alignment: .lastTextBaseline, spacing: Spacing.item) {
                    count(lead).font(Typography.great).frame(height: Typography.greatHeight, alignment: .leadingLastTextBaseline)
                    Text(lead.counted).font(Typography.heading)
                    Spacer(minLength: Spacing.item)
                    // 不许压：压的时候先没的是数，剩下几个字不知道在说什么
                    others(lead).fixedSize()
                }
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                if let off = board.unreachable(at: workspace.services.speech) {
                    DottedLines(off).font(Typography.secondary).foregroundStyle(palette.ink3).transition(.opacity)
                }
            }
            // 宽屏的页头只有一颗钮那么高，大数离它远一点；手机的页头自己留了
            .padding(.top, workspace.layout == .wide ? Spacing.part : 0).padding(.bottom, metrics.compact ? Spacing.item : Spacing.block)
        }
    }

    @ViewBuilder private func others(_ lead: TaskBoard.Column) -> some View {
        let others = [TaskBoard.Column.advancing, .done].filter { $0 != lead && board.count($0) > 0 }
        if metrics.compact {
            HStack(alignment: .lastTextBaseline, spacing: Spacing.group) {
                ForEach(others) { column in
                    VStack(spacing: 0) {
                        count(column).font(Typography.title)
                        name(column).font(Typography.meta)
                    }
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.part) {
                ForEach(others) { column in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.tight) {
                        count(column).font(Typography.quotaNumber)
                        name(column).font(Typography.secondary)
                    }
                }
            }
        }
    }

    private func name(_ column: TaskBoard.Column) -> some View { Text(column.shown).foregroundStyle(palette.ink2) }

    private func count(_ column: TaskBoard.Column) -> some View {
        let count = board.count(column)
        return Text(count, format: .number).counting(count).foregroundStyle(column.countInk(palette))
    }
}

/// 一段的名字。
struct BoardSectionTitle<Tools: View>: View {
    let column: TaskBoard.Column
    var count: Int?
    @ViewBuilder var tools: Tools
    @Environment(\.palette) private var palette
    @Environment(\.boardMetrics) private var metrics

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
            Text(column.shown).font(Typography.title).foregroundStyle(palette.ink)
            if let count { Text(count, format: .number).counting(count).font(Typography.secondaryBold).foregroundStyle(palette.ink3) }
            Spacer(minLength: Spacing.item)
            tools
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isHeader)
        .padding(.top, metrics.compact ? Spacing.block : Spacing.section).padding(.bottom, Spacing.tight)
    }
}

extension BoardSectionTitle where Tools == EmptyView {
    init(column: TaskBoard.Column, count: Int? = nil) { self.init(column: column, count: count) { EmptyView() } }
}

extension TaskBoard.Column {
    /// 看板上这一段叫什么：做完的那一段只列今天的。
    var shown: String { self == .done ? String(localized: "今天做完") : title }

    /// 接在大数后面的那几个字。
    fileprivate var counted: String {
        switch self {
        case .waiting: String(localized: "件等你")
        case .advancing: String(localized: "件进行中")
        case .todo: String(localized: "件待办")
        case .done: String(localized: "件今天做完")
        }
    }

    func countInk(_ palette: Palette) -> Color {
        switch self {
        case .advancing: palette.signature
        case .waiting: palette.waiting
        case .done: palette.replied
        case .todo: palette.ink3
        }
    }
}

/// 加一件：看板上只有这一处。
struct BoardAdd: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        Menu {
            Button(LocalizedStringResource("添加任务", table: "Menu"), icon: .task) { workspace.openNewTask() }
            Button(LocalizedStringResource("新会话", table: "Menu"), icon: .session) { workspace.openNewSession(in: workspace.scopedProject) }
        } label: {
            Label("添加", icon: .add)
        }
        .menuIndicator(.hidden)
        .accessibilityLabel("添加")
    }
}

extension Workspace {
    func openNewSession(in project: UUID? = nil) {
        newSession = SessionStart(project: project ?? currentProject)
    }
}
