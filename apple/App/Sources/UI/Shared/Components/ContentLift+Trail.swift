import QuartzCore
import SwiftUI

/// 滚动位置当场就到，画面从此刻看到的地方追上去，由渲染端走：连着点、途中又长出内容都从终点接着算，不会弹回上一次要去的地方。
/// 三种追法：末尾长出来的（`slide`）；当时没跟、之后补滑的（`catchUp`：他滚着按着时长出来的，和 iCloud 对着时攒下的）；去某一处的（`travel`）。曲线与时长都是 `Motion.Glide`。
/// 每次只添一段，不改正走着的：叠加（`additive`）、各用各的键、从这次更新上屏那一刻起算。几段相加，屏上的位置与快慢都接得上，主线程忙、提交晚了也一样。
/// 否决的方案：SwiftUI 带动画的滚动（`withAnimation` 里 `scrollTo`）——每帧要主线程更新、把路过的都真排一遍，忙时只画出几帧；滑到一半读数报的都是路过的位置，
/// 又没有可靠的"滑完了"，"回到最新"停在半路、连着跳弹回去、半路伸手被拽走都出在这里。
/// 半路又点时把正走着的换成从此刻的位置与快慢接着走的一段——算好到上屏之间旧的还在走，主线程忙时隔一两百毫秒，屏上就是一跳。
extension ContentLift {
    /// 贴着最新、内容在末尾长出来时整段从原处滑上去。
    /// 留在原处的那几块（`Unlifted`：在跑时的角色）在同一次提交里加一段反着的：两段都由渲染端按同一个时钟走，每一帧正好抵掉。
    /// 否决的方案：那一块用 SwiftUI 的动画反着挪——它按主线程这次更新开始的时刻起算，整段上滑按提交的时刻起算，新的一条到的那一拍主线程正忙，
    /// 两条曲线错开几十毫秒，那一块先被带下去一截再回来。
    /// `unveiled`：其中正在出的字匀着多露的，滚动位置一帧帧跟着它，看着就是匀的，不滑。这样气泡的底边在屏上一动不动，只有里面的字往上走。
    /// 不到一点的是对齐到像素差的。
    func slide(by height: CGFloat, unveiled: CGFloat) {
        let height = height - min(unveiled, max(0, height))
        guard abs(height) >= 1, !mark.jumped, !carried, !Motion.reduced, let content, let shown else { return }
        let duration = Motion.Glide.duration(screens: abs(height) / shown.height)
        for (view, height) in [(content, height)] + still.allObjects.map({ ($0, -height) }) { trail(height, over: duration, in: view, as: .slide) }
    }

    /// 末尾长出来、整段却没跟着滑的那一截（底下留着白，或他停在别处）：留在原处的那几块在屏上真被推下去了，看着它从原处走到新位置，不是换个地方出现。收走的反着走上来。
    /// 紧挨着它的那条也被推下去的（上面的正文还在出字），它跟着那条当场挪，只走两者之间多出来的：它自己慢慢走的话，那条先挪到它身上、压着字。
    /// 不到一点的是对齐到像素差的；从头到尾都在屏外的不动：停在一条长回答的头一行时，它一行行长在底下。
    func push(by height: CGFloat) {
        let height = height - min(max(anchor.pushed, min(0, height)), max(0, height))
        guard abs(height) >= 1, !mark.jumped, !carried, !Motion.reduced, let content, let shown else { return }
        let near = shown.insetBy(dx: 0, dy: -abs(height))
        for view in still.allObjects where !Mark(layer: layer(of: view)).jumped && near.intersects(view.convert(view.bounds, to: content)) {
            trail(-height, over: Motion.Glide.duration(screens: abs(height) / shown.height), in: view, as: .slide)
        }
    }

    /// 刚来的、让开了又回来的在新位置上弹出来，没有原处可走
    func hold(_ view: PlatformView, still holds: Bool) {
        guard holds != still.contains(view) else { return }
        if holds {
            still.add(view)
            Mark(layer: layer(of: view)).jump()
        } else {
            still.remove(view)
        }
    }

    /// 去内容里的 `y`（停在可见区上沿，滚不到那么远就到头）。`row`：冲着哪条去的。
    /// 滑过的地方不能露出离屏的空白（`ChatSegments`），太远的也不必一路画出来：出发与到达两头各只走真排着的那一截，连不上的中间一段在走得最快的那一刻略过，看不出断。
    func travel(to y: CGFloat, for row: UUID? = nil, as kind: Trail = .travel) {
        guard let content, let shown else { return }
        anchor.leaves()
        strayed = 0
        // 滚动视图的高还在半路、够不着的，记的仍是要去的那一处：先停在它的底，长一截再放一截（`keep`）
        let to = bounded(y), place = max(inside(to), min(y, offset.bottom))
        guard abs(to - shown.minY) > 0.5 else { return rests(at: place, for: row) }
        if !Motion.reduced {
            // 上一趟要略过的那一截还没略过：画面仍在它前面，从那里走。照滚动位置算的话先闪去上一趟的那头，再被拉回来
            let from = shown.minY - unskip(), way = to - from, down = way > 0, sign: CGFloat = down ? 1 : -1
            let reach = min(abs(way), Motion.Glide.reach * shown.height), ahead = anchor.real(from: down ? from + shown.height : from, down: down)
            // 上一趟还没走完的，到了那头画面仍落在后面那么多
            let back = max(0, anchor.real(from: down ? to : to + shown.height, down: !down) - max(0, sign * behind()))
            let arriving = min(back, max(reach * (1 - Motion.Glide.fastest), reach - ahead)), leaving = min(ahead, reach - arriving), seen = leaving + arriving
            if seen >= 1 {
                let duration = Motion.Glide.duration(screens: seen / shown.height), skipped = sign * (abs(way) - seen)
                trail(sign * seen, over: duration, in: content, as: kind)
                if leaving > 0 { trail(skipped, to: skipped, over: duration * Motion.Glide.time(passing: leaving / seen), in: content, as: .skip) }
            }
        } else {
            arrive()
        }
        #if os(iOS)
        if finger.view !== scrollView { scrollView?.addGestureRecognizer(finger) }
        #endif
        rests(at: place, for: row)
        jump(to: to)
    }

    /// 滑到一半，要去的最新处自己挪了 `height`（末尾一长串动静收成一行）：滚动位置跟着挪了，画面还在出发那头，挪的这一截算进要略过的里。
    /// 不算的话画面跟着挪出去那么远，露出离屏的空白，矮得多时整个落在内容外、空着一屏。已经略过了的在到达那头，本就跟着最新处走。
    func retarget(by height: CGFloat) {
        guard height != 0, let content, let layer = layer(of: content) else { return }
        for (key, old) in trails([.skip]) {
            guard let skip = old.copy() as? CABasicAnimation, let way = skip.toValue as? CGFloat else { continue }
            (skip.fromValue, skip.toValue) = (way + down(height, in: content), way + down(height, in: content))
            layer.add(skip, forKey: key)
        }
    }

    /// 撤掉还没略过的那一截，返回有多长（往下为正）。它一直不动，换掉它不看提交早晚；下一帧就到时候的留着：提交上屏时渲染端已经略过了。
    private func unskip() -> CGFloat {
        guard let content, let layer = layer(of: content) else { return 0 }
        let soon = layer.convertTime(CACurrentMediaTime() + frame, from: nil)
        return down(trails([.skip]).reduce(0) { sum, trail in
            guard trail.value.beginTime == 0 || soon < trail.value.beginTime + trail.value.duration, let height = trail.value.toValue as? CGFloat else { return sum }
            layer.removeAnimation(forKey: trail.key)
            return sum + height
        }, in: content)
    }

    /// 离最新处还差的，不只是他自己往上挪的那一点
    var short: Bool { offset.left > strayed + 1 }

    /// 他松手了。滚着、按着的时候，底下长出来的没有跟：还归最新处管、又没到，就滑过去
    func catchUp() {
        guard !scrolled else { return }
        gripped = false
        anchor.released()
        guard rest != nil, short else { return }
        // 滑到之前他又往上拨，接着这一回算：从头算的话滚轮一格格怎么拨都走不了
        let far = strayed
        travel(to: offset.goal, as: .catchUp)
        strayed = far
    }

    /// 他伸手了：滚起来，或按住正滑着的画面（`Finger`）。跟着最新、画面还没到那里的只停一停，他滚开了才算走（`shifted`）；其余的这就归他。`leaves`：点了状态栏回顶、翻页
    func grab(leaves: Bool) {
        let asked = !trails([.travel]).isEmpty, catching = rest != nil && !asked && (behind() > 1 || short)
        if leaves || !catching { taken(leaves) }
        // 画面停在此刻看到的地方，从这里跟手。提交上屏还要一帧，渲染端这一帧里仍在走，停在它走到的地方。
        // 留在原处的那几块（`Unlifted`）反着的那段照走完：跟着停的话它一下掉到末尾
        guard let shown, !trails().isEmpty else { return }
        let left = behind(ahead: frame)
        arrive()
        caught(at: shown.minY - left)
        // 他要去的，半路上按住就是想停在这里；自己滑的离那里还有一屏多，也当他想停下来看
        if asked || left > shown.height { strays(by: strayed + left) }
    }

    private var frame: TimeInterval { (probe?.window?.screen).map { 1 / Double($0.maximumFramesPerSecond) } ?? 0 }

    var travels: Bool { !trails([.catchUp, .travel]).isEmpty }

    /// 点 ↑ 从哪往上找：照他此刻看到的。末尾长出来、正自己滑过去的，滚动位置早在终点：照那里找，往上的一小步恰好被滑下去的抵掉，看着像没点着。
    /// 正往回落的、他自己要去的都照终点：照看到的找，前一种会找到终点底下的那句，去不了；后一种连着点接不上。
    var above: ChatAnchor.Edge { shown.map { anchor.edge(inside($0.minY - (trails([.travel]).isEmpty ? max(0, behind()) : 0))) } ?? .unlaid }

    /// `skip`：`catchUp`、`travel` 等着略过的那一截
    enum Trail: String, CaseIterable { case slide, catchUp, travel, skip }

    /// 正走着哪几段。渲染端走完就把动画摘掉，只看层上还挂着的，不另记、不另定时。
    private func trails(_ kinds: [Trail] = Trail.allCases) -> [String: CABasicAnimation] {
        guard let content, let layer = layer(of: content) else { return [:] }
        let keys = layer.animationKeys()?.filter { key in kinds.contains { key.hasPrefix($0.rawValue) } } ?? []
        return keys.reduce(into: [:]) { $0[$1] = layer.animation(forKey: $1) as? CABasicAnimation }
    }

    /// 画面落在滚动位置后面多远，往下走为正。
    func behind(ahead: TimeInterval = 0) -> CGFloat {
        guard let content, let layer = layer(of: content) else { return 0 }
        let now = layer.convertTime(CACurrentMediaTime() + ahead, from: nil)
        return down(trails().values.reduce(0) { sum, trail in
            // 加上之后、提交之前没有起始时刻
            let part = trail.beginTime == 0 ? 0 : (now - trail.beginTime) / trail.duration
            guard part < 1, let from = trail.fromValue as? CGFloat, let to = trail.toValue as? CGFloat else { return sum }
            return sum + from + (to - from) * Motion.Glide.path.value(at: part)
        }, in: content)
    }

    private func arrive() {
        guard let content, let layer = layer(of: content) else { return }
        for key in trails().keys { layer.removeAnimation(forKey: key) }
    }

    /// 添一段：画面从落在后面 `from` 走到落在后面 `to`。
    private func trail(_ from: CGFloat, to: CGFloat = 0, over duration: TimeInterval, in view: PlatformView, as kind: Trail) {
        let trail = CABasicAnimation(keyPath: "transform.translation.y")
        trail.fromValue = down(from, in: view)
        trail.toValue = down(to, in: view)
        trail.isAdditive = true
        // 起始时刻是系统定的这一帧上屏的那一刻，比提交晚；在那之前按起点画，不然按终点画出一帧
        trail.fillMode = .backwards
        trail.duration = duration
        trail.timingFunction = Motion.Glide.timing
        trail.preferredFrameRateRange = Motion.Glide.frames
        trailed += 1
        layer(of: view)?.add(trail, forKey: "\(kind.rawValue).\(trailed)")
    }

    func layer(of view: PlatformView) -> CALayer? { view.layer }

    private func down(_ height: CGFloat, in view: PlatformView) -> CGFloat {
        #if os(macOS)
        // 平移在这一层的上一层里算（内容的上一层是滚动区的裁剪视图）：它跟着内容翻转（SwiftUI 的滚动区是），y 就朝下。
        // 当成 Mac 的层一律 y 朝上的话方向反了：新到的一条插进来时整段先多窜上去一截、再往下落回终位。
        if view.superview?.isFlipped == false { return -height }
        #endif
        return height
    }
}
