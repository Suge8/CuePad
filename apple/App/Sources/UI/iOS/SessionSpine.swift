#if os(iOS)
import CueStore
import SwiftUI

/// 手机 Cue 页左缘的会话条：收着是一颗胶囊里的一列记号，按住滑着选、松手打开；轻点（或指针移上来）展开成列表，点外面收起。
struct SessionSpine: View {
    let rows: SessionRailRows
    let open: (SessionState) -> Void
    @Environment(\.palette) private var palette
    @PageActive private var active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var pitch: CGFloat = 26
    @ScaledMetric(relativeTo: .body) private var tall: CGFloat = 48
    @ScaledMetric(relativeTo: .body) private var short: CGFloat = 32
    @State private var phase = DebugHooks.spineOpen ? Phase.pinned : .shut
    @State private var under: Item.ID?
    @State private var pressed: Date?
    @State private var position = ScrollPosition()
    @State private var scrubbed: CGFloat = 0

    typealias Item = SessionRailRows.Item
    private enum Phase { case shut, scrubbing, pinned, hovering }

    private static let width: CGFloat = 34
    /// 它贴着屏的左沿占的宽：Cue 页的对话让出这么多（`CuePage`）。
    static let reach = Spacing.tight + width
    private static let panel: CGFloat = 300
    private static let column = width - 2 * Chrome.pad
    private static let tapTime: TimeInterval = 0.3
    private static let tapSlop: CGFloat = 10

    private var expanded: Bool { phase != .shut }
    private var browsing: Bool { phase == .pinned || phase == .hovering }

    var body: some View {
        GeometryReader { band in
            let full = plan(band.size, expanded: true)
            let shown = expanded ? full : plan(band.size, expanded: false)
            ZStack(alignment: .leading) {
                if phase == .pinned {
                    Color.clear.contentShape(.rect).ignoresSafeArea().onTapGesture { collapse() }
                        .readerHidden(true)
                }
                if shown.count > 0 { index(shown, full: full).padding(.leading, Spacing.tight) }
            }
            .frame(width: band.size.width, height: band.size.height, alignment: .leading)
        }
        .animation(Motion.spatial(Motion.travel, reduceMotion: reduceMotion), value: expanded)
        .sensoryFeedback(.selection, trigger: under) { _, new in new != nil }
        .onChange(of: active) { _, active in if !active { collapse() } }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func plan(_ band: CGSize, expanded: Bool) -> Plan {
        Plan([rows.waiting, rows.advancing], band: band, expanded: expanded, pitch: pitch, tall: tall, short: short)
    }

    private func index(_ plan: Plan, full: Plan) -> some View {
        let shape = RoundedRectangle(cornerRadius: expanded ? Radius.sheet : Self.width / 2, style: .continuous)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(plan.groups.indices, id: \.self) { index in
                    if plan.splits(before: index) { Color.clear.frame(height: Plan.split) }
                    ForEach(plan.groups[index]) { row($0, plan) }
                }
                if !plan.hidden.isEmpty {
                    Text(verbatim: "+\(plan.hidden.count)")
                        .font(Typography.caption2Bold)
                        .foregroundStyle(palette.ink2)
                        .frame(width: Self.column, height: plan.rowHeight)
                        .background { ForEach(plan.hidden, id: \.self) { Color.clear.relaySpot(session: $0, row: .rail) } }
                        .readerHidden(true)
                }
            }
            .padding(Chrome.pad)
            .padding(.vertical, Spacing.tight)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(UnitPoint(x: 0, y: phase == .scrubbing ? scrubbed : 0), for: .sizeChanges)
        .scrollDisabled(!browsing)
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        // 放不下、要滚着看的列表当场排成另一种摆法，只有玻璃在长、在收：跟着一起动的话，滚动位置从头滑过去，几百行在零点几秒里飞过
        .transaction { if full.content > full.height { $0.animation = nil } }
        .frame(width: plan.width, height: plan.height, alignment: .leading)
        // 面板里的空白接住轻点、什么也不做：只有形状没有手势的地方，轻点会穿过去落到下面的内容上（实测）
        .background { if browsing { Color.clear.contentShape(.rect).onTapGesture {}.readerHidden(true) } }
        .clipShape(shape)
        .rowContainer(shape)
        .glass(in: shape)
        // 收着时只有一指宽：按住的地方往两侧各外扩一截，到手指点得准的宽（看得见的不变）
        .contentShape(expanded ? AnyShape(shape) : AnyShape(Rectangle().inset(by: -max(0, ControlSize.target - plan.width) / 2)))
        .onHover(perform: hover)
        .gesture(scrub(full, from: plan), isEnabled: !browsing)
        .overlay {
            if !expanded {
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel("会话")
                    .accessibilityValue(Text(full.count, format: .number))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { phase = .pinned }
            }
        }
        .background {
            if expanded { Button("收起", action: collapse).keyboardShortcut(.cancelAction).hidden() }
        }
        .accessibilityAction(.escape) { collapse() }
    }

    private func row(_ item: Item, _ plan: Plan) -> some View {
        Button { pick(item) } label: {
            HStack(spacing: 0) {
                StateDot(shown: item.shown).relaySpot(session: item.id, row: .rail).frame(width: Self.column)
                if expanded {
                    words(item, twoLines: plan.rowHeight >= tall - Spacing.tight)
                        .padding(.trailing, Spacing.item)
                        .frame(width: plan.width - Self.column - 2 * Chrome.pad, alignment: .leading)
                        .transition(Motion.appear(reduceMotion: reduceMotion))
                }
            }
            .frame(height: plan.rowHeight, alignment: .leading)
        }
        .buttonStyle(RowStyle(selected: under == item.id, cell: true))
        .allowsHitTesting(browsing)
        // 收着时这一行不进读屏，换成什么都没有：藏起（readerHidden）的话，记号在动的那几行照样被列出来（模拟器无障碍树实测）
        .accessibilityRepresentation {
            if expanded {
                Button(Dotted(item.name.title, item.name.step).spoken) { pick(item) }
                    .accessibilityValue(Dotted(item.shown.label, line(item)).spoken)
            }
        }
        .transition(Motion.appear(reduceMotion: reduceMotion))
    }

    private func words(_ item: Item, twoLines: Bool) -> some View {
        let name = Text(name: item.name.title, step: item.name.step, font: Typography.caption, ink: palette.ink3).font(Typography.secondaryBold)
            .foregroundStyle(item.resting ? palette.ink2 : palette.ink)
        let said = line(item).map { Text(verbatim: $0).font(Typography.caption).foregroundStyle(palette.ink3) }
        return Group {
            if twoLines {
                VStack(alignment: .leading, spacing: Spacing.hair) { name; said }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) { name.layoutPriority(1); FlooredWidth(floor: 80) { said } }
            }
        }
        .lineLimit(1)
        .padding(.leading, Spacing.tight)
    }

    private func line(_ item: Item) -> String? { item.wait == nil ? item.doing : item.ask ?? item.doing }

    private func scrub(_ plan: Plan, from shut: Plan) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                guard phase != .shut else {
                    pressed = .now
                    scrubbed = shut.fraction(finger: drag.location.y)
                    phase = .scrubbing
                    return
                }
                let offset = plan.offset(finger: drag.location.y)
                position.scrollTo(y: offset)
                under = plan.item(at: drag.location, offset: offset)?.id
            }
            .onEnded { drag in
                let tap = Date.now.timeIntervalSince(pressed ?? .now) < Self.tapTime
                    && hypot(drag.translation.width, drag.translation.height) < Self.tapSlop
                if tap {
                    under = nil
                    phase = .pinned
                } else if let item = plan.item(at: drag.location, offset: plan.offset(finger: drag.location.y)) {
                    pick(item)
                } else {
                    collapse()
                }
            }
    }

    private func hover(_ inside: Bool) {
        if inside, phase == .shut {
            phase = .hovering
        } else if !inside, phase == .hovering {
            collapse()
        }
    }

    private func pick(_ item: Item) {
        open(item.session)
        collapse()
    }

    private func collapse() {
        under = nil
        phase = .shut
    }

    private struct Plan {
        let groups: [[Item]]
        let hidden: [Item.ID]
        let count: Int
        let rowHeight: CGFloat
        let width: CGFloat
        let height: CGFloat
        let content: CGFloat
        static let split = Spacing.group
        private static let edge = Chrome.pad + Spacing.tight

        init(_ all: [[Item]], band: CGSize, expanded: Bool, pitch: CGFloat, tall: CGFloat, short: CGFloat) {
            count = all.reduce(0) { $0 + $1.count }
            let splits = CGFloat(max(0, all.count { !$0.isEmpty } - 1)) * Self.split
            let room = band.height - 2 * Self.edge - (expanded ? 2 * Spacing.item : 0) - splits
            let row = expanded ? min(tall, max(short, room / CGFloat(max(count, 1)))) : pitch
            let fits = max(0, Int(room / row)), kept = expanded || count <= fits ? count : max(0, fits - 1)
            var left = kept
            groups = all.map { group in
                defer { left -= min(left, group.count) }
                return Array(group.prefix(left))
            }
            hidden = all.joined().dropFirst(kept).map(\.id)
            rowHeight = row
            width = expanded ? min(SessionSpine.panel, band.width - Spacing.tight - Spacing.page) : SessionSpine.width
            let shownSplits = CGFloat(max(0, groups.count { !$0.isEmpty } - 1)) * Self.split
            content = 2 * Self.edge + CGFloat(kept + (hidden.isEmpty ? 0 : 1)) * row + shownSplits
            height = expanded ? min(content, band.height - 2 * Spacing.item) : content
        }

        func splits(before index: Int) -> Bool { !groups[index].isEmpty && groups[..<index].contains { !$0.isEmpty } }

        func fraction(finger y: CGFloat) -> CGFloat {
            height > 2 * Self.edge ? min(max((y - Self.edge) / (height - 2 * Self.edge), 0), 1) : 0
        }

        func offset(finger y: CGFloat) -> CGFloat { max(0, content - height) * fraction(finger: y) }

        func item(at point: CGPoint, offset: CGFloat) -> Item? {
            guard point.x <= width, point.y < height else { return nil }
            var y = point.y + offset - Self.edge
            for (index, group) in groups.enumerated() {
                if splits(before: index) { y -= Self.split }
                if y >= 0, y < CGFloat(group.count) * rowHeight { return group[Int(y / rowHeight)] }
                y -= CGFloat(group.count) * rowHeight
            }
            return nil
        }
    }
}
#endif
