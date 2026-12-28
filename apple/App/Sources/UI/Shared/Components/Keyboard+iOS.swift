#if os(iOS)
import SwiftUI

extension UIApplication {
    /// 收起键盘，不管是哪一处在输入。
    func dropKeyboard() { sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
}

extension FocusState.Binding where Value == Bool {
    /// 这一处在输入就收起键盘；在输入的是别处（iPad 并排的另一栏）就不动它。直接叫输入框交出焦点，不把状态改成假：改状态的话常常落在
    /// SwiftUI 的一次渲染里才真的收，系统想在键盘的动画里重排，撞上那次渲染、推到下一帧不带动画地生效，输入框连同整段对话一下落到底，键盘还在原处。
    func drop() { if wrappedValue { UIApplication.shared.dropKeyboard() } }
}
#endif
