import CueStore
import SwiftUI

/// 一条会话此刻的状态填在它那家 Agent 的图标里：图标说谁在做，里面的细颗粒说做得怎样（颜色是 `SessionShown.tone`）。
/// 在跑、在问你的，颗粒里那一道光慢慢上下漂；别的不动，出错的颗粒更碎。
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
        GrainSheet(sheet: GrainGPU.shared.marks[mark], rows: mark.rows, columns: mark.columns, period: look == .breath ? 7 : 4.8, plays: Motion.loops)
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

/// 一圈的帧拼在一张图里，动的只是取哪一格，由渲染服务放（同 `DotLayer`）。
private struct GrainSheet {
    let sheet: CGImage?
    let rows: Int
    let columns: Int
    let period: Double
    let plays: Bool

    private func frame(_ index: Int) -> CGRect {
        let index = index % (rows * columns), width = 1 / CGFloat(columns), height = 1 / CGFloat(rows)
        return CGRect(x: CGFloat(index % columns) * width, y: CGFloat(index / columns) * height, width: width, height: height)
    }

    final class Host: LoopHost {
        private let icon = CALayer()
        private var shown: GrainSheet?

        override init(in activity: PageActivity?) {
            super.init(in: activity)
            root.addSublayer(icon)
        }

        required init?(coder: NSCoder) { fatalError() }

        func show(_ next: GrainSheet) {
            if let shown, shown.sheet === next.sheet, shown.plays == next.plays, shown.period == next.period { return }
            if shown?.sheet !== next.sheet {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = Motion.Fade.duration
                fade.timingFunction = Motion.Fade.timing
                icon.add(fade, forKey: kCATransition)
            }
            shown = next
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            icon.contents = next.sheet
            icon.contentsRect = next.frame(0)
            CATransaction.commit()
            icon.removeAnimation(forKey: "loop")
            let frames = next.rows * next.columns
            guard next.plays, next.sheet != nil, frames > 1 else { return }
            LoopLayer.Host.loop("contentsRect", every: next.period, frameRate: Float(frames) / Float(next.period), on: icon) {
                next.frame(Int(($0 * Double(frames)).rounded()))
            }
        }

        override func place() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            icon.frame = bounds
            CATransaction.commit()
        }
    }
}

#if os(iOS)
extension GrainSheet: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(self) }
}
#else
extension GrainSheet: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.show(self) }
}
#endif
