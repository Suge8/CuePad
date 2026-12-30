#if os(iOS)
import CueStore
import SwiftUI
import WidgetKit

/// 与展开的岛同一份、同一个排法（`Poster`、`PosterBody`），底归我们：整张卡就是状态色，件数直接写在上面。
struct CueLockScreen: View {
    let now: CueNow
    let stale: Bool
    @Environment(\.palette) private var palette
    @Environment(\.isActivityFullscreen) private var fullscreen
    @Environment(\.self) private var environment

    /// 系统给锁屏这一块封顶 160pt。
    private static let height: CGFloat = 158
    private static let figure: CGFloat = 116

    var body: some View {
        let poster = Poster(now, stale: stale), signal = palette.signal(poster.tone)
        VStack(alignment: .leading, spacing: 0) {
            heading(poster, signal)
            PosterBody(poster: poster, style: PosterBody.Style(row: IslandType.posterRow, line: IslandType.posterQuestion, rowHeight: 24, ink: signal.ink, soft: signal.soft))
            if stale { Text(now.at, style: .relative).font(IslandType.posterRow).foregroundStyle(signal.soft).padding(.top, 4) }
        }
        .padding(.top, 15).padding(.bottom, 10).padding(.leading, 18).padding(.trailing, Self.figure + 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(height: Self.height)
        .background(alignment: .bottomTrailing) {
            // 卡的底是状态色、与系统深浅无关：头像身子外面的小记号按这张卡的深浅取色（`CueLine.Paint.mark`）
            CueLineFace(now.beat).frame(width: Self.figure, height: Self.figure)
                .environment(\.colorScheme, Self.dark(signal.fill.resolve(in: environment)) ? .dark : .light)
                .rotationEffect(.degrees(-5)).offset(x: -8, y: 24)
        }
        .overlay(alignment: .topTrailing) {
            if let task = poster.lead?.task { LaterButton(task: task, ink: signal.ink, wash: signal.wash).padding(18) }
        }
        .opacity(stale ? CueActivityViews.staleOpacity : 1)
        // 底自己画：`activityBackgroundTint` 是给玻璃染色，染成什么跟着壁纸走，深壁纸上压暗发红、字的对比掉到 3 上下，系统接在卡底下的首次询问也染成一片。
        // 待机时要铺满整屏，只有它做得到，那时归它
        .background(fullscreen ? .clear : signal.fill)
        .activityBackgroundTint(fullscreen ? signal.fill : nil)
    }

    private static func dark(_ c: Color.Resolved) -> Bool { 0.2126 * Double(c.red) + 0.7152 * Double(c.green) + 0.0722 * Double(c.blue) < 0.5 }

    private func heading(_ poster: Poster, _ signal: Palette.Signal) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if let count = poster.count {
                Text(count, format: .number).font(IslandType.posterCount).monospacedDigit().foregroundStyle(signal.ink).contentTransition(.numericText())
            }
            Text(verbatim: poster.word).font(IslandType.posterWord).foregroundStyle(signal.soft)
        }
        .frame(height: poster.count == nil ? nil : 38)
        .accessibilityElement(children: .ignore).accessibilityLabel(poster.spoken)
        .padding(.bottom, poster.lead == nil ? 6 : poster.count == nil ? 2 : 9)
    }
}
#endif
