import QuartzCore
import SwiftUI

/// 头像 Cue 的层树。七拍（`CueBeat.still` 那几张）各拆成部件层（`CueRig+Data.swift`，design/tools/cue-layers.py 从母版生成：停稳时叠出来就是那张静止图）。
/// 身体、黑环、腿、两只眼各一个容器，手跟着身体走；同一部件在不同层次出现的（手在身后、压在身体上、压在环前）分几个容器，收同一组动画。
/// 容器里放各拍的贴图，贴图先按"该拍层参数的逆"摆回参照拍的坐标，所以停在哪一拍，那拍的贴图就原样在原位。
/// 换拍（`show`）：容器的位置、转角、缩放用弹簧走到新一拍的值（`Motion.Spring.travel`，叠加式：旧的弹簧不撤、各自衰减，随时改道速度连着），
/// 贴图交叉淡化；眼睛不淡，眨一下、闭着时换；手的换法见 `swapArm`。停着时的待机见 `CueRig+Idle.swift`。
/// 动画都交给渲染服务算，App 进程只在换拍那一刻提交一次；放完弹簧自己移除，不待机时层树上没有动画。
/// 只建用到的那几拍的层，动画放完摘掉不在用的（`prune`），停着时一只约十几层。坐标是 200px 画布、y 朝下，外面按边长整体缩放（`layout`）。
final class CueRig {
    enum Part: CaseIterable {
        case body, ring, legs, eyeL, eyeR, armL, armR

        /// 手跟着身体走：没有自己的层参数，换拍时被身体带着转、缩，形状的变化靠收进身体再伸出来
        var posed: Part { self == .armL || self == .armR ? .body : self }
    }

    /// 由后到前。手按它在那一拍的位置进 behind（身体后面）、mid（压在身体上、黑环前段之下）、front（压在黑环前段之上）之一；
    /// seal 是身体上的封口（`swapArm`），与身体同一个容器
    enum Slot: Int, Comparable {
        case legs, ringBack, behind, body, seal, fold, brows, eyes, mid, ringFront, front, sparkle

        static func < (lhs: Slot, rhs: Slot) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// 一组层参数：锚点（`anchors`）去哪、转角（弧度）、横竖缩放。
    struct Pose {
        var x, y, r, sx, sy: CGFloat

        /// 参照坐标 → 这一拍：绕锚点先缩放、再转，再把锚点放到 (x, y)。与 Core Animation 的 position + anchorPoint + transform 同一种算法。
        func matrix(anchor: CGPoint) -> CGAffineTransform {
            CGAffineTransform(translationX: -anchor.x, y: -anchor.y)
                .concatenating(CGAffineTransform(scaleX: sx, y: sy))
                .concatenating(CGAffineTransform(rotationAngle: r))
                .concatenating(CGAffineTransform(translationX: x, y: y))
        }
    }

    /// 手：同一侧 group 相同的两拍手差不多，换拍只交叉淡化；不同就收进身体再伸出新的。收进去是绕肩缩到 tuck、再挪 shift（这一拍的画布坐标），整只被身体盖住。
    struct Arm {
        let group: Int
        let shoulder: CGPoint
        let tuck: CGFloat
        let shift: CGPoint
    }

    struct Texture {
        let part: Part
        let slot: Slot
        /// 在这一拍画布上的位置；cell：在拼图（cue-rig）里的位置，像素
        let frame: CGRect
        let cell: CGRect
        var arm: Arm?

        init(_ part: Part, _ slot: Slot, frame: CGRect, cell: CGRect, arm: Arm? = nil) {
            (self.part, self.slot, self.frame, self.cell, self.arm) = (part, slot, frame, cell, arm)
        }
    }

    struct Face {
        let poses: [Part: Pose]
        let textures: [Texture]
    }

    /// 一个部件在一个层次上的容器：outer 收换拍的层参数，idle 收待机与一次性的动作（两者互不相干）。
    final class Container {
        let part: Part
        let slot: Slot
        let outer = CALayer()
        let idle = CALayer()

        init(part: Part, slot: Slot) { (self.part, self.slot) = (part, slot) }
    }

    /// 一张贴图在树上：holder 收不透明度与"该拍参数的逆"，手多一层 tuck（收进身体），身体多一张封口 seal。
    struct Node {
        let holder: CALayer
        let tuck: CALayer?
        let seal: CALayer?
    }

    /// 一拍的一只手：home 在它自己的层次；压在身体上的手另有一份 stowed 在身体后面，收手、伸手时用它（身体盖住它），到位了再换回 home。
    struct ArmNodes {
        let arm: Arm
        let home: Node
        let stowed: Node?

        var tucks: [CALayer] { [home.tuck, stowed?.tuck].compactMap { $0 } }
        var behind: CALayer { (stowed ?? home).holder }
    }

    let root = CALayer()
    /// 以脚底为锚：整只的压扁、跳、晃（`CueRig+Idle`）
    let figure = CALayer()
    /// 腿以上的部分，以腰为锚：呼吸
    let upper = CALayer()
    private(set) var containers: [Container] = []
    var face: String
    /// 此刻的拍（在听与没事同一张脸，`face` 一样）、它从哪一刻起
    var beat: CueBeat
    var changed: CFTimeInterval = 0
    /// 第二、三档（偶发的小动作、对事的反应）做不做：待机开着、没减弱动态效果、头像够大（`CueRigView`）。开着时听偶发小动作的钟
    var stirring = false {
        didSet {
            guard stirring != oldValue else { return }
            if stirring { CueFidgetClock.shared.join(self) } else { CueFidgetClock.shared.leave(self) }
        }
    }
    var running: [String: Loop] = [:]
    private let sheet: CGImage
    var nodes: [String: [Slot: [Part: Node]]] = [:]
    var arms: [String: [Part: ArmNodes]] = [:]
    /// 哪一拍的哪只手此刻伸在外面（停在原位、或正伸出来）
    var out: [Part: String] = [:]
    var raise: CGFloat = 0
    /// 上一次换拍那一眨从哪一刻起、眨之前睁着的是哪一拍的眼睛
    var blinked = -Double.infinity
    /// 换拍那一眨不早于这一刻：发出一句那一扑的过程中不眨（`stir(.said)` 定）
    var hush = -Double.infinity
    /// 正在放或排着的小动作（哪层上的哪个键）：换拍时收掉（`calm`）
    var fidgets: [(layer: CALayer, key: String)] = []
    var eyesOpen = ""
    var generation = 0

    init(beat: CueBeat, sheet: CGImage) {
        self.beat = beat
        face = beat.still
        self.sheet = sheet
        let bounds = CGRect(x: 0, y: 0, width: Self.canvas, height: Self.canvas)
        root.bounds = bounds
        root.anchorPoint = .zero
        root.position = .zero
        for (layer, anchor) in [(figure, Self.feet), (upper, Self.waist)] {
            layer.bounds = bounds
            Self.pin(layer, at: anchor)
        }
        root.addSublayer(figure)
        var slots: [(Part, Slot)] = []
        for face in Self.faces.values {
            for texture in face.textures where texture.slot != .seal {
                slots.append((texture.part, texture.slot))
                if texture.arm != nil, texture.slot != .behind { slots.append((texture.part, .behind)) }
            }
        }
        for (part, slot) in Set(slots.map { Key(part: $0.0, slot: $0.1) }).sorted(by: { ($0.slot, $0.part.order) < ($1.slot, $1.part.order) }).map({ ($0.part, $0.slot) }) {
            let container = Container(part: part, slot: slot)
            container.outer.bounds = bounds
            Self.pin(container.outer, at: Self.anchor(part))
            container.idle.bounds = bounds
            Self.pin(container.idle, at: Self.anchor(part))
            container.outer.addSublayer(container.idle)
            Self.apply(Self.pose(face, part), to: container.outer)
            (part == .legs ? figure : upper).addSublayer(container.outer)
            containers.append(container)
        }
        // 腿在最后面（先进 figure）：与身后的手、黑环后段在画面上不交叠
        figure.addSublayer(upper)
        build(face)
        for (part, arm) in arms[face] ?? [:] {
            out[part] = face
            arm.stowed?.holder.opacity = 0
        }
    }

    /// 摆到边长 side 的框里：画布按边长缩放，与静止图同一个取景。
    func layout(side: CGFloat) {
        root.setAffineTransform(CGAffineTransform(scaleX: side / Self.canvas, y: side / Self.canvas))
    }

    // MARK: 层

    /// 建某一拍的贴图层（已建的跳过）：停在别的拍时它们不在树上。
    func build(_ name: String) {
        guard nodes[name] == nil, let face = Self.faces[name] else { return }
        // 往树上加层、摘层都关掉隐式动画：不关的话 Core Animation 给整个容器补一个 0.25 秒的淡入淡出（CATransition），
        // 换拍时手成了半透明的残影，黑环上留一块慢慢淡掉的碎片
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var built: [Slot: [Part: Node]] = [:]
        var seals: [CALayer] = []
        for texture in face.textures where texture.slot == .seal { seals.append(image(texture)) }
        for texture in face.textures where texture.slot != .seal {
            let node = place(texture, in: texture.slot, face: name, face, seal: texture.slot == .body ? seals.first : nil)
            built[texture.slot, default: [:]][texture.part] = node
            if let arm = texture.arm {
                let stowed = texture.slot == .behind ? nil : place(texture, in: .behind, face: name, face, seal: nil)
                arms[name, default: [:]][texture.part] = ArmNodes(arm: arm, home: node, stowed: stowed)
            }
        }
        nodes[name] = built
    }

    private func place(_ texture: Texture, in slot: Slot, face name: String, _ face: Face, seal: CALayer?) -> Node {
        let container = containers.first { $0.part == texture.part && $0.slot == slot }!
        let holder = CALayer()
        holder.bounds = root.bounds
        holder.anchorPoint = .zero
        holder.position = .zero
        let posed = texture.part.posed
        holder.setAffineTransform(face.poses[posed]!.matrix(anchor: Self.anchor(posed)).inverted())
        holder.opacity = name == self.face ? 1 : 0
        var tuck: CALayer?
        if let arm = texture.arm {
            let layer = CALayer()
            layer.bounds = root.bounds
            Self.pin(layer, at: arm.shoulder)
            if name != self.face { layer.transform = Self.tucked(arm) }
            holder.addSublayer(layer)
            tuck = layer
        }
        (tuck ?? holder).addSublayer(image(texture))
        if let seal {
            seal.opacity = 0
            holder.addSublayer(seal)
        }
        container.idle.addSublayer(holder)
        return Node(holder: holder, tuck: tuck, seal: seal)
    }

    private func image(_ texture: Texture) -> CALayer {
        let layer = CALayer()
        layer.frame = texture.frame
        layer.contents = sheet
        let size = Self.sheetSize
        layer.contentsRect = CGRect(x: texture.cell.minX / size.width, y: texture.cell.minY / size.height,
                                    width: texture.cell.width / size.width, height: texture.cell.height / size.height)
        return layer
    }

    /// 摘掉不在用的那几拍：换拍的动画都放完了才调（`show` 的完成回调）。
    func prune() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for name in Array(nodes.keys) where name != face && !out.values.contains(name) {
            for parts in nodes[name]!.values { for node in parts.values { node.holder.removeFromSuperlayer() } }
            for arm in (arms[name] ?? [:]).values { arm.stowed?.holder.removeFromSuperlayer() }
            nodes[name] = nil
            arms[name] = nil
        }
    }

    // MARK: 小工具

    private struct Key: Hashable {
        let part: Part
        let slot: Slot
    }

    static func anchor(_ part: Part) -> CGPoint { anchors[part.posed]! }

    static func pose(_ face: String, _ part: Part) -> Pose { faces[face]!.poses[part.posed]! }

    static func pin(_ layer: CALayer, at point: CGPoint) {
        layer.anchorPoint = CGPoint(x: point.x / canvas, y: point.y / canvas)
        layer.position = point
    }

    static func visible(_ arm: ArmNodes) -> Bool {
        [arm.home.holder, arm.stowed?.holder].compactMap { $0 }.contains { ($0.presentation()?.opacity ?? $0.opacity) > 0 || !($0.animationKeys() ?? []).isEmpty }
    }

    static func tucked(_ arm: Arm) -> CATransform3D {
        CATransform3DTranslate(CATransform3DMakeScale(arm.tuck, arm.tuck, 1), arm.shift.x / arm.tuck, arm.shift.y / arm.tuck, 0)
    }

    static func read(_ layer: CALayer) -> Pose {
        Pose(x: layer.position.x, y: layer.position.y, r: layer.value(forKeyPath: "transform.rotation.z") as? CGFloat ?? 0,
             sx: layer.value(forKeyPath: "transform.scale.x") as? CGFloat ?? 1, sy: layer.value(forKeyPath: "transform.scale.y") as? CGFloat ?? 1)
    }

    static func apply(_ pose: Pose, to layer: CALayer) {
        layer.position = CGPoint(x: pose.x, y: pose.y)
        layer.setValue(pose.r, forKeyPath: "transform.rotation.z")
        layer.setValue(pose.sx, forKeyPath: "transform.scale.x")
        layer.setValue(pose.sy, forKeyPath: "transform.scale.y")
    }

    static func spring(_ key: String, from delta: CGFloat, _ spring: SwiftUI.Spring, at time: CFTimeInterval) -> CASpringAnimation {
        let animation = CASpringAnimation(perceptualDuration: spring.duration, bounce: spring.bounce)
        animation.keyPath = key
        animation.isAdditive = true
        animation.fromValue = delta
        animation.toValue = 0
        animation.duration = animation.settlingDuration
        animation.beginTime = time
        animation.fillMode = .backwards
        return animation
    }

    /// 从 time 起 duration 秒内在模型值上加一个定值（不透明度、位置留在旧值）
    static func hold(_ key: String, _ delta: Any, until duration: Double, at time: CFTimeInterval) -> CABasicAnimation {
        let hold = CABasicAnimation(keyPath: key)
        hold.isAdditive = true
        hold.fromValue = delta
        hold.toValue = delta
        hold.duration = duration
        hold.beginTime = time
        hold.fillMode = .backwards
        return hold
    }

    /// 只在 [start, end) 这段里取 value，前后都是模型值
    static func window(_ key: String, _ value: Any, from start: CFTimeInterval, until end: CFTimeInterval) -> CABasicAnimation {
        let window = CABasicAnimation(keyPath: key)
        window.fromValue = value
        window.toValue = value
        window.beginTime = start
        window.duration = max(end - start, 0.001)
        return window
    }

    static func fade(_ layer: CALayer, to value: Float, over duration: Double, at time: CFTimeInterval) {
        let from = layer.animationKeys() == nil ? layer.opacity : layer.presentation()?.opacity ?? layer.opacity
        layer.removeAllAnimations()
        layer.opacity = value
        guard duration > 0, from != value else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = value
        fade.duration = duration
        fade.beginTime = time
        fade.fillMode = .backwards
        fade.timingFunction = Motion.Fade.timing
        layer.add(fade, forKey: nil)
    }
}

private extension CueRig.Part {
    var order: Int { CueRig.Part.allCases.firstIndex(of: self)! }
}
