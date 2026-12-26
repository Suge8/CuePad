import QuartzCore
import SwiftUI

/// 用 Core Animation 而不是 SwiftUI 的 repeatForever 或符号动效：后两者每帧都在 App 进程里重算，
/// 列表里有几个在工作的会话时，静止不动也要占约 9% CPU；CA 的动画交给渲染服务，App 进程不参与，离屏不画。
/// 放不放只看 `LoopsPlay`，不放时调用方换静止的样子。
struct LoopLayer {
    enum Kind: Equatable {
        case orbit
        case voice(VoiceRibbon)
        case flight
        case sheen
        case pulse
        case aura(radius: CGFloat)
    }

    /// 常驻循环最高几帧：慢的呼吸、眨眼、转圈到 30 帧看不出差别，渲染服务少画一半
    nonisolated static let frameRate: Float = 30

    let kind: Kind
    let color: Color

    final class Host: LoopHostBase {
        private(set) var kind: Kind?
        private var color: CGColor?

        #if os(iOS)
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layoutLoop()
        }

        private var root: CALayer { layer }
        private var displayScale: CGFloat { traitCollection.displayScale }
        #else
        override init(frame: CGRect) {
            super.init(frame: frame)
            wantsLayer = true
        }

        /// 层的坐标与 iOS 一样 y 朝下：路径、位移、转角两端同一套，不再各处分平台翻（`contents` 的位图不随之颠倒）。
        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            layoutLoop()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var root: CALayer { layer! }
        private var displayScale: CGFloat { window?.backingScaleFactor ?? 2 }
        #endif

        required init?(coder: NSCoder) { fatalError() }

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
            layoutLoop()
        }

        private func layoutLoop() {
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
            case .sheen:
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
            let count = max(1, Int((period * Double(frameRate)).rounded()))
            let loop = CAKeyframeAnimation.steps(keyPath, (0..<count).map { value(Double($0) / Double(count)) }, over: period)
            loop.repeatCount = .infinity
            loop.isRemovedOnCompletion = false
            loop.isAdditive = additive
            loop.preferredFrameRateRange = CAFrameRateRange(minimum: min(10, frameRate), maximum: frameRate, preferred: frameRate)
            loop.beginTime = zero
            loop.timeOffset = offset
            layer.add(loop, forKey: key)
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
typealias LoopHostBase = UIView
extension LoopLayer: UIViewRepresentable {
    func makeUIView(context: Context) -> Host { Host(frame: .zero) }
    func updateUIView(_ host: Host, context: Context) { host.show(kind, color: color.resolve(in: context.environment).cgColor) }
}
#else
typealias LoopHostBase = NSView
extension LoopLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> Host { Host(frame: .zero) }
    func updateNSView(_ host: Host, context: Context) { host.show(kind, color: color.resolve(in: context.environment).cgColor) }
}
#endif

/// 常驻循环动效（`LoopLayer`）此刻放不放，全 App 只这一条：减弱动态效果、省电模式、页不在前台（`pageActive`）时不放。
/// 不看 `scenePhase`：Mac 的窗口由 AppKit 托管、没有 SwiftUI 场景，它一直不是 active，看它的动效在 Mac 上永远不动；
/// 也不看窗口有没有焦点：人在别的 App 里瞟一眼，在做事的就该在动。出屏、iOS 进后台的层渲染服务本来不画。
@propertyWrapper struct LoopsPlay: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @PageActive private var pageActive

    var wrappedValue: Bool { pageActive && !reduceMotion && !LowPowerMode.shared.isOn }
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
