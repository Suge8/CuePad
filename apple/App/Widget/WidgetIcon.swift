import CueStore
import SwiftUI

/// 小组件与实时活动里的图标：扩展里没有 App 的资源目录与 `Icon`，生成器把用到的自定义符号另拷一份进小组件的 Symbols.xcassets
/// （design/tools/cue-symbols.py 的 `WIDGET_SYMBOLS`）。意思与 `Icon` 里同名的一样，App 里画的 Debug 舞台读到的是 App 资源里的同一个符号。
nonisolated enum WidgetIcon: String, Sendable {
    case done

    var image: Image { Image(decorative: "cue.\(rawValue)") }
}

/// 小组件与实时活动里一行前面的记号，着那一行字的颜色：会话的状态是网点小样（同 App 里的 `StateDot`，放不了循环，停在静止的一帧），做完的任务打勾。
struct KindMark: View {
    let kind: CueNow.Item.Kind
    let side: CGFloat

    var body: some View {
        if let status = kind.status {
            DotStill(look: status.look, side: side)
        } else {
            WidgetIcon.done.image.resizable().scaledToFit().frame(width: side, height: side)
        }
    }
}

private extension CueNow.Item.Kind {
    /// 做完说的是任务，不是哪条会话的状态
    var status: SessionShown.Status? {
        switch self {
        case .asks: .asking
        case .reply: .awaitsReply
        case .running: .working(.thinking)
        case .delegating: .working(.delegating)
        case .resting: .idle
        case .unconfirmed: .unknown
        case .done: nil
        }
    }
}
