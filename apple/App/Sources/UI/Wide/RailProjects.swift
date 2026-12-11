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
                        BoardLaneMark(column: .advancing, size: Glyph.railMark)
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
    @State private var list: SessionListData?
    @State private var extra = 0

    private static let cap = 5
    private static let step = 10

    private struct Reading: Equatable {
        let project: UUID
        let limit: Int
        let moment: Speech.Moment
    }

    var body: some View {
        let live = ((list?.pinned ?? []) + (list?.now ?? [])).filter { !waiting.contains($0.state.sessionID) }
        let ended = (list?.ended ?? []).prefix(max(0, Self.cap - live.count) + extra)
        let hidden = (list?.endedTotal ?? 0) - ended.count
        let items = (live + ended).map { item in
            let pulse = workspace.pulse(of: item), session = pulse.session ?? item.state
            return SessionRailRows.Item(session: session, name: item.task?.title.nonEmpty ?? session.title, task: item.task, pulse: pulse, wait: nil)
        }
        let motion = Motion.spatial(Motion.nudge, reduceMotion: reduceMotion)
        VStack(spacing: Spacing.hair) {
            VStack(spacing: Spacing.hair) {
                ForEach(items) { item in
                    SessionRailCell(item: item, selected: marked.contains(item.id), compact: true, open: open)
                        .transition(Motion.appear(reduceMotion: reduceMotion))
                }
            }
            .mask { Rectangle().padding(.horizontal, -RowMetrics.bleed) }
            // Mac 悬停行尾有加号，这一行只在项目底下空着时出；触屏没有悬停，一直在
            if list != nil, RailInput.touch || items.isEmpty && hidden == 0 { fold(.add, Text("新会话")) { workspace.openNewSession(in: project) } }
            if hidden > 0 { fold(.expand, Text("更早的会话"), count: hidden) { withAnimation(motion) { extra += Self.step } } }
            if extra > 0 { fold(.collapse, Text("收起")) { withAnimation(motion) { extra = 0 } } }
        }
        .overlay(alignment: .leading) {
            Capsule().fill(palette.hair).frame(width: 1).padding(.leading, Chrome.icon / 2).padding(.vertical, Spacing.tight)
        }
        // 触屏上每个展开的项目底下都有"新会话"那一行，一行接一行分不出哪里换了项目：展开的这一组后面空一档
        .padding(.bottom, RailInput.touch ? Spacing.item : 0)
        .transition(Motion.spatial(.modifier(active: Curtain(open: false), identity: Curtain(open: true)).combined(with: .opacity), reduceMotion: reduceMotion))
        .observing(services.store, id: Reading(project: project, limit: Self.cap + extra, moment: services.speech), into: $list, animation: motion, onError: workspace.fail) {
            [project, limit = Self.cap + extra, moment = services.speech] store in
            try SessionListData.read(text: "", project: project, historyLimit: limit, at: moment, from: store)
        }
    }

    private struct Curtain: ViewModifier {
        let open: Bool

        func body(content: Content) -> some View {
            content.mask { Rectangle().padding(.horizontal, -RowMetrics.bleed).scaleEffect(y: open ? 1 : 0, anchor: .top) }
        }
    }

    private func fold(_ icon: Icon, _ title: Text, count: Int? = nil, action: @escaping () -> Void) -> some View {
        RailFold(icon: icon, title: title, count: count, action: action)
            .padding(.leading, SessionRailCell.indent)
            .transition(.asymmetric(insertion: Motion.appear(reduceMotion: reduceMotion), removal: .identity))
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
