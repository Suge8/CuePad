import CueStore
import SwiftUI

struct RailHoverTool: View {
    let title: LocalizedStringResource
    let icon: Icon
    let action: () -> Void
    @Environment(\.palette) private var palette

    init(_ title: LocalizedStringResource, _ icon: Icon, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) { Image(icon).font(Glyph.small).foregroundStyle(palette.ink2) }
            .buttonStyle(ControlButtonStyle(kind: .icon, size: .inline))
            .help(Text(title))
            .accessibilityLabel(Text(title))
    }

    static var overhang: CGFloat { (ControlSize.inline.height - Glyph.rowSize) / 2 }
}

enum RailInput {
    /// 触屏没有悬停：Mac 上悬停才出的钮，在这里要么常驻、要么收进展开后的行里。
    #if os(iOS)
    static let touch = true
    #else
    static let touch = false
    #endif
}

/// 动作只认这一个项目（`RailSessions.projectRow`），不参与比较：同 `SessionRailCell`。
struct RailProjectRow: View, Equatable {
    let project: Project
    let running: Int
    let selected: Bool
    let open: Bool
    let show: () -> Void
    let toggle: () -> Void
    let start: () -> Void
    @State private var hovering = false
    @Environment(\.palette) private var palette

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.project == b.project && a.running == b.running && a.selected == b.selected && a.open == b.open
    }

    var body: some View {
        Button(action: show) {
            RailLine {
                ProjectGlyph(project: project, size: Glyph.railProject).opacity(RailInput.touch || !hovering ? 1 : 0)
            } rest: {
                Text(verbatim: project.shownName).font(selected ? Typography.bodyBold : Typography.body).foregroundStyle(palette.ink).lineLimit(1)
                Spacer(minLength: Spacing.item)
                if running > 0 {
                    HStack(spacing: Spacing.glyph) {
                        StateDot(shown: SessionShown(status: .working(.thinking)), side: Glyph.railMark)
                        Text(running, format: .number).font(Typography.railNote).foregroundStyle(palette.ink3)
                    }
                    .opacity(RailInput.touch || !hovering ? 1 : 0)
                }
                if RailInput.touch { Color.clear.frame(width: ControlSize.inline.height - RailHoverTool.overhang) }
            }
        }
        .buttonStyle(RowStyle(selected: selected))
        .contextMenu { ProjectActions(project: project) }
        .help(running > 0 ? Text("\(running) 工作中") : Text(verbatim: project.shownName))
        .accessibilityLabel(Text(verbatim: project.shownName))
        .accessibilityValue(running > 0 ? Text(running, format: .number) : Text(verbatim: ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay(alignment: .leading) {
            if !RailInput.touch { fold(.inline).opacity(hovering ? 1 : 0).offset(x: (Chrome.icon - ControlSize.inline.height) / 2) }
        }
        .overlay(alignment: .trailing) {
            // 触屏（iPad 的会话条、手机的侧栏）没有悬停，行尾常驻的只留展开那一颗；开新会话是展开后的一行（`RailProjectSessions`），也在长按菜单里。
            // 它接手指的那一块有整行高（`ControlSize.regular`）：紧挨着"点整行进项目"，小了一点偏就进了项目。
            // 箭头的右沿落在行尾那条线上（时间、个数止的那条）：它比行尾那一格的图形窄，摆在格子正中的话右沿缩进去两点
            if RailInput.touch {
                fold(.regular).offset(x: RailHoverTool.overhang + (ControlSize.regular.height - ControlSize.inline.height) / 2 + (Glyph.rowSize - Glyph.chevronSize) / 2)
            } else {
                RailHoverTool("新会话", .add, action: start).opacity(hovering ? 1 : 0).offset(x: RailHoverTool.overhang)
            }
        }
        .onHover { hovering = $0 }
        #if os(macOS)
        .presetHover($hovering)
        #endif
        .animation(Motion.fade, value: hovering)
    }

    private func fold(_ size: ControlSize) -> some View {
        Button(action: toggle) {
            Chevron(.forward).foregroundStyle(palette.ink2).rotationEffect(.degrees(open ? 90 : 0))
        }
        .buttonStyle(ControlButtonStyle(kind: .icon, size: size))
        .help(open ? Text("收起") : Text("展开"))
        .accessibilityLabel(open ? Text("收起") : Text("展开"))
        .accessibilityValue(Text(verbatim: project.shownName))
    }
}

struct RailProjectSessions: View {
    let project: UUID
    let waiting: Set<String>
    let marked: Set<String>
    let open: (SessionState, SessionRailCell.Opening) -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var data: RailProjectData?
    @State private var extra = 0

    private static let cap = 5
    private static let step = 10

    private struct Reading: Equatable {
        let project: UUID
        let limit: Int
        let moment: Speech.Moment
    }

    var body: some View {
        let list = data?.list
        let item = { (value: SessionListItem) in SessionRailRows.Item(value, pulse: workspace.pulse(of: value), wait: nil, at: services.speech) }
        let live = ((list?.pinned ?? []) + (list?.now ?? [])).map(item)
        let shown = RailTaskRow.rows(live: live, ended: (list?.ended ?? []).map(item), waiting: waiting, cap: Self.cap, extra: extra)
        let hidden = (list?.endedTotal ?? 0) - shown.endedUsed
        let motion = Motion.spatial(Motion.nudge, reduceMotion: reduceMotion)
        VStack(spacing: Spacing.hair) {
            VStack(spacing: Spacing.hair) {
                ForEach(shown.rows) { row in
                    RailTaskLine(row: row, progress: row.task.flatMap { data?.steps[$0] }, marked: marked, open: open)
                        .transition(Motion.appear(reduceMotion: reduceMotion))
                }
            }
            .mask { Rectangle().padding(.horizontal, -RowMetrics.bleed) }
            // Mac 悬停行尾有加号，这一行只在项目底下空着时出；触屏没有悬停，一直在
            if list != nil, RailInput.touch || shown.rows.isEmpty && hidden == 0 { fold(.add, Text("新会话")) { workspace.openNewSession(in: project) } }
            if hidden > 0 { fold(.expand, Text("更早的会话"), count: hidden) { withAnimation(motion) { extra += Self.step } } }
            if extra > 0 { fold(.collapse, Text("收起")) { withAnimation(motion) { extra = 0 } } }
        }
        .overlay(alignment: .leading) { RailThread(x: Chrome.icon / 2) }
        // 触屏上每个展开的项目底下都有"新会话"那一行，一行接一行分不出哪里换了项目：展开的这一组后面空一档
        .padding(.bottom, RailInput.touch ? Spacing.item : 0)
        .transition(Motion.spatial(.modifier(active: RailCurtain(open: false), identity: RailCurtain(open: true)).combined(with: .opacity), reduceMotion: reduceMotion))
        .observing(services.store, id: Reading(project: project, limit: Self.cap + extra, moment: services.speech), into: $data, animation: motion, onError: workspace.fail) {
            [project, limit = Self.cap + extra, moment = services.speech] store in
            try RailProjectData.read(project: project, limit: limit, at: moment, from: store)
        }
    }

    private func fold(_ icon: Icon, _ title: Text, count: Int? = nil, action: @escaping () -> Void) -> some View {
        RailFold(icon: icon, title: title, count: count, action: action)
            .padding(.leading, SessionRailCell.indent)
            .transition(.asymmetric(insertion: Motion.appear(reduceMotion: reduceMotion), removal: .identity))
    }
}

/// 项目底下列的会话（`SessionListData`）与其中各件任务做到第几步。
nonisolated struct RailProjectData: Equatable, Sendable {
    var list: SessionListData
    var steps: [UUID: TaskProgress]

    static func read(project: UUID, limit: Int, at moment: Speech.Moment, from store: isolated CueStore) throws -> Self {
        let list = try SessionListData.read(text: "", project: project, historyLimit: limit, at: moment, from: store)
        let tasks = Set((list.pinned + list.now).compactMap(\.task?.id))
        return Self(list: list, steps: tasks.isEmpty ? [:] : try store.subtaskProgress(of: tasks))
    }
}

/// 项目底下的一行（`RailTaskLine`）是什么：一件任务，或一条没有任务的会话。
/// 一件任务此刻只有一条会话活着时是那一条；两条以上是一组，子行是活着的那几条（等你的也在里面，顶上那张卡只是它的一部分），按开出来的先后；
/// 活着的全在顶上等你时这里不再列；都结束了是最近结束的那条。
struct RailTaskRow: Identifiable, Equatable {
    let id: String
    let items: [SessionRailRows.Item]

    var grouped: Bool { items.count > 1 }
    var task: UUID? { items[0].task?.id }

    /// 活着的会话合成的行，按第一次出现的次序。
    static func rows(live: [SessionRailRows.Item], waiting: Set<String>) -> [RailTaskRow] {
        var order: [String] = [], byKey: [String: [SessionRailRows.Item]] = [:]
        for item in live {
            if byKey[item.key] == nil { order.append(item.key) }
            byKey[item.key, default: []].append(item)
        }
        return order.compactMap { key in
            let all = byKey[key]!
            let alive = all.filter { !$0.ended }
            if alive.isEmpty { return RailTaskRow(id: key, items: [all[0]]) }
            if alive.allSatisfy({ waiting.contains($0.id) }) { return nil }
            return RailTaskRow(id: key, items: alive.sorted { ($0.session.createdAt, $0.id) < ($1.session.createdAt, $1.id) })
        }
    }

    /// 活着的那些行，再用最近结束的补到 `cap` 行，点过"更早的会话"再多 `extra` 行：已经有行的任务、补过的任务，它结束的会话不再另起一行。
    /// `endedUsed` 是结束的会话里看过的条数（补上的与并进已有行的），"更早的会话"数剩下的。
    static func rows(live: [SessionRailRows.Item], ended: [SessionRailRows.Item], waiting: Set<String>, cap: Int, extra: Int) -> (rows: [RailTaskRow], endedUsed: Int) {
        var rows = rows(live: live, waiting: waiting)
        let room = max(0, cap - rows.count) + extra
        var taken = Set(live.map(\.key)), added = 0, used = 0
        for item in ended {
            guard added < room else { break }
            used += 1
            guard taken.insert(item.key).inserted else { continue }
            rows.append(RailTaskRow(id: item.key, items: [item]))
            added += 1
        }
        return (rows, used)
    }
}

/// 项目底下的一行：一件任务只有一条会话活着时就是那条会话的一行（点了进它）；两条以上时同一处长成一组：
/// 组头是任务名与做到第几步（不是按钮、不收放），下面每条会话一行写步骤名。回到一条时这一组原地收回成一行。
private struct RailTaskLine: View {
    let row: RailTaskRow
    let progress: TaskProgress?
    let marked: Set<String>
    let open: (SessionState, SessionRailCell.Opening) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Spacing.hair) {
            // 组头与那一行叠在同一处换：名字原地不动，只换行首的记号与行尾
            ZStack {
                if row.grouped {
                    RailTaskHead(items: row.items, progress: progress).transition(.opacity)
                } else {
                    SessionRailCell(item: row.items[0], selected: marked.contains(row.items[0].id), open: open).transition(.opacity)
                }
            }
            if row.grouped {
                VStack(spacing: Spacing.hair) {
                    ForEach(row.items) { item in
                        SessionRailCell(item: item, selected: marked.contains(item.id), step: true, open: open)
                            .padding(.leading, RailTaskHead.childIndent)
                            .transition(Motion.appear(reduceMotion: reduceMotion))
                    }
                }
                .overlay(alignment: .leading) { RailThread(x: RailTaskHead.thread) }
                .transition(Motion.spatial(.modifier(active: RailCurtain(open: false), identity: RailCurtain(open: true)).combined(with: .opacity), reduceMotion: reduceMotion))
            }
        }
    }
}

/// 一组的组头：同那一行一样的字、一样的位置（`SessionRailCell`），行首是其中有一条在跑的记号，行尾是这件任务做完了几步。
private struct RailTaskHead: View {
    let items: [SessionRailRows.Item]
    let progress: TaskProgress?
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 子行的连线在组头行首记号的正中，子行从连线往里同项目底下的行一样缩进（线、一小截空、行底伸出的那一圈）。
    static let thread = SessionRailCell.indent + SessionRailCell.mark / 2
    static let childIndent = thread + Spacing.tight + RowMetrics.bleed - SessionRailCell.indent

    var body: some View {
        RailLine(leadWidth: SessionRailCell.mark) {
            let running = items.first { $0.wait == nil && $0.pulse.isRunning }
            ZStack {
                if let running { StateDot(shown: running.shown, side: SessionRailCell.mark).transition(Motion.pop(reduceMotion: reduceMotion)) }
            }
            .animation(Motion.fade, value: running == nil)
        } rest: {
            Text(verbatim: items[0].name.title).foregroundStyle(palette.ink).lineLimit(1).font(Typography.railChild)
            Spacer(minLength: Spacing.item)
            if let progress { Text(verbatim: "\(progress.done)/\(progress.total)").font(Typography.railNote).foregroundStyle(palette.ink3).fixedSize() }
        }
        .padding(.leading, SessionRailCell.indent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: items[0].name.title))
        .accessibilityValue(progress.map { Text("子任务 \($0.done)/\($0.total)") } ?? Text(verbatim: ""))
        .accessibilityAddTraits(.isHeader)
    }
}

/// 一组底下的那条竖线：挂在上一级行首图形的正中。
private struct RailThread: View {
    let x: CGFloat
    @Environment(\.palette) private var palette

    var body: some View {
        Capsule().fill(palette.hair).frame(width: 1).padding(.leading, x).padding(.vertical, Spacing.tight)
    }
}

/// 一组长开、收回：从上沿往下露出、往上收进去（遮罩从上沿缩放），左右多留出行底伸出的那一圈。
private struct RailCurtain: ViewModifier {
    let open: Bool

    func body(content: Content) -> some View {
        content.mask { Rectangle().padding(.horizontal, -RowMetrics.bleed).scaleEffect(y: open ? 1 : 0, anchor: .top) }
    }
}

/// 会话条里收着一截的那一行（更早的会话、其余等你的、收起）：小字，行尾是收着几个。
struct RailFold: View {
    let icon: Icon
    let title: Text
    var count: Int?
    /// 行首图标那一列的宽：项目底下的那几行同会话的记号一列，顶层的同项目图标一列。
    var lead = SessionRailCell.mark
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            RailLine(leadWidth: lead) {
                Image(icon).font(Glyph.at(SessionRailCell.mark))
            } rest: {
                title.lineLimit(1)
                Spacer(minLength: Spacing.item)
                if let count { Text(count, format: .number) }
            }
            .font(Typography.railNote).foregroundStyle(palette.ink3)
        }
        .buttonStyle(RowStyle())
    }
}
