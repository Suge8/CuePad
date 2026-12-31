#if os(iOS)
import UIKit.UIGestureRecognizerSubclass

extension ContentLift {
    /// 接住滑着的画面的那一下只算停住，不算点了、长按了底下那一样（按看得见的点，点到的却是排在那里的另一样），同系统惯性滚着时按住；
    /// 拖照样拖得起来，拖起来就归系统的滚动。没在滑就不碍事。
    final class Finger: UIGestureRecognizer {
        private weak var lift: ContentLift?
        private(set) var holds = false

        init(on lift: ContentLift) {
            self.lift = lift
            super.init(target: nil, action: nil)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if holds { return touches.forEach { ignore($0, for: event) } }
            guard let lift, lift.travels else { return state = .failed }
            holds = true
            state = .began
            // 菜单的长按不认 `canPrevent`：这一下触摸上的，除了拖都停用再启用，当场作废
            for other in touches.flatMap({ $0.gestureRecognizers ?? [] }) where other !== self && !(other is UIPanGestureRecognizer) {
                other.isEnabled = false
                other.isEnabled = true
            }
            // 他要去的，不去了。跟着最新自己补滑的不算他接过去：停一停，还跟不跟由 `halt` 认
            if lift.asked { lift.taken(false) }
            lift.halt()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .ended }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { !(other is UIPanGestureRecognizer) }

        override func reset() {
            guard holds else { return }
            holds = false
            lift?.catchUp()
        }
    }
}
#endif
