#if os(iOS)
import UIKit

extension UIApplication {
    /// 收起键盘。直接叫输入框交出焦点，不改焦点状态（`focused = false`）：改状态的话常常落在 SwiftUI 的一次渲染里才真的收，
    /// 系统想在键盘的动画里重排，撞上那次渲染、推到下一帧不带动画地生效，输入框连同整段对话一下落到底，键盘还在原处。
    func dropKeyboard() { sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
}
#endif
