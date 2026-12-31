import CueStore
import SwiftUI

/// 一条会话此刻的状态填在它那家 Agent 的图标里：图标说谁在做，里面的细颗粒说做得怎样（颜色是 `SessionShown.tone`）。
/// 在跑、在问你的，一道亮光从左下往右上扫过去，在问你的扫得慢；别的不动，出错的颗粒更碎；它的 Mac 不在时褪成灰的、停住（`SessionShown.still`）。
/// 认不出是哪家的（别的设备上更新的版本才有的）没有图标可填，画状态自己的图形（`StateSign`）。
struct AgentGrain: View {
    let agent: Open<AgentKind>?
    let shown: SessionShown
    var side = Self.side
    var announces = false
    /// 他先放着的（`LaterStack`）：只说谁在做，不说做得怎样
    var calm = false

    static let side: CGFloat = 15

    var body: some View { GrainMark(shape: agent?.known.map { .brand($0.mark) } ?? .state(shown.status.symbol), shown: shown, side: side, announces: announces, calm: calm) }
}

/// 不属于哪一家、或说不出是哪家时（几件在跑、一步工具）的状态记号：这个状态自己的图形，同样填细颗粒。
struct StateSign: View {
    let shown: SessionShown
    var side: CGFloat = 14
    var announces = false

    var body: some View { GrainMark(shape: .state(shown.status.symbol), shown: shown, side: side, announces: announces) }
}

nonisolated enum GrainShape: Hashable {
    case brand(BrandMark), state(StateSymbol)

    var image: Image {
        switch self {
        case .brand(let mark): mark.image
        case .state(let symbol): symbol.image
        }
    }
}

private nonisolated extension SessionShown {
    /// 图标里那道亮光几秒扫一遍；不动的是 nil
    var sweep: Double? {
        guard !still else { return nil }
        return switch status.symbol {
        case .running: 2.4
        case .waiting: 3.6
        default: nil
        }
    }
}

private struct GrainMark: View {
    let shape: GrainShape
    let shown: SessionShown
    let side: CGFloat
    let announces: Bool
    var calm = false
    @Environment(\.palette) private var palette
    @Environment(\.afloat) private var afloat
    @Environment(\.displayScale) private var scale
    @ScaledMetric private var type: CGFloat = 1

    private nonisolated static let midline = 0.36

    var body: some View {
        let box = side * type
        let mark = Group { if calm { shape.image.resizable().scaledToFit().foregroundStyle(palette.ink3) } else { grain(sheet(box)) } }.frame(width: box, height: box)
        // 只给读屏：每行一个悬停提示会让整页每行都挂一块跟踪区，滚动时跟着重算
        Group { if announces { mark.iconLabel(shown.presence) } else { mark.readerHidden(true) } }
            // 旁边是字时按第一行对齐：它没有基线，把中心放在那一行字的中线上，中线离基线约是字高的四成
            .alignmentGuide(.firstTextBaseline) { [box] in $0[VerticalAlignment.center] + box * Self.midline }
    }

    private func grain(_ sheet: GrainGPU.Mark) -> some View {
        GrainLayer(image: GrainGPU.shared.marks[sheet], reel: shown.sweep.map { .grid(rows: sheet.rows, columns: sheet.columns, period: $0) } ?? .still, plays: Motion.loops)
            .debugSettling(GrainGPU.shared.marks[sheet] == nil)
            // 换一份就换一个视图去要，不用 onChange，理由同 `SkyImage`
            .background {
                Color.clear.onAppear { GrainGPU.shared.marks.want(sheet) }.id(sheet)
            }
    }

    /// 侧栏直接压在天上，浅色的天比纸暗得多：淡的两档融进去看不见，换成往墨里压的两档
    private var ramp: [Color] {
        let ramp = palette.grain(shown.tone)
        guard afloat, !palette.dark else { return ramp }
        let deep = ramp[3].mix(with: palette.ink, by: shown.tone == .quiet ? 0.4 : 0)
        return [ramp[2], deep, deep.mix(with: palette.ink, by: 0.08), deep.mix(with: palette.ink, by: 0.22)]
    }

    private func sheet(_ box: CGFloat) -> GrainGPU.Mark {
        let moves = shown.sweep != nil
        return GrainGPU.Mark(
            shape: shape, side: Int((box * scale).rounded()), scale: Float(scale), ramp: GrainGPU.ramp(ramp),
            rows: moves ? 6 : 1, columns: moves ? 8 : 1, rough: [.failure, .undelivered, .stop].contains(shown.status.symbol))
    }
}
