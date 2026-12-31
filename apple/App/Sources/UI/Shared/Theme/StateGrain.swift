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

    /// 横过整屏、停着的一道平浪：没有状态可说，底下 `shore` 那一截散成细沙落进页里。
    func calmWave(depth: CGFloat, shore: CGFloat) -> some View {
        background {
            StateGrain(shown: SessionShown(status: .idle), words: [], card: UUID(uuidString: "1E000000-0000-0000-0000-000000000000")!, radius: 0, depth: depth, surges: false, shore: shore)
        }
    }
}

private extension CGRect {
    func offsetBy(_ origin: CGPoint) -> CGRect { offsetBy(dx: origin.x, dy: origin.y).integral }
}

/// 页藏起、滚出屏、减弱动态效果、省电时停；它的 Mac 不在时也停，褪成灰的（`SessionShown.still`）。
struct StateGrain: View {
    let shown: SessionShown
    let words: [CGRect]
    let card: UUID
    let radius: CGFloat
    let depth: CGFloat
    let surges: Bool
    /// 底下散成细沙的那一截（`calmWave`）
    var shore: CGFloat = 0
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @PageActive private var active
    @State private var inView = true

    var body: some View {
        WaveView(
            wave: Wave(ramp: GrainGPU.ramp(palette.grain(shown.tone)), words: words, grain: scale / GrainGPU.pixels(scale), radius: radius, depth: depth, start: Double(card.uuid.0), surges: surges, shore: shore),
            ready: GrainGPU.shared.wave != nil, plays: active && inView && Motion.loops && shore == 0 && !shown.still)
            .debugSettling(GrainGPU.shared.wave == nil)
            // 离线、上线时两份叠着淡过去，颜色不当场换掉
            .id(shown.still).transition(.opacity).animation(Motion.fade, value: shown.still)
            .task { await GrainGPU.shared.warm() }
            .onScrollVisibilityChange(threshold: 0.01) { inView = $0 }
            .allowsHitTesting(false)
            .readerHidden(true)
    }
}
