#if os(iOS)
import CueStore
import SwiftUI
import WidgetKit

/// 收起时左边是 Cue，右边一颗写着件数的圆（`CountDisc`），颜色就是状态；长按展开与锁屏那张卡是同一份、同一个排法（`Poster`、`PosterBody`）。
/// 岛上持续在动的只有展开后那几只系统自己走的钟：循环动画系统不保证播，为了动而重发同一份内容会吃掉推送预算。其余的动是内容更新时系统做的短过渡。
/// 展开态最高 160pt：标题与「稍后」排在摄像头两边，要紧的几行在下面；全放在摄像头下面那一块时，头一排就占掉三成高。
/// 岛的底系统钉死是黑的，状态的颜色只在那颗圆、「稍后」与 Cue 的环上。锁屏那块的底归我们，整块按状态上色（`CueLockScreen`）。
/// 否决过：整幅的画（海上的落日、岛上只亮一双眼、项目的像素封面、一圈星环）——真机大小做出来看过，都不如把这套排法磨细。
/// 调试画面复用这些视图，但不能代替系统画的：宽度、状态栏、展开态 160pt 的上限、锁屏给底染的色只有那里看得出，改了在那里拍（`xc.sh shot ios` 带 `-CuePadLiveActivity YES`）。
struct CueActivityViews {
    private let now: CueNow
    private let stale: Bool

    init(_ state: CueActivityState, at date: Date) {
        now = state.now.shown(at: date)
        stale = date >= state.now.staleAt
    }

    var lockScreen: some View { CueLockScreen(now: now, stale: stale).withPalette() }
    var compactLeading: some View { CompactLeading(now: now).island() }
    var compactTrailing: some View { CompactTrailing(now: now).island() }
    var minimal: some View { Narrow(now: now).island() }
    var expandedLeading: some View { Heading(now: now).frame(height: Self.head).padding(.leading, Self.inset).island() }
    var expandedTrailing: some View { Aside(now: now).frame(height: Self.head).padding(.trailing, Self.inset).island() }
    var expandedBottom: some View { Details(now: now).island() }
    var expanded: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Heading(now: now)
                Spacer(minLength: 0)
                Aside(now: now)
            }
            .frame(height: Self.head)
            Details(now: now)
        }
        .island()
    }
    var keyline: Color { now.keyTone.color(Palette(dark: true)) }

    static let staleOpacity = 0.55
    static let maxType = DynamicTypeSize.xLarge
    private static let head: CGFloat = 30
    fileprivate static let inset: CGFloat = 6
}

private extension View {
    func island() -> some View { withPalette().roundedPunctuation().environment(\.colorScheme, .dark).dynamicTypeSize(...CueActivityViews.maxType) }
}

/// 系统的时间文字：不靠更新自己逐秒走，过一小时写成时:分:秒；常亮屏变暗时系统自己降到不带秒。
/// 岛上能一直动的只有它：给图形加循环动画（`symbolEffect` 的 pulse、无限重复）在 iOS 27 模拟器的系统岛上录过，收起与展开都不播。
enum ActivityElapsed {
    /// 过了一小时只写小时数（"21 小时"），是画的那一刻算好的字，不走：放它的位置都按分:秒定宽，系统的计时字不跟着缩，
    /// 时:分:秒被截成"21:5…"，只留小时的计时格式（`maxFieldCount: 1`）同样被截。活动每次更新重画一遍，小时数最多晚到下一次更新。
    static func text(since: Date) -> Text {
        let elapsed = Date.now.timeIntervalSince(since)
        guard elapsed < 3600 else { return Text("\(Int(elapsed) / 3600) 小时") }
        return Text(.currentDate, format: .timer(countingUpIn: since..<Date.distantFuture)).monospacedDigit()
    }
}

private extension EnvironmentValues {
    /// iOS 26 没有窄的紧凑位（系统给限宽的岛是 iOS 27 起：横屏、两个以上的实时活动），紧凑位总是整宽。
    var islandLimitedInWidth: Bool {
        if #available(iOS 27, *) { isDynamicIslandLimitedInWidth } else { false }
    }
}

private struct CompactLeading: View {
    let now: CueNow
    @Environment(\.islandLimitedInWidth) private var narrow

    var body: some View {
        let poster = Poster(now)
        if narrow {
            Narrow(now: now)
        } else {
            CompactFigure(poster: poster).accessibilityElement(children: .ignore).accessibilityLabel(poster.spoken)
        }
    }
}

private struct CompactTrailing: View {
    let now: CueNow
    @Environment(\.islandLimitedInWidth) private var narrow

    var body: some View {
        let poster = Poster(now)
        if !narrow, poster.isMarked { CountDisc(poster: poster, side: IslandType.disc) }
    }
}

/// 系统的窄紧凑位（横屏）与最小态（同时有两个实时活动）最多容纳 28pt 圆：只剩那一颗，没有数可写时是 Cue。
private struct Narrow: View {
    let now: CueNow

    var body: some View {
        let poster = Poster(now)
        Group {
            if poster.isMarked { CountDisc(poster: poster, side: IslandType.narrow) } else { CompactFigure(poster: poster) }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(poster.spoken)
    }
}

private struct CompactFigure: View {
    let poster: Poster
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        PosterFigure(poster: poster, side: IslandType.face)
            .id(poster.beat).transition(dimmed ? .identity : .opacity).animation(dimmed ? nil : Motion.fade, value: poster.beat)
    }
}

private struct Heading: View {
    let now: CueNow
    @Environment(\.palette) private var palette

    var body: some View {
        let poster = Poster(now)
        HStack(spacing: 8) {
            if poster.isMarked { CountDisc(poster: poster, side: IslandType.disc) }
            if !poster.isBare { Text(verbatim: poster.word).font(IslandType.word).foregroundStyle(palette.ink).lineLimit(1) }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore).accessibilityLabel(poster.spoken)
    }
}

/// 摄像头右边：不想回正写着的那一件，当场放下
private struct Aside: View {
    let now: CueNow
    @Environment(\.palette) private var palette

    var body: some View {
        let poster = Poster(now), look = palette.lit(poster.tone)
        if let task = poster.lead?.task { LaterButton(task: task, ink: look.ink, wash: look.wash) }
    }
}

/// 标题下面：左边是要紧的几行（`PosterBody`），右边站着全身的 Cue，比这一块高一截。
/// 它整只站在里面，不像锁屏那张卡探出边去：系统把内容裁在离岛边十几点以内（`contentMargins` 设 0 也一样），探出去是齐刷刷一刀。
/// 否决过：下面整块铺状态的实色——黑岛里再套一块圆角色块，像盒子装盒子，真机上三行就被岛的下缘截断。
private struct Details: View {
    let now: CueNow
    @Environment(\.palette) private var palette

    /// 头一排与系统上下的留白之外，160pt 里只剩这么多，再高下缘被系统裁掉。
    private static let height: CGFloat = 90
    private static let figure: CGFloat = 112
    /// 只有一句现状时头一排是空的：那句往上提到整座岛的正中，与 Cue 的眼睛平齐
    private static let centring: CGFloat = 34

    var body: some View {
        let poster = Poster(now)
        PosterBody(poster: poster, ink: palette.ink, soft: palette.ink2, faint: palette.ink3)
            .padding(.top, 2).padding(.bottom, poster.isBare ? Self.centring : 0).frame(height: Self.height, alignment: .topLeading)
            .padding(.leading, CueActivityViews.inset).padding(.trailing, Self.figure + 8)
            .overlay(alignment: .bottomTrailing) {
                PosterFigure(poster: poster, side: Self.figure).padding(.trailing, CueActivityViews.inset - 5).offset(y: 4)
            }
    }
}
#endif
