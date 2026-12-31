import SwiftUI

extension [Gradient.Stop] {
    /// 内容滚到头淡掉的那一截，各处同一条曲线，两头都是平的（看不出从哪一行开始淡）：`color` 从没有渐渐盖满（盖在内容上的页底色），`out` 时反过来、从盖满到没有（遮罩）。
    /// `steep` 越大上半截淡掉得越多。手机的页底用 8：到底栏的上沿剩一成多、图形的上沿不到一成、中线几乎没有（`NarrowFloor`）。短的几截用 4：页顶（`PageEndsFade`）、回复框底下（`replyFloor`）。
    static func fade(in color: Color, steep: Double = 8, out: Bool = false) -> Self {
        stride(from: 0.0, through: 1, by: 0.0625).map { (t: Double) in
            let left: Double = pow(1 - t, steep) * (1 + steep * t)
            return Gradient.Stop(color: color.opacity(out ? left : 1 - left), location: t)
        }
    }
}
