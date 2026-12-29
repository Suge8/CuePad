import QuartzCore
import SwiftUI

/// 用 Core Animation 而不是 SwiftUI 的 repeatForever 或符号动效：后两者每帧都在 App 进程里重算，
/// 列表里有几个在工作的会话时，静止不动也要占约 9% CPU；CA 的动画交给渲染服务，App 进程不参与，离屏不画。
/// 许不许放看 `Motion.loops`，不许时调用方换静止的样子；页藏起时自己停（`LoopHost`）。
struct LoopLayer {
    enum Kind: Equatable {
        case orbit
        case voice(VoiceRibbon)
        case flight
        case sheen
        /// 一整句字上慢慢流过的一道光：柔、匀速，不催人
        case glide
        case pulse
        case aura(radius: CGFloat)
    }

    /// 常驻循环最高几帧：慢的呼吸、眨眼、转圈到 30 帧看不出差别，渲染服务少画一半
    nonisolated static let frameRate: Float = 30

    let kind: Kind
    let color: Color

    final class Host: LoopHost {
        private(set) var kind: Kind?
        private var color: CGColor?

        func show(_ kind: Kind, color: CGColor?) {
            guard kind != self.kind || color != self.color else { return }
            if case .voice = kind, case .voice = self.kind {
                self.kind = kind
            } else if kind != self.kind {
                self.kind = kind
                root.sublayers?.forEach { $0.removeFromSuperlayer() }
                root.addSublayer(Self.make(kind))
            }
            self.color = color
            place()
        }

        override func place() {
            guard let loop = root.sublayers?.first, let kind else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let bounds = root.bounds
            switch kind {
            case .voice(let ribbon):
                (loop as? VoiceRibbonLayer)?.show(ribbon, in: bounds, color: color)
            case .orbit:
                loop.frame = bounds
                let width = min(bounds.width, bounds.height) * 0.14
                let ring = CGPath(ellipseIn: CGRect(origin: .zero, size: bounds.size).insetBy(dx: width / 2, dy: width / 2), transform: nil)
                for (index, shape) in (loop.sublayers ?? []).compactMap({ $0 as? CAShapeLayer }).enumerated() {
                    shape.frame = loop.bounds
                    shape.path = ring
                    shape.lineWidth = width
                    shape.strokeColor = index == 0 ? color?.copy(alpha: (color?.alpha ?? 1) * 0.22) : color
                }
            case .flight:
                loop.frame = bounds
                guard let plane = loop.sublayers?.first, let mask = plane.mask else { break }
                let side = min(bounds.width, bounds.height)
                plane.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
                plane.backgroundColor = color
                guard mask.frame.size != plane.bounds.size || mask.contentsScale != displayScale else { break }
                mask.frame = plane.bounds
                mask.contentsScale = displayScale
                mask.contents = Self.plane(side: side, scale: displayScale)
                Self.fly(plane, side: side)
            case .pulse:
                loop.frame = bounds
                loop.backgroundColor = color
            case .aura(let radius):
                Self.layoutAura(loop, in: bounds, radius: radius, color: color)
            case .sheen:
                let band = bounds.width * 0.5
                loop.bounds = CGRect(x: 0, y: 0, width: band, height: bounds.height)
                loop.position = CGPoint(x: -band / 2, y: bounds.midY)
                (loop as? CAGradientLayer)?.colors = [color?.copy(alpha: 0), color, color?.copy(alpha: 0)].compactMap { $0 }
                Self.loop("position.x", every: 1.8, additive: true, on: loop) { UnitCurve.easeInOut.value(at: $0) * (bounds.width + band) }
            case .glide:
                let band = bounds.width * 0.7
                loop.bounds = CGRect(x: 0, y: 0, width: band, height: bounds.height)
                loop.position = CGPoint(x: -band / 2, y: bounds.midY)
                (loop as? CAGradientLayer)?.colors = (0...8).compactMap { color?.copy(alpha: Self.breath(Double($0) / 8)) }
                Self.loop("position.x", every: 4.8, additive: true, on: loop) { $0 * (bounds.width + band) }
            }
            CATransaction.commit()
        }

        private static func make(_ kind: Kind) -> CALayer {
            switch kind {
            case .voice:
                return VoiceRibbonLayer()
            case .orbit:
                let layer = CALayer()
                let track = CAShapeLayer(), arc = CAShapeLayer()
                for shape in [track, arc] {
                    shape.fillColor = nil
                    shape.lineCap = .round
                    layer.addSublayer(shape)
                }
                arc.strokeEnd = 0.3
                loop("transform.rotation.z", every: 1.1, on: layer) { $0 * 2 * .pi }
                return layer
            case .flight:
                let layer = CALayer()
                layer.masksToBounds = true
                let plane = CALayer()
                plane.mask = CALayer()
                layer.addSublayer(plane)
                return layer
            case .pulse:
                let layer = CALayer()
                loop("opacity", every: 1.4, on: layer) { 0.55 * breath($0) }
                return layer
            case .aura:
                return makeAura()
            case .sheen, .glide:
                let layer = CAGradientLayer()
                layer.startPoint = CGPoint(x: 0, y: 0.5)
                layer.endPoint = CGPoint(x: 1, y: 0.5)
                return layer
            }
        }

        /// 挂一条常驻循环：`value` 按一圈走到哪（0..<1）给这一刻的样子，按 `frameRate` 取好一圈、逐帧跳（`CAKeyframeAnimation.steps`）。
        /// 退到后台再回来时不被系统摘掉；起点都是层时间的零点，
        /// 同屏同一种循环（两只头像的眨眼、一列心电线）同相——各从自己建出来那一刻起跳的话，两只头像各眨各的，读成两个角色。
        /// 不把此刻换算成层时间来对齐：iOS 在启动时给窗口的根层设一个 `timeOffset`（实测 −0.13 秒），之前挂上的与之后挂上的就差开了。
        static func loop(
            _ keyPath: String, every period: Double, frameRate: Float = LoopLayer.frameRate, offset: Double = 0, additive: Bool = false,
            key: String = "loop", on layer: CALayer, _ value: (Double) -> Any
        ) {
            layer.add(lap(keyPath, every: period, frameRate: frameRate, offset: offset, additive: additive, value), forKey: key)
        }

        /// 只烘不挂：几层放同一圈、各从自己那一处起（`timeOffset`）时烘一份就够。
        static func lap(
            _ keyPath: String, every period: Double, frameRate: Float = LoopLayer.frameRate, offset: Double = 0, additive: Bool = false, _ value: (Double) -> Any
        ) -> CAKeyframeAnimation {
            let count = max(1, Int((period * Double(frameRate)).rounded()))
            let loop = CAKeyframeAnimation.steps(keyPath, (0..<count).map { value(Double($0) / Double(count)) }, over: period)
            loop.repeatCount = .infinity
            loop.isRemovedOnCompletion = false
            loop.isAdditive = additive
            loop.preferredFrameRateRange = CAFrameRateRange(minimum: min(10, frameRate), maximum: frameRate, preferred: frameRate)
            loop.beginTime = zero
            loop.timeOffset = offset
            return loop
        }

        /// 一呼一吸：0 起，半圈到 1，再回来
        static func breath(_ t: Double) -> Double { UnitCurve.easeInOut.value(at: t < 0.5 ? 2 * t : 2 - 2 * t) }

        /// `beginTime` 写 0 是"加上的那一刻"，不是零点（同 `AVCoreAnimationBeginTimeAtZero`）
        private static let zero: CFTimeInterval = 1e-100
    }
}

extension CAKeyframeAnimation {
    /// 逐帧跳、不在两帧之间插。常驻循环的帧率只能这样限：Mac 不认 `preferredFrameRateRange`（macOS 27.3、60 Hz 实测：请求 10 帧照样每秒变 55 次），
    /// 插值的动画每次刷新都变，压着的玻璃连同取景与模糊跟着整块重做——1440×900 的窗口里，栏头与标题上两只小头像让 WindowServer 多占约 16% 显卡。
    nonisolated static func steps(_ keyPath: String, _ values: [Any], over duration: Double) -> CAKeyframeAnimation {
        let steps = CAKeyframeAnimation(keyPath: keyPath)
        steps.values = values
        // 关键时刻比值多一个（末尾的 1）
        steps.keyTimes = (0...values.count).map { NSNumber(value: Double($0) / Double(values.count)) }
        steps.calculationMode = .discrete
        steps.duration = duration
        return steps
    }
}

#if os(iOS)
extension LoopLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateUIView(_ host: Host, context: Context) { host.show(kind, color: color.resolve(in: context.environment).cgColor) }
}
#else
extension LoopLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(in: context.environment.pageActivity) }
    func updateNSView(_ host: Host, context: Context) { host.show(kind, color: color.resolve(in: context.environment).cgColor) }
}
#endif

/// 由渲染服务放的那几种动画共用的底座：不接点按，坐标两端都 y 朝下（路径、位移、转角同一套；`contents` 的位图不随之颠倒），排版定下来就摆（`place`）。
/// 给了 `activity` 的，那一页藏起时整层停表、露出来接着走。由它自己听，不经界面更新：平台视图每更新一次，所在那张卡里的字都跟着重量一遍，
/// 一次换页页上十几颗小动画就是一千多万条指令。也不能靠"藏着系统就不画"：外层透明、隐藏时渲染服务照样在算（macOS 27.3 实测），停表才不算。
class LoopHost: PlatformView {
    private let activity: PageActivity?

    init(in activity: PageActivity?) {
        self.activity = activity
        super.init(frame: .zero)
        #if os(iOS)
        isUserInteractionEnabled = false
        #else
        wantsLayer = true
        #endif
        follow()
    }

    required init?(coder: NSCoder) { fatalError() }

    func place() {}

    private func follow() {
        guard let activity else { return }
        let shown = withObservationTracking { activity.active } onChange: { [weak self] in Task { @MainActor [weak self] in self?.follow() } }
        // 只把速度归零，层的时间也归了零：正淡出的那一下，画面先跳回起点
        (root.timeOffset, root.speed) = shown ? (0, 1) : (root.convertTime(CACurrentMediaTime(), from: nil), 0)
    }

    #if os(iOS)
    final var root: CALayer { layer }
    final var displayScale: CGFloat { traitCollection.displayScale }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }
    #else
    final var root: CALayer { layer! }
    final var displayScale: CGFloat { window?.backingScaleFactor ?? 2 }

    final func setNeedsLayout() { needsLayout = true }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        place()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif
}

extension Motion {
    /// 常驻循环此刻许不许放，全 App 只这一条：减弱动态效果、省电模式时不放。
    /// 不看 `scenePhase`：Mac 的窗口由 AppKit 托管、没有 SwiftUI 场景，它一直不是 active，看它的动效在 Mac 上永远不动；
    /// 也不看窗口有没有焦点：人在别的 App 里瞟一眼，在做事的就该在动。
    @MainActor static var loops: Bool { !reduced && !LowPowerMode.shared.isOn }
}

enum LoopPlay {
    case going
    /// 停在眼前这一刻：页藏起时。那一下它还在滑走、淡出，换成别的样子看得见它跳一下
    case paused
    /// 静止的样子：不许放（`Motion.loops`）时
    case still
}

/// 自己管停不停的那几处（头像 Cue，与在 App 进程里逐帧画的角色、出字、思考条、声纹取的声音）此刻怎么放。别的只看 `Motion.loops`，页藏起时由 `LoopHost` 停。
@propertyWrapper struct LoopsPlay: DynamicProperty {
    @PageActive private var pageActive

    var wrappedValue: LoopPlay { !Motion.loops ? .still : pageActive ? .going : .paused }
}

@Observable private final class LowPowerMode {
    static let shared = LowPowerMode()
    private(set) var isOn: Bool

    private init() {
        let changes = NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange)
        isOn = ProcessInfo.processInfo.isLowPowerModeEnabled
        Task {
            for await _ in changes {
                isOn = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }
}
