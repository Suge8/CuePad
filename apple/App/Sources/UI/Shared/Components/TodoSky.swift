import CueStore
import SwiftUI

/// 待办那一列顶上的天：此刻的天色，一件待办一架纸飞机停在云上（`PaperFleet`），下沿散成细沙落进列表。
/// 单独一页时铺到屏幕顶，上面写着几件；一件都没有时整页都是天。四列并排时只是列顶矮矮的一片，几件在列头上写着。
/// 否决过：一件一张卡（被说“AI 味”）、头一件放大、顶上放大号数字、标语式的话、在这里放灵感。
struct TodoSky: View {
    let board: TaskBoard
    /// 单独一页时这一页的边（`LaneRoom`）；四列并排时没有
    let room: LaneRoom?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    #if os(macOS)
    private static let low: CGFloat = 104
    #else
    private static let low: CGFloat = 116
    #endif

    var body: some View {
        let period = CueSky.period(dark: palette.dark), above = room?.above ?? 0, height = room == nil ? Self.low : LaneRoom.crown
        GeometryReader { box in
            let sky = CGSize(width: box.size.width, height: height + above)
            ZStack(alignment: .topLeading) {
                if let room, board.todo.isEmpty {
                    GrainSky(period: period, size: CGSize(width: sky.width, height: room.whole), horizon: 0.47)
                } else {
                    GrainSky(period: period, size: sky, horizon: room == nil ? 0.46 : 0.64, fade: room == nil ? 40 : 64)
                }
                PaperFleet(todo: board.todo, started: Set(board.advancing.map(\.item.id) + board.held.map(\.item.id)), period: period, size: sky, seats: room == nil ? Self.near : Self.wide)
                    .id(workspace.scopedProject)
            }
            .frame(width: sky.width, height: sky.height, alignment: .topLeading)
            .modifier(LaneCorners(rounds: room == nil))
            .offset(y: -above)
            // 往下拉过头时天停在屏幕顶上，不露出它上面的页底
            .visualEffect { effect, proxy in effect.offset(y: above == 0 ? 0 : -max(0, proxy.frame(in: .global).minY - above)) }
        }
        .frame(height: height)
        .modifier(SkyReport(room: room, empty: board.todo.isEmpty))
        .overlay(alignment: .top) {
            if room != nil {
                LaneLine(lead: board.todo.isEmpty ? String(localized: "没有待办") : String(localized: "\(board.todo.count) 件待办"), tail: board.advancing.isEmpty ? nil : String(localized: "\(board.advancing.count) 件进行中")).skyShaded()
            }
        }
    }

    private static let wide: [Fleet.Seat] = [
        (0.17, 0.80, 1), (0.49, 0.845, 1), (0.81, 0.80, 1), (0.33, 0.715, 0.7), (0.655, 0.715, 0.7), (0.925, 0.685, 0.5),
        (0.055, 0.69, 0.5), (0.49, 0.675, 0.5), (0.78, 0.655, 0.5), (0.24, 0.65, 0.36), (0.6, 0.64, 0.36), (0.4, 0.635, 0.36),
    ].map { Fleet.Seat(x: $0, y: $1, near: $2) }

    private static let near: [Fleet.Seat] = [
        (0.27, 0.64, 0.7), (0.72, 0.67, 0.7), (0.50, 0.48, 0.5), (0.89, 0.44, 0.5), (0.11, 0.44, 0.5),
    ].map { Fleet.Seat(x: $0, y: $1, near: $2) }
}

/// 列顶那一片的上面两角跟卡一样圆；铺到屏幕边的一页天不裁
private struct LaneCorners: ViewModifier {
    let rounds: Bool

    func body(content: Content) -> some View {
        if rounds { content.clipShape(.rect(topLeadingRadius: Radius.card, topTrailingRadius: Radius.card)) } else { content }
    }
}

/// 这片天此刻铺到了屏幕的哪一头（`PagePicture`）：滚走了，状态栏底下就换回页底。
private struct SkyReport: ViewModifier {
    let room: LaneRoom?
    let empty: Bool
    @State private var up = true

    func body(content: Content) -> some View {
        #if os(iOS)
        if let room {
            content
                .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY > room.above / 2 } action: { up = $0 }
                .preference(key: PagePictured.self, value: [up ? .top : [], empty ? .floor : []])
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// 单独开成一页的那一列（`LanePage`）排在多大一块里：页头底下起往上还有多少（状态栏与页头）、连上下安全区一共多高。
struct LaneRoom: Equatable {
    let above: CGFloat
    let whole: CGFloat

    /// 页头以下，这一页的头占多高：天与那道浪一样高，换页时列表从同一条线起
    static let crown: CGFloat = 148
}

/// 一列单独开成一页时顶上贴着页头的那一行：左边几件，右边一句。
struct LaneLine: View {
    let lead: String
    let tail: String?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
            Text(verbatim: lead).font(Typography.heading).foregroundStyle(palette.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let tail { Text(verbatim: tail).font(Typography.secondary).foregroundStyle(palette.ink2) }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .contentTransition(.numericText())
        .padding(.horizontal, Spacing.page + Spacing.tight)
    }
}
