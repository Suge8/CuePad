#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 宽屏会话条换宽、Cue 收起与放回时几块的滑动（`WideColumnSlide`）：各块在按下的这一圈就不带动画地换到终点的位置与宽（页按新的宽排一次），
/// 看得见的滑动全是 Core Animation 的叠加动画，在渲染端跑，动画里主线程没有活。
/// 每次换宽给一段"相对模型值的偏移"，从新旧之差按同一条弹簧曲线（`SlideCurve`）回到 0，叠加在模型值上（`additive`），旧的那段不移除、照常跑完。
/// 途中反向时屏上的位置因此是渲染端逐帧把几段相加出来的，从提交落地那一刻的真实位置连续接上，不管这一圈主线程晚多久提交
/// （按下时算好绝对位置再起新动画的话，主线程忙的那几十毫秒里旧动画照样往前走，接上时要往回退一截）。减弱动态效果时不滑，直接到终点。
///
/// 块整个平移只对得上一种对齐：页按终点的宽排过，居中的阅读栏、靠右的钮、随会话条让出的栏头字，各自离块左缘的距离都变了。
/// 所以块里每一层另按自己补（`Positions`）：排之前记下各层离块左缘多远，排完再量一次，差多少就叠一段同曲线的偏移从旧处回到新处，
/// 页里的东西不论怎么对齐都从自己的旧位置连续走到新位置，不用页声明谁按什么对齐。层按对象认（SwiftUI 排版前后沿用同一个层）；
/// 排完才有的层（宽了才放得下的计时、横滑区里新露出的卡）没有旧位置可滑，随它的上一层走、等别的快落定才淡入（`SlideCurve.appear`）：
/// 不然它这一下就在终点，挡在还在滑过来的字前面。
/// 没画内容的层（容器、裁剪区、纯色与圆角的底）宽也从旧宽走到新宽：卡片的底跟着它里面的字一起收放，横滑区不把从旧处滑来的列裁掉。
/// 画了内容的层（文字、图）宽直接到位——拉伸位图会把字压扁；文字的断行这一下就换成终点的。变宽的那些滑动期间另挂一层遮罩，露出的宽同曲线从旧宽走到新宽
/// （`reveals`）：按终点排宽的一行字不越出还在长的卡片、伸进旁边那一列，滑完撤掉。只补横向：竖向因换行而变的直接到位。
/// 否决的方案（数据在 #75、#27、#74）：逐帧排版（栏宽逐帧动画，或逐帧把栏宽交给页）——主线程每帧按当时的宽重排整页，指令 7～19 倍、掉帧 4～8 次，
/// 主区按新宽排一次大库仍要 8.5～11ms、放不进一帧；
/// 页内一个 SwiftUI 布局动画——每帧照样重摆懒加载列表、按插值的尺寸重画文字，开头几帧被终点那一次排版堵住，SwiftUI 画的部分一帧跳完。
enum WideSlide {
    static var duration: Duration { .seconds(SlideCurve.duration) }

    static func translate(_ layer: CALayer, by distance: CGFloat, key: String) {
        slide(layer, "transform.translation.x", by: distance, key: key)
    }

    static func slide(_ layer: CALayer, _ keyPath: String, by distance: CGFloat, key: String) {
        guard !reduceMotion, abs(distance) >= SlideCurve.rest else { return }
        layer.add(SlideCurve(distance: distance).offset(keyPath), forKey: key)
    }

    /// 占住这一次滑动的时长，不动任何东西：一次提交里加的动画都跑完，那次提交才算完（`CATransaction` 的完成回调）。
    static func hold(_ layer: CALayer, key: String) {
        guard !reduceMotion else { return }
        let animation = CABasicAnimation(keyPath: "wideHold")
        animation.duration = SlideCurve.duration
        layer.add(animation, forKey: key)
    }

    /// 原地换下另一块的新块盖在旧块上淡入：没有东西在滑，不等（`appear` 的拖尾会让旧块的字透出来很久）。
    static func fadeIn(_ layer: CALayer, key: String) {
        guard !reduceMotion else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0
        animation.duration = Motion.Fade.duration
        animation.timingFunction = Motion.Fade.timing
        layer.add(animation, forKey: key)
    }

    static func appear(_ layer: CALayer, key: String) {
        guard !reduceMotion, layer.opacity > 0 else { return }
        layer.add(SlideCurve(distance: -CGFloat(layer.opacity)).appear("opacity"), forKey: key)
    }

    private static var reduceMotion: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    struct Positions {
        private var lefts: [ObjectIdentifier: (layer: CALayer, x: CGFloat, width: CGFloat)] = [:]
        private var own: [ObjectIdentifier: CGFloat] = [:]
        private var resized: Set<ObjectIdentifier> = []
        private var appeared: Set<ObjectIdentifier> = []
        private var pass = 0

        init(_ root: CALayer) { visit(root, at: 0) }

        private mutating func visit(_ layer: CALayer, at x: CGFloat) {
            for sublayer in layer.sublayers ?? [] where Self.shown(sublayer) {
                let left = x + sublayer.frame.minX - layer.bounds.minX
                lefts[ObjectIdentifier(sublayer)] = (sublayer, left, sublayer.bounds.width)
                visit(sublayer, at: left)
            }
        }

        static func shown(_ layer: CALayer) -> Bool { !layer.isHidden && layer.opacity > 0 }

        private static func stretches(_ layer: CALayer) -> Bool {
            layer.contents == nil && !(layer is CAShapeLayer) && !(layer is CATextLayer)
        }

        mutating func follow(in root: CALayer, key: String) {
            guard !WideSlide.reduceMotion else { return }
            pass += 1
            var masked: [(layer: CALayer, mask: CALayer)] = []
            CATransaction.begin()
            CATransaction.setCompletionBlock {
                for (layer, mask) in masked where layer.mask === mask { layer.mask = nil }
            }
            follow(root, at: 0, carried: 0, fading: false, key: "\(key).\(pass)", masked: &masked)
            CATransaction.commit()
        }

        private static func reveal(_ layer: CALayer, from width: CGFloat, key: String) -> CALayer? {
            let growth = layer.bounds.width - width
            guard growth >= SlideCurve.rest, layer.mask == nil else { return nil }
            let mask = CALayer()
            mask.backgroundColor = CGColor(gray: 0, alpha: 1)
            mask.anchorPoint = .zero
            mask.frame = CGRect(origin: layer.bounds.origin, size: layer.bounds.size)
            WideSlide.slide(mask, "bounds.size.width", by: -growth, key: key)
            layer.mask = mask
            return mask
        }

        private mutating func follow(_ layer: CALayer, at x: CGFloat, carried: CGFloat, fading: Bool, key: String, masked: inout [(layer: CALayer, mask: CALayer)]) {
            for sublayer in layer.sublayers ?? [] where Self.shown(sublayer) {
                let id = ObjectIdentifier(sublayer)
                let left = x + sublayer.frame.minX - layer.bounds.minX
                let before = lefts[id]
                let wanted = before.map { $0.x - left } ?? carried
                let change = before.map { $0.width - sublayer.bounds.width } ?? 0
                let resizes = abs(change) >= SlideCurve.rest && resized.insert(id).inserted
                // 宽从旧宽走到新宽时，图层按锚点收放：位置另补锚点那一份，左缘仍照 `wanted` 走
                let grows = resizes && Self.stretches(sublayer) ? change : 0
                WideSlide.slide(sublayer, "bounds.size.width", by: grows, key: key + ".w")
                WideSlide.slide(sublayer, "position.x", by: wanted - carried - (own[id] ?? 0) + sublayer.anchorPoint.x * grows, key: key)
                own[id] = wanted - carried
                if resizes, let before, !Self.stretches(sublayer), let mask = Self.reveal(sublayer, from: before.width, key: key + ".reveal") { masked.append((sublayer, mask)) }
                if before == nil, !fading, appeared.insert(id).inserted { WideSlide.appear(sublayer, key: key + ".fade") }
                follow(sublayer, at: left, carried: wanted, fading: fading || before == nil, key: key, masked: &masked)
            }
        }
    }
}

/// 一块自己的滑动：只认自己上一刻在哪、多宽，这一排换了样子就从那里走到新的位置。块换位置时托管视图跟着块走（`PaneRow`），不用去查别的块原先在哪。
final class WideColumnSlide {
    /// 新摆出来的块从哪儿进来：这一排添了一块、它在最右，从窗口右缘滑进来；原地换下另一块的盖在它上面淡入（`swaps`，旧块垫在底下，`Workspace.leaving`）；
    /// 否则原地等别的快落定再淡入。
    struct Arrival {
        let before: WideMetrics.Shape
        let edge: CGFloat?
        var swaps = false
    }

    private let apply: (_ hidden: Bool) -> Void
    private var previous: (origin: CGFloat, width: CGFloat, top: CGFloat, shape: WideMetrics.Shape)?
    private var sequence = 0
    private var sliding: Int?
    private var hidden = false
    private var hidesWhenLanded = false
    private var corners: (layer: CALayer, mask: CACornerMask)?
    private var pending: (positions: WideSlide.Positions, key: String, passes: Int)?
    var awaitsLayout: Bool { pending != nil }
    /// 页排几次才齐：Mac 的页在一个托管视图里，排一次就齐；iPad 的会话页在导航栈里另有一个托管视图，下一次提交才摆到层上（`WideColumnController.lastLayout`）。
    /// 不一直补到滑完：有的页滑动期间每帧排两次，每次都走一遍整页的层，主线程在动画里有了活（实测 Mac 大库上宽屏阈值测量随之读不出 Cue 栏的中段）。
    #if os(macOS)
    private static let layoutPasses = 1
    #else
    private static let layoutPasses = 2
    #endif

    init(apply: @escaping (_ hidden: Bool) -> Void) {
        self.apply = apply
    }

    /// `top`：离窗口上沿多远（`WideMetrics.margin`），会话条开合时整排一起上下让一点。`leading`：这一块在最左。
    func move(_ layer: CALayer, page: CALayer, origin: CGFloat, width: CGFloat, top: CGFloat, shape: WideMetrics.Shape, leading: Bool = false, arrival: Arrival? = nil) {
        defer { previous = (origin, width, top, shape) }
        if previous == nil, let arrival {
            guard let edge = arrival.edge else { return arrival.swaps ? WideSlide.fadeIn(layer, key: "wide.appear") : WideSlide.appear(layer, key: "wide.appear") }
            previous = (edge, width, top, arrival.before)
        } else if arrival?.swaps == true, hidden || hidesWhenLanded {
            // 连点时点回还垫在底下的那一块：同新来的一样盖上去淡入，不一下跳到最上
            WideSlide.fadeIn(layer, key: "wide.appear")
        }
        guard let previous, previous.shape != shape else { return }
        sequence += 1
        let turn = sequence
        sliding = turn
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in self?.landed(turn) }
        defer { CATransaction.commit() }
        // 自己没挪的块也等这一排滑完才算落定：页被新开的会话盖住时，要等它淡入完才藏起（`park`）
        WideSlide.hold(layer, key: "wide.hold.\(turn)")
        WideSlide.translate(layer, by: previous.origin - origin, key: "wide.\(turn)")
        WideSlide.slide(layer, "transform.translation.y", by: (previous.top - top) * Self.down, key: "wide.top.\(turn)")
        let edge = previous.width - width
        WideSlide.slide(layer, "bounds.size.width", by: edge, key: "wide.edge.\(turn)")
        WideSlide.slide(layer, "position.x", by: layer.anchorPoint.x * edge, key: "wide.edge.anchor.\(turn)")
        if !(hidden && !leading), previous.width != width || leading {
            pending = (WideSlide.Positions(page), "wide.page.\(turn)", Self.layoutPasses)
        }
    }

    /// 屏幕上往下是层坐标的哪一头
    #if os(macOS)
    private static let down: CGFloat = -1
    #else
    private static let down: CGFloat = 1
    #endif

    /// 纸的哪几个角是圆的（`WideMetrics.rounds`）。往窗边贴过去的那一路仍是圆的，贴上了才变方、交给窗口裁。
    func round(_ layer: CALayer, _ sides: (leading: Bool, trailing: Bool)) {
        var mask: CACornerMask = []
        if sides.leading { mask.formUnion([.layerMinXMinYCorner, .layerMinXMaxYCorner]) }
        if sides.trailing { mask.formUnion([.layerMaxXMinYCorner, .layerMaxXMaxYCorner]) }
        corners = (layer, mask)
        layer.cornerRadius = Radius.sheet
        layer.cornerCurve = .continuous
        layer.maskedCorners = sliding == nil ? mask : mask.union(layer.maskedCorners)
    }

    func laidOut(_ page: CALayer) {
        guard var pending else { return }
        pending.positions.follow(in: page, key: pending.key)
        pending.passes -= 1
        self.pending = pending.passes > 0 ? pending : nil
    }

    func park(_ hidden: Bool) {
        hidesWhenLanded = hidden && sliding != nil && !self.hidden
        guard !hidesWhenLanded, hidden != self.hidden else { return }
        self.hidden = hidden
        apply(hidden)
    }

    private func landed(_ turn: Int) {
        guard sliding == turn else { return }
        sliding = nil
        pending = nil
        if let corners { corners.layer.maskedCorners = corners.mask }
        guard hidesWhenLanded else { return }
        hidesWhenLanded = false
        hidden = true
        apply(true)
    }
}

private struct SlideCurve {
    let distance: CGFloat

    static let rest: CGFloat = 0.5
    fileprivate static let duration = outlastingSwapFade(settles(over: Chrome.rail + WideMetrics.cue))

    private static let omega = 2 * Double.pi / Motion.Spring.nudge.duration
    private static let samplesPerSecond = 240.0

    private static func remaining(_ time: Double) -> Double { (1 + omega * time) * exp(-omega * time) }

    /// 原地换下的旧块垫到这一排落定才撤（`Workspace.leaving`），新块的淡入（`WideSlide.fadeIn`）得先走完，否则淡入中途底下露空。
    private static func outlastingSwapFade(_ duration: TimeInterval) -> TimeInterval {
        assert(duration > Motion.Fade.duration, "宽屏落定（\(duration)s）要晚于换块淡入（\(Motion.Fade.duration)s）")
        return duration
    }

    private static func settles(over distance: CGFloat) -> TimeInterval {
        var time = 0.0
        while Double(distance) * remaining(time) > Double(rest) { time += 0.005 }
        return time
    }

    private static let appearsAt = 0.15

    func appear(_ keyPath: String) -> CAKeyframeAnimation {
        let animation = offset(keyPath)
        animation.values = animation.values?.map { value in
            let left = (value as? CGFloat ?? 0) / distance
            return distance * min(1, left / Self.appearsAt)
        }
        return animation
    }

    /// 叠加在模型值上的一段偏移：从 `distance` 按曲线回到 0。不写起点：同一次提交里加的动画都从那次提交起，几段一起开始、一起结束；
    /// 没开始前停在第一帧的值（叠加的偏移这时正好抵消模型值的跳变）。
    func offset(_ keyPath: String) -> CAKeyframeAnimation {
        let duration = Self.duration
        let steps = max(1, Int((duration * Self.samplesPerSecond).rounded(.up)))
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = (0...steps).map { step in
            step == steps ? 0 : distance * CGFloat(Self.remaining(duration * Double(step) / Double(steps)))
        }
        animation.isAdditive = true
        animation.duration = duration
        animation.fillMode = .backwards
        return animation
    }
}

