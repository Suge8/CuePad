import CueStore
import SwiftUI

extension View {
    /// 等你的卡底下起的浪，是一粒粒细颗粒：这条会话此刻状态的颜色，前后两道浪各自起伏，让开卡上的每一行字（位置从排好的版上读）。
    /// `surges`：侧栏里的矮卡，浪从右下角涌上来，不铺满底（同看板一样铺满的那版，打开看板时左右两边长得一样，被说“同质化，有点单调”）。
    /// `depth`：浪占底下多高，卡再高也贴着底。几张卡各从各的一刻起（`id`），不像盖出来的。
    func waves(_ shown: SessionShown, of id: UUID, radius: CGFloat, depth: CGFloat = 160, surges: Bool = false, ebbs: Bool = false) -> some View {
        backgroundPreferenceValue(Text.LayoutKey.self) { texts in
            GeometryReader { card in
                StateGrain(shown: shown, words: texts.flatMap { text in text.layout.map { $0.typographicBounds.rect.offsetBy(card[text.origin]) } }, card: id, radius: radius, depth: depth, surges: surges)
                    .offset(y: ebbs ? min(depth, card.size.height) : 0)
                    .clipShape(.rect(cornerRadius: radius))
            }
        }
    }
}

private extension CGRect {
    func offsetBy(_ origin: CGPoint) -> CGRect { offsetBy(dx: origin.x, dy: origin.y).integral }
}

/// 页藏起、滚出屏、减弱动态效果、省电时停。
struct StateGrain: View {
    let shown: SessionShown
    let words: [CGRect]
    let card: UUID
    let radius: CGFloat
    let depth: CGFloat
    let surges: Bool
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @PageActive private var active
    @State private var inView = true

    var body: some View {
        WaveView(
            wave: Wave(ramp: GrainGPU.ramp(palette.grain(shown.tone)), words: words, grain: scale / GrainGPU.pixels(scale), radius: radius, depth: depth, start: Double(card.uuid.0), surges: surges),
            ready: GrainGPU.shared.wave != nil, plays: active && inView && Motion.loops)
            .debugSettling(GrainGPU.shared.wave == nil)
            .task { await GrainGPU.shared.warm() }
            .onScrollVisibilityChange(threshold: 0.01) { inView = $0 }
            .allowsHitTesting(false)
            .readerHidden(true)
    }
}
