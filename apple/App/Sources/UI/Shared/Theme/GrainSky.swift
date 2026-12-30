import SwiftUI

/// 矮的一片天（待办那一列顶上 `TodoSky`、进展总览里待办那一块 `BoardTile`）：此刻这个时段的横图，按地平线取景，画成细颗粒，下沿散成细沙落进页里。
struct GrainSky: View {
    let period: SkyPeriod
    let size: CGSize
    /// 地平线在这一块的几成高
    let horizon: CGFloat
    /// 下沿散开的那一截；铺满整页时是 0
    var fade: CGFloat = 0

    var body: some View {
        sky
            .allowsHitTesting(false)
            .readerHidden(true)
    }

    private var sky: DitherImage { DitherImage(asset: period.asset(wide: true), placement: placement, size: size, fade: fade, horizon: size.height * horizon) }

    /// 不上屏、画成一张图时用
    func image(scale: CGFloat) async throws -> CGImage { try await DitherGPU.shared.render(sky.job(scale)) }

    /// 图放得比这一块宽一倍多：云才够大。横着取偏右的那一截，竖着地平线对上、上下都盖满。
    private var placement: CGRect {
        let aspect = CueSky.Sky.wideAspect
        let height = max(size.width * 2.5 * aspect, size.height * horizon / period.horizon, size.height * (1 - horizon) / (1 - period.horizon)) * 1.02
        let width = height / aspect
        return CGRect(x: -min(width * 0.585, width - size.width), y: size.height * horizon - height * period.horizon, width: width, height: height)
    }
}
