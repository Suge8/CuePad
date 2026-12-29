import CueStore
import SwiftUI

/// 小组件与实时活动里一行前面的记号，着那一行字的颜色。做完的任务没有状态，打勾。
struct KindMark: View {
    let status: SessionShown.Status?
    let side: CGFloat

    var body: some View { (status?.symbol ?? .done).image.resizable().scaledToFit().frame(width: side, height: side) }
}
