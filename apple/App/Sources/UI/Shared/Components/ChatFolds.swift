import CueStore
import SwiftUI

/// 对话里点开了哪些。记在对话这一层（`ChatColumn`），不记在折叠自己的视图里：前面补进一条、它换到另一段（`ChatSegments`），
/// 翻远了那一段换成空白再翻回来，视图都是重建的，记在自己那里就合上了。
/// 一轮的过程按这一轮各项的身份认（`Chat.keys`），气泡按那一条的编号认。
@MainActor @Observable
final class ChatFolds {
    struct Bubble: Equatable {
        var open = false
        /// 折着时露不全。和 `open` 一起记：重建的那颗头一遍就排成原来那么高，不先矮下去再长回来
        var truncated = false
    }

    private var flipped: Set<String> = []
    /// 只给重建的那颗照着排头一遍，界面不跟着它更新，此刻开没开由气泡自己的状态管（`BubbleText`）。
    /// 否决的方案：每颗气泡订阅这里——长对话里往上翻，主线程指令多 4% 到 10%
    @ObservationIgnored var bubbles: [UUID: Bubble] = [:]

    func open(_ keys: Set<String>, preset: Bool = DebugHooks.toolsOpen) -> Binding<Bool> {
        Binding { preset == self.flipped.isDisjoint(with: keys) } set: { open in
            if open != preset { self.flipped.formUnion(keys) } else { self.flipped.subtract(keys) }
        }
    }

    func unfolded(_ tools: ChatMessage.Tools?) -> Bool {
        let round = Chat.keys(tools)
        return !round.isEmpty && open(round).wrappedValue
    }
}

extension EnvironmentValues {
    @Entry var chatFolds: ChatFolds?
}
