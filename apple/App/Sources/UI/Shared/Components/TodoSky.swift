import CueStore
import SwiftUI

/// 待办那一列顶上的天：此刻的天色，一件待办一架纸飞机停在云上（`PaperFleet`），下沿散成细沙落进列表。
/// 单独一页时铺到屏幕顶，上面写着几件；一件都没有时整页都是天。四列并排时只是列顶矮矮的一片，几件在列头上写着。
/// 否决过：一件一张卡（被说“AI 味”）、顶上放大号数字、标语式的话、在这里放灵感。
struct TodoSky: View {
    let board: TaskBoard
    /// 单独一页时这一页的边（`LaneRoom`）；四列并排时没有
    let room: LaneRoom?
    @Environment(\.palette) private var palette

    #if os(macOS)
    private static let low: CGFloat = 104
    #else
    private static let low: CGFloat = 116
    #endif

    var body: some View {
        let period = CueSky.period(dark: palette.dark), above = room?.above ?? 0, few = board.todo.count <= Self.pair.count, height = room == nil ? Self.low : few && !board.todo.isEmpty ? Self.tall : Self.high
        GeometryReader { box in
            let sky = CGSize(width: box.size.width, height: height + above)
            ZStack(alignment: .topLeading) {
                if let room, board.todo.isEmpty {
                    GrainSky(period: period, size: CGSize(width: sky.width, height: room.whole), horizon: 0.47)
                } else {
                    GrainSky(period: period, size: sky, horizon: room == nil ? 0.46 : 0.60, fade: room == nil ? 40 : 72)
                }
                PaperFleet(board: board, period: period, size: sky, seats: room == nil ? Self.near : few ? Self.pair : Self.wide)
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
                LaneLine(lead: board.todo.isEmpty ? String(localized: "没有待办") : String(localized: "\(board.todo.count) 件待办")).skyInked()
            }
        }
    }

    /// 单独一页时页头以下多高；只有一两件时列表短，天高一截、飞机更大
    private static let high: CGFloat = 212, tall: CGFloat = 330

    private static let pair = [Fleet.Seat(x: 0.36, y: 0.71, near: 3.125), Fleet.Seat(x: 0.81, y: 0.655, near: 1.25)]

    private static let wide: [Fleet.Seat] = [
        (0.30, 0.745, 1.875), (0.74, 0.79, 1.375), (0.90, 0.655, 0.875), (0.57, 0.655, 0.75), (0.075, 0.665, 0.75), (0.71, 0.60, 0.5),
        (0.42, 0.59, 0.375), (0.21, 0.585, 0.375), (0.94, 0.575, 0.375),
    ].map { Fleet.Seat(x: $0, y: $1, near: $2) }

    private static let near: [Fleet.Seat] = [
        (0.27, 0.64, 0.75), (0.72, 0.67, 0.75), (0.50, 0.48, 0.5), (0.89, 0.44, 0.375), (0.11, 0.44, 0.375),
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

    /// 页头以下，已完成那道浪、手机项目页那片颜色占多高
    static let crown: CGFloat = 148
}

/// 一列单独开成一页时顶上贴着页头的那一行：左边几件，右边一句。`ink`：写的是挨着它的那道浪的数时，用那道浪的颜色。
struct LaneLine: View {
    let lead: String
    var tail: String?
    var ink: Color?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.group) {
            Text(verbatim: lead).font(Typography.heading).foregroundStyle(ink ?? palette.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let tail { Text(verbatim: tail).font(Typography.secondary).foregroundStyle(palette.ink2) }
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .contentTransition(.numericText())
        .padding(.horizontal, Spacing.page + Spacing.tight)
    }
}
