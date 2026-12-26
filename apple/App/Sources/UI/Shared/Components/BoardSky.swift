import CueStore
import SwiftUI

/// 看板写字的那一列蒙的雾有多大：过了"此刻"那条线渐渐糊开，到字起笔处全糊，两边都是起伏的软边（`SoftEdge`）。只有浓淡，当遮罩用。
struct BoardVeil: View {
    let metrics: BoardMetrics
    /// 手机的那一种：雾一直蒙到屏的右边，从屏顶到这里（状态栏的下沿）横着也蒙满，软边从它底下弯进来，不在天上留一个角。没给的过了字就淡回清的天
    var roof: CGFloat?

    /// 淡过去的那一段多宽
    private static let soft: CGFloat = 14
    private static let past: CGFloat = 84

    var body: some View {
        GeometryReader { room in
            let start = roof == nil ? metrics.now - Self.soft : 0
            HStack(spacing: 0) {
                Edge(size: CGSize(width: metrics.lead - start, height: room.size.height), solid: .trailing, soft: Self.soft,
                     from: metrics.now - start, to: metrics.lead - start - Self.soft / 2, roof: roof).equatable()
                if roof == nil {
                    Color.black.frame(width: metrics.text)
                    Edge(size: CGSize(width: Self.past, height: room.size.height), solid: .leading, soft: 2 * Self.soft, from: Self.soft, to: Self.past - Self.soft).equatable()
                } else {
                    Color.black
                }
            }
            .padding(.leading, start)
        }
    }

    /// 一道边，照它的大小画好的一张图：大小不变不重画。
    private struct Edge: View, Equatable {
        let size: CGSize
        let solid: HorizontalEdge
        let soft: CGFloat
        /// 曲线在这两处之间来回
        let from: CGFloat, to: CGFloat
        var roof: CGFloat?

        private static let cell: CGFloat = 2
        /// 起伏走一遍多长；从屏顶弯进来走多长
        private static let length: CGFloat = 640
        private static let bend: CGFloat = 190

        var body: some View {
            let image = size.height < 1 ? nil : SoftEdge.draw(columns: Int(size.width / Self.cell), rows: Int(size.height / Self.cell), solid: solid, soft: soft / size.width) { middle($0 * size.height) / size.width }
            Group { if let image { Image(decorative: image, scale: 1).resizable() } else { Color.clear } }.frame(width: size.width)
        }

        private func middle(_ y: CGFloat) -> CGFloat {
            let curve = (from + to) / 2 + (to - from) / 2 * SoftEdge.wave((solid == .leading ? y + Self.length / 3 : y) / Self.length)
            guard let roof else { return curve }
            let down = min(max((y - roof) / Self.bend, 0), 1), eased = down * down * (3 - 2 * down)
            return -soft + (curve + soft) * eased
        }
    }
}

extension View {
    /// 一件都还没有时看板的雾散开，整片天都是清的。
    func liftsWhenBlank() -> some View { modifier(Lifts()) }
}

private struct Lifts: ViewModifier {
    @Environment(AppServices.self) private var services

    func body(content: Content) -> some View {
        let blank = services.sessionFeed.board.isBlank
        content.opacity(blank ? 0 : 1).animation(Motion.fade, value: blank)
    }
}

/// 时间的刻度：一小时、八小时各一条竖着的虚线，不跟着内容滚；字写在页头那一排（`BoardHours`）。
struct BoardAxis: View {
    let metrics: BoardMetrics
    @Environment(\.palette) private var palette

    static let hours = [8.0, 1]

    static func x(_ hours: Double, _ metrics: BoardMetrics) -> CGFloat { metrics.now - metrics.scale.reach(hours * 3600) }

    var body: some View {
        GeometryReader { room in
            Path { path in
                for hours in Self.hours {
                    let x = Self.x(hours, metrics)
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: room.size.height))
                }
            }
            .stroke(palette.overSky.ink.opacity(0.28), style: StrokeStyle(lineWidth: DotField.cell, dash: [DotField.cell, 5 * DotField.cell]))
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .readerHidden(true)
    }
}

/// 宽屏上看板浮着的那一排：各条虚线走过多久写在它们上头，写字的那一列上面是项目范围与加一件。
struct BoardHead: View {
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.headInset) private var inset

    var body: some View {
        GeometryReader { room in
            let metrics = BoardMetrics(width: room.size.width)
            HStack(spacing: Spacing.item) {
                PaneTitle(title: workspace.scopeName, menu: { ProjectScopePicker().pickerStyle(.inline) }).help("项目范围")
                Spacer(minLength: Spacing.item)
                #if os(macOS)
                SyncAlertSlot()
                #endif
                BoardAdd().glassCircle()
            }
            // 胶囊里的字与底下那一列字同一条左缘
            .padding(.leading, max(inset.leading, metrics.lead - PaneCell.inset - PaneCell.pad))
            .padding(.trailing, max(inset.trailing, room.size.width - metrics.lead - metrics.text))
            .frame(height: room.size.height)
            .background { if !metrics.compact, !services.sessionFeed.board.isBlank { BoardHours(metrics: metrics, from: inset.leading) } }
        }
        .sensoryFeedback(.selection, trigger: workspace.scopedProject)
    }
}

private struct BoardHours: View {
    let metrics: BoardMetrics
    /// 页头左边已经有钮占着（会话条收起时的红绿灯与开合钮），压在它们底下的不写
    let from: CGFloat

    private static let half: CGFloat = 24

    var body: some View {
        GeometryReader { room in
            ForEach(BoardAxis.hours, id: \.self) { hours in
                let x = max(BoardAxis.x(hours, metrics), Self.half)
                if x - Self.half >= from || from <= Spacing.page {
                    label(Text(verbatim: SessionClock.duration(hours * 3600))).position(x: x, y: room.size.height / 2)
                }
            }
            label(Text("此刻").emphasis(.bold)).position(x: metrics.now, y: room.size.height / 2)
        }
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    private func label(_ text: Text) -> some View { Ink(text: text).skyInked() }

    private struct Ink: View {
        let text: Text
        @Environment(\.palette) private var palette
        var body: some View { text.font(Typography.meta).foregroundStyle(palette.ink).fixedSize() }
    }
}

#if os(iOS)
/// 看板在手机上的底：与 Cue 页同一片天（`ScreenSky`），写字的那一列与顶上状态栏那一条蒙着雾，露出来的是航迹走的那一截天。
/// 状态栏那一条横着蒙满：只蒙右边的话，雾是天上一块有角的板，状态栏的字也一半在雾上、一半在天上。底栏那一排仍是清的天，图形按那一段天取墨。
struct BoardGround: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.statusBarBottom) private var statusBar

    var body: some View {
        GeometryReader { room in
            let inset = room.safeAreaInsets
            let size = CGSize(width: room.size.width + inset.leading + inset.trailing, height: room.size.height + inset.top + inset.bottom)
            let sky = CueSky.Sky(size, floor: CueSky.Sky.floor + inset.bottom, period: CueSky.period(dark: palette.dark))
            ZStack(alignment: .topLeading) {
                ScreenSky(sky: sky)
                Group { if reduceTransparency { palette.desk } else { ScreenSky(sky: sky, hazy: true).overlay(palette.skyVeil).overlay(palette.boardVeil) } }
                    .mask {
                        BoardVeil(metrics: BoardMetrics(width: room.size.width), roof: statusBar).padding(.leading, inset.leading).mask {
                            VStack(spacing: 0) {
                                Color.black
                                LinearGradient(stops: .fade(steep: 4, out: true), startPoint: .top, endPoint: .bottom).frame(height: NarrowFloor.above + inset.bottom)
                            }
                        }
                    }
                    .liftsWhenBlank()
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .offset(x: -inset.leading, y: -inset.top)
        }
        .allowsHitTesting(false)
        .readerHidden(true)
    }
}
#endif
