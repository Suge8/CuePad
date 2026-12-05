import QuartzCore

extension CueRig {
    /// 换拍时收掉小动作（正在放的、排着还没开始的）：各键从此刻的偏移弹回 0。不收的话它接着放完，换拍的弹簧与待机换动法的回弹又把同一段偏移收一遍，回程冲过头。
    /// 借手的那只不在这里收：换拍自己换手（`swapArm`），到点换回的那一下看 `generation` 已变就不换。
    func calm(at now: CFTimeInterval) {
        for (layer, key) in fidgets {
            guard let animation = layer.animation(forKey: key) else { continue }
            let offsets = Self.offsets(animation, at: now)
            layer.removeAnimation(forKey: key)
            for (path, offset) in offsets where abs(offset) > 1e-4 {
                layer.add(Self.spring(path, from: offset, Motion.Spring.nudge, at: now), forKey: nil)
            }
        }
        fidgets = []
    }

    /// 一个叠加关键帧（或一组）此刻叠上去的量：还没开始的按 fillMode（往前填的取首值），放完了的是 0
    private static func offsets(_ animation: CAAnimation, at time: CFTimeInterval, in group: CAAnimationGroup? = nil) -> [(String, Double)] {
        if let group = animation as? CAAnimationGroup {
            return (group.animations ?? []).flatMap { offsets($0, at: time, in: group) }
        }
        guard let frames = animation as? CAKeyframeAnimation, let path = frames.keyPath,
              let values = frames.values?.compactMap({ ($0 as? NSNumber)?.doubleValue }), values.count > 1 else { return [] }
        let begin = (group?.beginTime ?? 0) + animation.beginTime
        let duration = animation.duration > 0 ? animation.duration : group?.duration ?? 0
        let fill = group?.fillMode ?? animation.fillMode
        let t = (time - begin) / duration
        if t < 0 { return [(path, fill == .backwards || fill == .both ? values[0] : 0)] }
        if t >= 1 { return [] }
        let keys = frames.keyTimes?.map(\.doubleValue) ?? (0..<values.count).map { Double($0) / Double(values.count - 1) }
        let i = min(keys.lastIndex { $0 <= t } ?? 0, values.count - 2)
        var local = (t - keys[i]) / max(keys[i + 1] - keys[i], 1e-9)
        if let curve = frames.timingFunctions?[i] { local = curve.value(at: local) }
        return [(path, values[i] + (values[i + 1] - values[i]) * local)]
    }
}

private extension CAMediaTimingFunction {
    /// 三次贝塞尔缓动在 x 处的 y（按 x 二分找参数）
    func value(at x: Double) -> Double {
        var p1: [Float] = [0, 0], p2: [Float] = [0, 0]
        getControlPoint(at: 1, values: &p1)
        getControlPoint(at: 2, values: &p2)
        func bezier(_ s: Double, _ a: Float, _ b: Float) -> Double { 3 * (1 - s) * (1 - s) * s * Double(a) + 3 * (1 - s) * s * s * Double(b) + s * s * s }
        var (low, high) = (0.0, 1.0)
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if bezier(mid, p1[0], p2[0]) < x { low = mid } else { high = mid }
        }
        return bezier((low + high) / 2, p1[1], p2[1])
    }
}
