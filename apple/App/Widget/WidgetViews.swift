import CueStore
import SwiftUI
import WidgetKit

/// 主 App（iOS）也编进这个文件，调试画面用同一份视图按系统尺寸画（`DebugWidgetStage`）：尺寸档由调用方给，
/// 小组件里从环境读（`widgetFamily` 只能由系统设）。
enum WidgetViews {
    /// 系统给小组件的内边距（iPhone 上的那一档）
    static let margin: CGFloat = 16

    static func defaultProject(_ snapshot: DefaultProjectSnapshot?, at date: Date) -> some View {
        FamilyReader { DefaultProjectView(snapshot: snapshot, family: $0, date: date) }.widgetFace(opens: .speak)
    }

    static func cue(_ now: CueNow, at date: Date) -> some View {
        FamilyReader { cue(now, family: $0, at: date) }
    }

    static func cue(_ now: CueNow, family: WidgetFamily, at date: Date) -> some View {
        CueView(now: now, family: family, date: date).widgetFace(opens: .cue)
    }
}

/// 小组件的天：Cue 页那张天按同一套取景抖好的一格一像素的图（`widgetArtIfAsked` 烘出来），按最近邻放大铺满。
/// 云面在图里的高度（`perch`）与烘图时同一个数：Cue 的脚踩在那里。
enum WidgetSky {
    enum Shape: String, CaseIterable {
        case square, wide

        /// 烘图的取景（点）：比最大的那档小组件略大，铺满时只按高缩一点、两边裁掉一点
        var size: CGSize {
            switch self {
            case .square: CGSize(width: 180, height: 180)
            case .wide: CGSize(width: 380, height: 180)
            }
        }

        /// Cue 脚下那朵云：云面离图顶多高（点，按 `size` 量）、云的中线在宽的几成处。方的它站在右下、字在它头顶；扁的它站在左边、字排在右边
        var perch: CGFloat { self == .square ? 152 : 128 }
        var cloud: CGFloat { self == .square ? 0.72 : 0.17 }

        init(_ family: WidgetFamily) { self = family == .systemSmall ? .square : .wide }
    }

    static func asset(_ period: SkyPeriod, _ shape: Shape) -> String { "widget-sky-\(period.rawValue)-\(shape.rawValue)" }
}

extension View {
    /// 每种小组件最外面的一层：点开去哪、用哪套颜色、主屏幕选单色外观时怎么画
    fileprivate func widgetFace(opens link: DeepLink) -> some View { widgetURL(link.url).withPalette().modifier(WidgetEtching()) }

    /// 小组件铺满整块的底（天、封面）：小组件关掉了系统内边距（`contentMarginsDisabled`），字自己让出 `WidgetViews.margin`。
    /// 不放进 `containerBackground`：它只在小组件里生效，调试页的样张画不出来；在它与 `background` 之间按条件二选一，小组件进程在归档时爆栈（实测）
    fileprivate func widgetBackdrop(@ViewBuilder _ backdrop: () -> some View) -> some View {
        padding(WidgetViews.margin).background { backdrop() }.modifier(WidgetPaper())
    }
}

/// 主屏幕的图标选「透明」「色调」时，系统扔掉颜色、只按透明度画成一个色，不透明的天与气泡就连成一整块白。
/// 这时照夜里那套画，叠成一张、拉开明暗，再把亮度换成透明度：亮的（字、Cue、云、星点）留下，暗的透出系统的玻璃。
/// 应用里的调试预览画不出这两种，改了小组件要放到模拟器的主屏幕上看。
private struct WidgetEtching: ViewModifier {
    @Environment(\.widgetRenderingMode) private var mode

    func body(content: Content) -> some View {
        if mode == .accented {
            // 次要的字与带色的字只有七成亮，不拉开就是半透明的，叠在亮壁纸上读不清
            content.environment(\.colorScheme, .dark).compositingGroup().contrast(1.6).luminanceToAlpha()
        } else {
            content
        }
    }
}

private struct WidgetPaper: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View { content.containerBackground(palette.desk, for: .widget) }
}

private struct FamilyReader<Content: View>: View {
    @ViewBuilder let content: (WidgetFamily) -> Content
    @Environment(\.widgetFamily) private var family

    var body: some View { content(family) }
}

/// Cue 页的缩影：此刻那片天，Cue 站在云上，开口说它手上最要紧的那件（同 Cue 页它说话的气泡）。
/// 没事、没载入时也是这一幅：它站在云上说一句"手上没有事"，不留一块空白。
private struct CueView: View {
    let now: CueNow
    let family: WidgetFamily
    let date: Date
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = WidgetSky.Shape(family), period = SkyPeriod(dark: scheme == .dark, hour: Calendar.current.component(.hour, from: date))
        let poster = Poster(now, stale: false)
        Group {
            switch shape {
            case .square: small(poster)
            case .wide: medium(poster)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetBackdrop {
            GeometryReader { room in
                let art = shape.size, scale = max(room.size.width / art.width, room.size.height / art.height), side = figure(shape)
                ZStack(alignment: .topLeading) {
                    Image(WidgetSky.asset(period, shape)).resizable().interpolation(.none).scaledToFill()
                        .frame(width: room.size.width, height: room.size.height).clipped()
                    CueLineFace(now.beat).frame(width: side, height: side)
                        .offset(x: (room.size.width - art.width * scale) / 2 + shape.cloud * art.width * scale - side / 2,
                                y: (room.size.height - art.height * scale) / 2 + shape.perch * scale - side * CueLine.Tier(side: side).ground + Self.sink)
                }
            }
        }
    }

    /// 脚陷进云面多少：站在云里，不是浮在云顶那排松散的网点上（同 Cue 页）
    private static let sink: CGFloat = 4

    private func figure(_ shape: WidgetSky.Shape) -> CGFloat { shape == .square ? 58 : 92 }

    private func small(_ poster: Poster) -> some View {
        WidgetBubble(poster: poster, lines: 2, about: false)
    }

    private func medium(_ poster: Poster) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            WidgetBubble(poster: poster, lines: 2, about: true)
            ForEach(poster.rows.prefix(2)) { item in
                HStack(spacing: 6) {
                    KindMark(status: item.status, side: 12).foregroundStyle(item.tone.color(palette))
                    Text(item.name).font(.footnote).lineLimit(1)
                    Spacer(minLength: 4)
                    if let label = item.label { Text(label).font(.caption2).foregroundStyle(palette.ink2).fixedSize() }
                }
                .padding(.horizontal, 10).frame(height: 26)
                .background(palette.paper, in: .capsule)
            }
        }
        // 手上没事、只有它说的一句时，那一句挨着它的头，不贴在顶上
        .frame(maxHeight: .infinity, alignment: poster.rows.isEmpty ? .center : .top)
        .padding(.leading, 108)
    }
}

/// 它说的那一句：同 Cue 页它说话的气泡（纸色、贴着它那一角收小）。要你答的，上面一小行写是什么事（等你回答、有新回复）。
private struct WidgetBubble: View {
    let poster: Poster
    let lines: Int
    /// 底下写不写是哪一处（会话名）：小号写不下，留给它头顶的那一句
    let about: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let eyebrow = poster.eyebrow {
                HStack(spacing: 4) {
                    KindMark(status: eyebrow.status, side: 12)
                    Text(eyebrow.label)
                }
                .font(.caption2.weight(.semibold)).foregroundStyle(poster.tone.color(palette))
            }
            let said = poster.said
            Text(unwidowed: said.line).font(.subheadline.weight(.semibold)).foregroundStyle(palette.ink)
                .lineLimit(lines).fixedSize(horizontal: false, vertical: true)
            if about, let about = said.about { Text(verbatim: about).font(.caption2).foregroundStyle(palette.ink2).lineLimit(1) }
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(palette.paper, in: UnevenRoundedRectangle(topLeadingRadius: Radius.card, bottomLeadingRadius: Radius.chip, bottomTrailingRadius: Radius.card, topTrailingRadius: Radius.card))
    }
}

/// 默认项目最近记下的灵感：项目的像素封面占上半（同项目页），下面是最新的几条；一条都没有时封面照样在，下面一句"还没有灵感"。
private struct DefaultProjectView: View {
    let snapshot: DefaultProjectSnapshot?
    let family: WidgetFamily
    let date: Date
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let cards = snapshot?.cards ?? []
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: snapshot?.shownName ?? Project.shownName(id: Project.defaultID, name: Project.defaultName)).font(.headline)
                if let total = snapshot?.total, total > 0 { Text(total, format: .number).font(.subheadline.weight(.semibold)).foregroundStyle(palette.ink2) }
            }
            .lineLimit(1)
            if cards.isEmpty {
                Text(snapshot == nil ? "打开 CuePad" : "还没有灵感").font(.footnote).foregroundStyle(palette.ink2).padding(.top, 2)
            } else {
                ForEach(cards.prefix(family == .systemSmall ? 1 : 2), id: \.id) { card in
                    (card.title.isEmpty ? Text("图片") : Text(verbatim: card.title)).font(.footnote).foregroundStyle(palette.ink2).lineLimit(1).padding(.top, 2)
                }
            }
        }
        .foregroundStyle(palette.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .widgetBackdrop {
            VStack(spacing: 0) {
                Color.clear.overlay { art.resizable().interpolation(.none).scaledToFill() }.clipped()
                palette.desk.frame(height: family == .systemSmall ? 72 : 96)
            }
        }
    }

    /// 还没打开过 App（没有快照）时不知道封面是哪张：铺 Cue 的天
    private var art: Image {
        snapshot?.cover.flatMap(WidgetCover.image)
            ?? Image(decorative: WidgetSky.asset(SkyPeriod(dark: scheme == .dark, hour: Calendar.current.component(.hour, from: date)), .wide))
    }
}

/// 项目的像素封面，在小组件里缩回一格一像素。系统按屏幕给小组件里的图限了像素数（中号那一块的两倍）：
/// 原图一格 8×8，在 iPad 与 2 倍屏的 iPhone 上超限，整个小组件归档失败，一直停在占位的样子。
private enum WidgetCover {
    private static let cell = 8

    static func image(_ name: String) -> Image? {
        guard let art = UIImage(named: "cover-\(name)")?.cgImage else { return nil }
        let size = CGSize(width: art.width / cell, height: art.height / cell), format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.interpolationQuality = .none
            UIImage(cgImage: art).draw(in: CGRect(origin: .zero, size: size))
        }
        return small.cgImage.map { Image(decorative: $0, scale: 1) }
    }
}
