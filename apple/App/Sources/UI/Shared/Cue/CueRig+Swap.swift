import QuartzCore

extension CueRig {
    // MARK: 换拍

    /// 换到某拍（停稳时就是 `beat.still` 那张图）。做完了庆祝、出错了摇一下（`react`，只在 `stirring` 时）。reduced（减弱动态效果）：不挪、不形变，
    /// 旧的淡出、新的淡入，与 SwiftUI 的 `handOff` 同一个节奏（`Motion.spatial` 的口径）。
    func show(_ beat: CueBeat, reduced: Bool) {
        let now = root.convertTime(CACurrentMediaTime(), from: nil)
        if beat != self.beat { (self.beat, changed) = (beat, now) }
        let next = beat.still
        guard next != face else { return }
        build(next)
        let old = face
        face = next
        generation += 1
        let current = generation
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, generation == current else { return }
            prune()
        }
        if reduced {
            handOff(from: old, at: now)
        } else {
            travel(from: old, to: next, at: now)
            for part in [Part.armL, .armR] { swapArm(part, to: next, at: now) }
            if stirring { react(to: beat, at: now) }
        }
        CATransaction.commit()
    }

    private func travel(from old: String, to next: String, at now: CFTimeInterval) {
        // 眼睛还在闭上的路上（上一次换拍的那一眨）就不再眨，到那一眨闭着时换；已经在睁开了才再眨一下
        let closing = now < blinked + Blink.closed
        if !closing { (blinked, eyesOpen) = (now, old) }
        let swap = blinked + Blink.closed - now
        for container in containers {
            let target = Self.pose(next, container.part)
            let old = Self.read(container.outer)
            Self.apply(target, to: container.outer)
            for (key, delta) in [("position.x", old.x - target.x), ("position.y", old.y - target.y), ("transform.rotation.z", remainder(old.r - target.r, 2 * .pi)),
                                 ("transform.scale.x", old.sx - target.sx), ("transform.scale.y", old.sy - target.sy)] where abs(delta) > 1e-4 {
                container.outer.add(Self.spring(key, from: delta, Motion.Spring.travel, at: now), forKey: nil)
            }
            if container.slot == .eyes, !closing { blink(container, at: now) }
        }
        for (faceName, slots) in nodes {
            for (slot, parts) in slots {
                for (part, node) in parts where part != .armL && part != .armR {
                    let on: Float = faceName == next ? 1 : 0
                    let was = node.holder.opacity
                    if slot == .eyes {
                        // 眼睛换形状（圆眼、笑眼、闭眼线、担心的小点）不交叉淡化：闭着的那一刻换，之前还是眨眼前那双
                        let before: Float = faceName == eyesOpen ? 1 : 0
                        node.holder.opacity = on
                        node.holder.removeAllAnimations()
                        if before != on { node.holder.add(Self.hold("opacity", before - on, until: swap, at: now), forKey: nil) }
                        continue
                    }
                    guard was != on else { continue }
                    if on == 1 {
                        raise += 1
                        node.holder.zPosition = raise
                        Self.fade(node.holder, to: 1, over: Swap.fade, at: now)
                    } else {
                        // 两拍的同一部件形状不全一样（黑环倾角、身体高矮），两张都在就是重影：交接放在弹簧走到一半前后、短短地换；
                        // 实心的部件旧的晚一点再淡，新的先盖上来，中途不透出背景
                        let solid: Set<Slot> = [.body, .fold, .legs, .ringBack, .ringFront]
                        Self.fade(node.holder, to: 0, over: Swap.fade, at: now + (solid.contains(slot) ? Swap.fade / 2 : 0))
                    }
                }
            }
        }
    }

    private func blink(_ container: Container, at now: CFTimeInterval) {
        let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
        blink.values = [0, -0.9, -0.9, 0]
        blink.keyTimes = [0, 0.32, 0.5, 1]
        blink.duration = Blink.length
        blink.isAdditive = true
        blink.beginTime = now
        container.outer.add(blink, forKey: nil)
    }

    /// 换手：每拍的手各是一张不同的画，交叉淡化会看到两只半透明的手。所以旧手先收进身体后面（压在身体上的那份淡掉，只剩身后那份，
    /// 绕肩缩小、往身体里挪到被身体整个盖住），新手从身体后面伸出来，到位了压在身体上的那份再淡回来；身体在交接那一下压扁一点。
    /// 全程只有一只手看得见。同一组（`Arm.group`）的两只差不多，直接交叉淡化。收到一半又换拍：从此刻的样子接着收，不跳。
    /// 手根旁抠图留下的透光点（封口 seal）在手离开原位时补上，停稳时撤掉，静止的样子不变。
    func swapArm(_ part: Part, to next: String, at now: CFTimeInterval) {
        guard let target = arms[next]?[part] else { return }
        let shown = out[part]
        if shown == next { return }
        if let shown, let current = arms[shown]?[part], current.arm.group == target.arm.group {
            out[part] = next
            crossfade(from: current, to: target, at: now)
            return
        }
        var tucking = false
        for (faceName, faceArms) in arms where faceName != next {
            guard let arm = faceArms[part], faceName == shown || Self.visible(arm) else { continue }
            tuck(arm, face: faceName, at: now)
            tucking = true
        }
        out[part] = next
        emerge(target, face: next, at: now, start: now + (tucking ? Swap.handover : 0))
        if tucking { squash(at: now + Swap.handover * 0.6) }
    }

    private func crossfade(from old: ArmNodes, to new: ArmNodes, at now: CFTimeInterval) {
        for (node, on) in [(old.home.holder, Float(0)), (new.home.holder, Float(1))] {
            let was = node.presentation()?.opacity ?? node.opacity
            node.removeAllAnimations()
            node.opacity = on
            node.add(Self.spring("opacity", from: CGFloat(was - on), Motion.Spring.nudge, at: now), forKey: nil)
        }
        new.home.holder.zPosition = old.home.holder.zPosition + 1
        for tuck in new.tucks {
            tuck.removeAllAnimations()
            tuck.transform = CATransform3DIdentity
        }
        new.stowed?.holder.opacity = 0
    }

    private func tuck(_ arm: ArmNodes, face: String, at now: CFTimeInterval) {
        if arm.stowed != nil { Self.fade(arm.home.holder, to: 0, over: Swap.cover, at: now) }
        let tucked = Self.tucked(arm.arm)
        for layer in arm.tucks {
            let from = layer.presentation()?.transform ?? layer.transform
            layer.removeAllAnimations()
            layer.transform = tucked
            let move = CABasicAnimation(keyPath: "transform")
            move.fromValue = NSValue(caTransform3D: from)
            move.toValue = NSValue(caTransform3D: tucked)
            move.duration = Swap.tuck
            move.timingFunction = CAMediaTimingFunction(name: .easeIn)
            move.beginTime = now
            move.fillMode = .backwards
            layer.add(move, forKey: nil)
        }
        // 身后那份收着时看得见（被身体盖住的部分除外），收到身体里面就藏起来
        let behind = arm.behind
        behind.removeAllAnimations()
        behind.opacity = 0
        behind.add(Self.window("opacity", 1, from: now, until: now + Swap.tuck), forKey: nil)
        showSeal(face, from: now, until: now + Swap.tuck)
    }

    /// 新手从身后伸出来：从此刻的样子（还收着、或收到一半）在 start 起弹回原位；身后那份从现在起就在（收着时被身体盖住），到位了压在身体上的那份淡回来、再撤掉身后那份。
    private func emerge(_ arm: ArmNodes, face: String, at now: CFTimeInterval, start: CFTimeInterval) {
        for layer in arm.tucks {
            let from = layer.presentation()?.transform ?? layer.transform
            layer.removeAllAnimations()
            layer.transform = CATransform3DIdentity
            let move = CASpringAnimation(perceptualDuration: Motion.Spring.nudge.duration, bounce: Swap.bounce)
            move.keyPath = "transform"
            move.fromValue = NSValue(caTransform3D: from)
            move.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            move.duration = move.settlingDuration
            move.beginTime = start
            move.fillMode = .backwards
            layer.add(move, forKey: nil)
        }
        let arrived = start + Swap.arrive
        if let stowed = arm.stowed {
            stowed.holder.removeAllAnimations()
            stowed.holder.opacity = 0
            stowed.holder.add(Self.window("opacity", 1, from: now, until: arrived), forKey: nil)
            arm.home.holder.removeAllAnimations()
            arm.home.holder.opacity = 0
            Self.fade(arm.home.holder, to: 1, over: arrived - start - Swap.reveal, at: start + Swap.reveal)
        } else {
            arm.home.holder.removeAllAnimations()
            arm.home.holder.opacity = 1
        }
        showSeal(face, from: now, until: arrived)
    }

    /// 封口：这拍的手不在原位的这段时间里补上手根旁的透光点
    func showSeal(_ face: String, from start: CFTimeInterval, until end: CFTimeInterval) {
        guard let seal = nodes[face]?[.body]?[.body]?.seal else { return }
        seal.removeAllAnimations()
        seal.opacity = 0
        seal.add(Self.window("opacity", 1, from: start, until: end), forKey: nil)
    }

    func squash(at time: CFTimeInterval) {
        let keys: [(String, [CGFloat])] = [("transform.scale.y", [0, -0.05, 0.015, 0]), ("transform.scale.x", [0, 0.04, -0.01, 0])]
        for (key, values) in keys {
            let squash = CAKeyframeAnimation(keyPath: key)
            squash.values = values
            squash.keyTimes = [0, 0.3, 0.65, 1]
            squash.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
            squash.duration = Swap.squash
            squash.isAdditive = true
            squash.beginTime = time
            figure.add(squash, forKey: nil)
        }
    }

    /// 减弱动态效果：直接摆到新一拍，整只先淡出（`Motion.Fade.yield`）、再淡入（`Motion.Fade.duration`），淡出那段各层留在旧一拍的样子。
    private func handOff(from old: String, at now: CFTimeInterval) {
        let yield = Motion.Fade.yield
        for container in containers {
            let was = Self.read(container.outer)
            let target = Self.pose(face, container.part)
            Self.apply(target, to: container.outer)
            for (key, delta) in [("position.x", was.x - target.x), ("position.y", was.y - target.y), ("transform.rotation.z", was.r - target.r),
                                 ("transform.scale.x", was.sx - target.sx), ("transform.scale.y", was.sy - target.sy)] where abs(delta) > 1e-4 {
                container.outer.add(Self.hold(key, delta, until: yield, at: now), forKey: nil)
            }
        }
        for (faceName, slots) in nodes {
            for parts in slots.values {
                for (part, node) in parts where part != .armL && part != .armR {
                    let on: Float = faceName == face ? 1 : 0
                    let was = node.holder.presentation()?.opacity ?? node.holder.opacity
                    node.holder.removeAllAnimations()
                    node.holder.opacity = on
                    if was != on { node.holder.add(Self.hold("opacity", was - on, until: yield, at: now), forKey: nil) }
                }
            }
            for (part, arm) in arms[faceName] ?? [:] {
                let on: Float = faceName == face ? 1 : 0
                let shown = out[part] == faceName
                for layer in [arm.home.holder, arm.stowed?.holder].compactMap({ $0 }) + arm.tucks { layer.removeAllAnimations() }
                for tuck in arm.tucks { tuck.transform = on == 1 ? CATransform3DIdentity : Self.tucked(arm.arm) }
                arm.stowed?.holder.opacity = 0
                arm.home.holder.opacity = on
                if shown != (on == 1) { arm.home.holder.add(Self.hold("opacity", (shown ? 1 : 0) - on, until: yield, at: now), forKey: nil) }
                if on == 1 { out[part] = faceName }
            }
        }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 0, 1]
        fade.keyTimes = [0, NSNumber(value: yield / (yield + Motion.Fade.duration)), 1]
        fade.timingFunctions = [Motion.Fade.timing, Motion.Fade.timing]
        fade.duration = yield + Motion.Fade.duration
        fade.beginTime = now
        root.add(fade, forKey: nil)
    }

    enum Blink {
        static let length = 0.22
        /// 眼睛闭上的那一刻（换形状在这时）
        static let closed = 0.09
    }

    /// 换手的节奏（秒）：压在身体上的那份淡掉（cover），收进去（tuck），新手在 handover 起伸出、伸出 reveal 后压在身体上的那份渐渐显出来（绕到身体前面），
    /// arrive 后到位；身体在交接时压扁 squash 那么久。fade：别的部件两拍之间交接的淡入淡出
    enum Swap {
        static let fade = 0.12
        static let cover = 0.08
        static let reveal = 0.08
        static let tuck = 0.16
        static let handover = 0.12
        static let arrive = 0.24
        static let squash = 0.42
        static let bounce = 0.15
    }
}
