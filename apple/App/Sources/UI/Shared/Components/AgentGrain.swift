import CueStore
import SwiftUI

/// 一条会话此刻的状态填在它那家 Agent 的图标里：图标说谁在做，里面的细颗粒说做得怎样（颜色是 `SessionShown.tone`）。
/// 在跑、在问你的，一道亮光从左下往右上扫过去，在问你的扫得慢；别的不动，出错的颗粒更碎。
struct AgentGrain: View {
    let agent: AgentKind
    let shown: SessionShown
    let side: CGFloat
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @ScaledMetric private var type: CGFloat = 1

    private nonisolated static let midline = 0.36

    var body: some View {
        let box = side * type, look = shown.status.look, mark = mark(box)
        GrainLayer(image: GrainGPU.shared.marks[mark], reel: look.cycle.frames > 1 ? .grid(rows: mark.rows, columns: mark.columns, period: look.cycle.period) : .still, plays: Motion.loops)
            .frame(width: box, height: box)
            .debugSettling(GrainGPU.shared.marks[mark] == nil)
            // 换一份就换一个视图起任务，不用 task(id:)，理由同 `DitherImage`
            .background {
                Color.clear.task { await GrainGPU.shared.render(mark) }.id(mark)
            }
            .readerHidden(true)
            // 图标的中心放在旁边那一行字的中线上，同 `StateDot`
            .alignmentGuide(.firstTextBaseline) { [box] in $0[VerticalAlignment.center] + box * Self.midline }
    }

    private func mark(_ box: CGFloat) -> GrainGPU.Mark {
        let moves = shown.status.look.cycle.frames > 1
        return GrainGPU.Mark(
            brand: agent.mark, side: Int((box * scale).rounded()), scale: Float(scale), ramp: GrainGPU.ramp(palette.grain(shown.tone)),
            rows: moves ? 6 : 1, columns: moves ? 8 : 1, rough: shown.status.look == .grain)
    }
}
