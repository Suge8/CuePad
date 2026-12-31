import QuartzCore

extension ContentLift {
    /// 这一帧里已经安排了什么。记在垫底那一层上（它什么都不画，前后不影响谁；留在原处的那几块各记各的，它们那一层系统单独包着，旁边没有别的）：和滚动位置一起提交，减去屏上画着的那次就是这一帧的，不用另外认哪一帧。
    @MainActor struct Mark {
        let layer: CALayer?

        /// 由 `ContentLift.place` 挪了多少，怎么过去都已经安排好：一帧里接连来几次，后一次只管自己的。系统挪的不在内。
        var told: CGFloat {
            get { layer.map { $0.zPosition - ($0.presentation() ?? $0).zPosition } ?? 0 }
            nonmutating set { write { $0.zPosition = ($0.presentation() ?? $0).zPosition + newValue } }
        }

        /// 直接归过位（`follow` 不滑的那种），或它还没画出来过：和屏上画着的不连着了，这一帧里再来的也直接放好。
        /// 刚打开时一帧里要排好几遍（补上更早的、回复框换成真的），拿屏上画着的去减就是整屏从底下滑上来。
        var jumped: Bool { layer.map { $0.presentation()?.anchorPointZ != $0.anchorPointZ } ?? false }

        func jump() { write { $0.anchorPointZ += 1 } }

        /// 对话早就停好了，不是刚打开：这一帧里先归过位的不拦后面的，从屏上画着的地方滑
        func unjump() { write { $0.anchorPointZ = ($0.presentation() ?? $0).anchorPointZ } }

        /// 当场记下。照常写的话，在系统的动画里（键盘升降的那次更新）它也一点点变过去，那零点几秒里都当作这一帧刚归过位：来了新的不滑，一下跳上去。
        private func write(_ change: (CALayer) -> Void) {
            let was = CATransaction.disableActions()
            CATransaction.setDisableActions(true)
            layer.map(change)
            CATransaction.setDisableActions(was)
        }
    }
}
