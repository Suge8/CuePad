import CueStore
import SwiftUI

extension EnvironmentValues {
    /// 整个库一件都还没有（`TaskBoard.isBlank`）：各列不写自己的"没有…"，整页一幅画、一句话（`BoardBlank`）。
    @Entry var boardBlank = false
}

extension TaskBoard {
    /// 整个库一件都还没有：第一次打开的那一刻。只按一个项目看时空着不算（别的项目里有东西）。
    var isBlank: Bool { TaskBoard.Column.allCases.allSatisfy { count($0) == 0 } && earlier.isEmpty }
}

extension View {
    /// `trailing`：右边被 Cue 栏盖住的那一截，字在剩下的地方居中；云海铺到窗边，从 Cue 栏底下穿过去。
    /// `words` 为 false 时字由看板自己排（手机竖屏排在四行之后，`PhoneBoard`）。
    func boardBlank(_ blank: Bool, trailing: CGFloat, words: Bool = true) -> some View {
        let page = environment(\.boardBlank, blank).background { BoardBlank(blank: blank, trailing: trailing, words: words) }
        #if os(iOS)
        return page.preference(key: NarrowFloorCovered.self, value: blank)
        #else
        return page
        #endif
    }
}

/// 进展页在整个库一件都还没有时的那一幅：Cue 栏里那片天的云海从主区底下铺过去，上面一句"还没有"、一句"怎么开始"。
/// 引导在右栏的 Cue 身上（它会说话、会醒），这里不放第二只吉祥物、第二个输入框。
/// 第一张卡来的那一下：字淡掉、云海沉下去，卡在看板上出现（同一个动画事务，`showingBoard`）。
/// 云海的上沿是网点散开（`DitherImage.fade`），不是渐变遮罩。
private struct BoardBlank: View {
    let blank: Bool
    let trailing: CGFloat
    let words: Bool
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { room in
            let size = room.size, band = Self.band(size)
            ZStack(alignment: .topLeading) {
                if blank {
                    if words, size.width - trailing >= Self.room {
                        BoardBlankWords()
                            .frame(width: max(0, size.width - trailing), height: size.height - band)
                            .transition(.opacity.animation(Motion.fade))
                    }
                    clouds(size, band: band)
                        .offset(y: size.height - band)
                        .transition(Motion.spatial(.offset(y: band).animation(Motion.curtain), reduceMotion: reduceMotion))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        // 铺到屏幕底边与两侧（手机横屏两侧让着刘海的那条），底栏压在云上
        .ignoresSafeArea(edges: [.bottom, .horizontal])
        .allowsHitTesting(false)
        .readerHidden(!blank)
    }

    /// 字要的最窄处：iPad 竖屏时 Cue 栏几乎盖满看板，露出的那一条放不下，交给 Cue 栏说。
    private static let room: CGFloat = 280

    private static func band(_ size: CGSize) -> CGFloat { (size.height * 0.36).rounded() }

    /// 横屏那张天（`SkyPeriod`，与 Cue 栏同一个时段）只取地平线以下：云面在图里约六成高，取景从它稍上起，散开的那截落在云顶上（落在地平线那道亮带上时，夜里的网点散成一条条横纹）。
    private func clouds(_ size: CGSize, band: CGFloat) -> some View {
        let aspect = CueSky.Sky.wideAspect, top: CGFloat = 0.54
        let height = max(band / (1 - top), size.width * aspect), width = height / aspect
        let placement = CGRect(x: (size.width - width) / 2, y: -height * top, width: width, height: height)
        return DitherImage(asset: CueSky.period(dark: palette.dark).asset(wide: true), placement: placement,
                           size: CGSize(width: size.width, height: band), fade: band * 0.55)
            .readerHidden(true)
    }
}

/// 那一幅上的两句：还没有、怎么开始（Cue 听得见时才说）。
struct BoardBlankWords: View {
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: Spacing.item) {
            Text("还没有任务").font(Typography.heading).foregroundStyle(palette.ink)
            if workspace.cue.canHear {
                Text("对 \(workspace.cue.name) 说要做什么").font(Typography.body).foregroundStyle(palette.ink2)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, Spacing.page)
        .accessibilityElement(children: .combine)
    }
}
