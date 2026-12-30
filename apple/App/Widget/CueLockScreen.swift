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
    fileprivate static let height: CGFloat = 158
    private static let figure: CGFloat = 148
    /// 字的右边让出多少给它：比它窄一点，环的左头从最后一行字底下伸过去
    private static let aside: CGFloat = 142

    var body: some View {
        let poster = Poster(now, stale: stale), signal = palette.signal(poster.tone), dark = Self.dark(signal.fill.resolve(in: environment))
        VStack(alignment: .leading, spacing: 10) {
            if !poster.isBare { heading(poster, signal).frame(height: 30) }
            PosterBody(poster: poster, ink: signal.ink, soft: signal.soft, faint: signal.soft)
            if stale { Text(now.at, style: .relative).font(IslandType.row).foregroundStyle(signal.soft).padding(.top, 4) }
        }
        .padding(.top, 18).padding(.bottom, 10).padding(.leading, 20).padding(.trailing, Self.aside)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(height: Self.height)
        .background(alignment: .bottomTrailing) {
            // 卡的底是状态色、与系统深浅无关：头像身子外面的小记号按这张卡的深浅取色（`CueLine.Paint.mark`）
            PosterFigure(poster: poster, side: Self.figure, onFill: true)
                .environment(\.colorScheme, dark ? .dark : .light)
                .rotationEffect(.degrees(-4)).offset(x: -1, y: 42)
        }
        .background(alignment: .bottomTrailing) {
            // 待机全屏时底铺满整屏，浪只有这一块大，会露出一道直边
            if !fullscreen, let art = LockSwell.asset(poster.tone) {
                Image(art).resizable().interpolation(.none).frame(width: LockSwell.size.width, height: LockSwell.size.height)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let task = poster.lead?.task { LaterButton(task: task, ink: signal.ink, wash: signal.wash).padding(18) }
        }
        .roundedPunctuation()
        .opacity(stale ? CueActivityViews.staleOpacity : 1)
        // 底自己画：`activityBackgroundTint` 是给玻璃染色，染成什么跟着壁纸走，深壁纸上压暗发红、字的对比掉到 3 上下，系统接在卡底下的首次询问也染成一片。
        // 待机时要铺满整屏，只有它做得到，那时归它
        .background(fullscreen ? .clear : signal.fill)
        .activityBackgroundTint(fullscreen ? signal.fill : nil)
    }

    private static func dark(_ c: Color.Resolved) -> Bool { 0.2126 * Double(c.red) + 0.7152 * Double(c.green) + 0.0722 * Double(c.blue) < 0.5 }

    private func heading(_ poster: Poster, _ signal: Palette.Signal) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if let count = poster.count { Text(count, format: .number).font(IslandType.count).foregroundStyle(signal.ink).contentTransition(.numericText()) }
            Text(verbatim: poster.word).font(IslandType.word).foregroundStyle(signal.soft)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore).accessibilityLabel(poster.spoken)
    }
}

/// 卡底上的浪：App 里等你的卡底下那一种（`WaveSea`），停在一刻，颜色比卡的底深。小组件里跑不了显卡，先烘成图（`widgetArtIfAsked`）。
/// 靠右下角摆，左边是空的：卡宽一点、窄一点都接得上。
enum LockSwell {
    static let size = CGSize(width: 374, height: CueLockScreen.height)

    static func asset(_ tone: CueNow.Tone) -> String? {
        switch tone {
        case .asks: "lock-swell-asks"
        case .reply, .done: "lock-swell-done"
        case .failed: "lock-swell-failed"
        case .moving: "lock-swell-moving"
        case .quiet: nil
        }
    }
}
#endif
