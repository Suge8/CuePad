import QuartzCore
import SwiftUI

/// 一趟飞行：窗口最底下那一层（`FlightAnchor.rootLayer`）上临时加一层（框、圆角、纸色、细边，里面可以有一张画面），从一处飞到另一处，
/// 停在那里，`dissolve` 时淡掉、撤走。都在渲染端走 `Motion.glide`（定长：飞到了才接着落内容），主线程不逐帧重排；
/// 画面按给的框摆，框比它小时裁掉，字不随框每帧缩放重排。`move` 从此刻屏上的样子（呈现值）接着飞向新的终点：飞到一半改去别处不跳。
/// 纸上可以再带一份内容（`second`）：一头露第一份、另一头露它（`FlightFrame.turned`），这一趟中段走的那份先淡掉、来的那份后淡出来
/// （`Motion.Glide.turnOut`、`turnIn`），纸上始终有字、不同时清楚地叠着两份。
/// 预览（`PreviewFlight`，飞缩略图）与宽屏的灵感卡（`CardFlight`，卡面与编辑器第一屏）共用。坐标是那一层的，也就是窗口坐标（Mac 原点在左下，iPad 在左上）。
/// Mac 挂在窗口边框视图的图层上、内容视图之上：加进内容视图（SwiftUI 的托管视图）里的画不出来，实测；加的是图层不是视图，
/// AppKit 不为它重排窗口、重算指针区域，打开那一帧少十几毫秒，实测。
@MainActor final class Flight {
    private let box = CALayer()
    private let picture = CALayer()
    private let second = CALayer()

    init(_ contents: Any? = nil, scale: CGFloat = 1, at frame: FlightFrame, in root: CALayer) {
        picture.contents = contents
        picture.contentsScale = scale
        for layer in [picture, second] { layer.contentsGravity = .resize }
        box.masksToBounds = true
        box.cornerCurve = .continuous
        box.borderWidth = 1
        box.zPosition = 1000
        box.addSublayer(picture)
        box.addSublayer(second)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        apply(frame)
        root.addSublayer(box)
        CATransaction.commit()
    }

    private func apply(_ frame: FlightFrame) {
        box.frame = frame.rect
        box.cornerRadius = frame.radius
        box.backgroundColor = frame.paper
        box.borderColor = frame.edge ?? CGColor(gray: 0, alpha: 0)
        picture.frame = (frame.page ?? frame.rect).offsetBy(dx: -frame.rect.minX, dy: -frame.rect.minY)
        picture.contentsRect = frame.shown
        second.frame = (frame.second ?? .zero).offsetBy(dx: -frame.rect.minX, dy: -frame.rect.minY)
        picture.opacity = frame.turned ? 0 : 1
        second.opacity = frame.turned ? 1 : 0
    }

    /// 第二份内容画好了（可以晚于起飞：它的位置与淡入早已随这一趟在走）。
    func load(second contents: CGImage, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        second.contents = contents
        second.contentsScale = scale
        CATransaction.commit()
    }

    /// 从此刻屏上的样子飞到 `frame`。`appearing`：整层同时淡出来（刚加上的从透明起，飞到一半改道的从此刻的透明度起）。
    /// `arrived`：渲染端飞完（或这一趟被下一次 `move` 换下、整层撤掉）时调。比按起飞时刻加时长推算准：动画从这一轮主线程提交才开始，
    /// 主线程忙时提交晚，推算的那一刻纸还没到。
    func move(to frame: FlightFrame, appearing: TimeInterval? = nil, arrived: (() -> Void)? = nil) {
        let shown = box.presentation(), now = shown ?? box, inner = picture.presentation() ?? picture, other = second.presentation() ?? second
        let start = (position: now.position, size: now.bounds.size, radius: now.cornerRadius, paper: now.backgroundColor, edge: now.borderColor,
                     opacity: shown?.opacity ?? 0, picture: inner.position, pictureSize: inner.bounds.size, crop: inner.contentsRect,
                     first: inner.opacity, second: other.position, secondSize: other.bounds.size, secondOpacity: other.opacity)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(arrived)
        apply(frame)
        box.add(Self.glide("position", Self.value(start.position)), forKey: "position")
        box.add(Self.glide("bounds.size", Self.value(start.size)), forKey: "size")
        box.add(Self.glide("cornerRadius", start.radius), forKey: "radius")
        if let paper = start.paper, let next = frame.paper, next != paper { box.add(Self.glide("backgroundColor", paper), forKey: "paper") }
        if let edge = start.edge { box.add(Self.glide("borderColor", edge), forKey: "edge") }
        picture.add(Self.glide("position", Self.value(start.picture)), forKey: "position")
        picture.add(Self.glide("bounds.size", Self.value(start.pictureSize)), forKey: "size")
        picture.add(Self.glide("contentsRect", Self.value(start.crop)), forKey: "shown")
        if frame.second != nil {
            second.add(Self.glide("position", Self.value(start.second)), forKey: "position")
            second.add(Self.glide("bounds.size", Self.value(start.secondSize)), forKey: "size")
            picture.add(Self.turn(from: start.first, to: picture.opacity), forKey: "turn")
            second.add(Self.turn(from: start.secondOpacity, to: second.opacity), forKey: "turn")
        }
        if let appearing, start.opacity < 1 { box.add(Self.fade(from: start.opacity, over: appearing), forKey: "appear") }
        CATransaction.commit()
    }

    func remove() { box.removeFromSuperlayer() }

    func dissolve(over duration: TimeInterval = Motion.Fade.duration) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { [box] in box.removeFromSuperlayer() }
        box.opacity = 0
        box.add(Self.fade(from: 1, over: duration), forKey: "fade")
        CATransaction.commit()
    }

    private static func fade(from opacity: Float, over duration: TimeInterval) -> CABasicAnimation {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity
        fade.duration = duration
        fade.timingFunction = Motion.Fade.timing
        return fade
    }

    /// 一份内容在这一趟中段淡掉或淡出来，头尾各自停着。
    private static func turn(from opacity: Float, to target: Float) -> CAKeyframeAnimation {
        let turn = CAKeyframeAnimation(keyPath: "opacity"), span = target < opacity ? Motion.Glide.turnOut : Motion.Glide.turnIn
        turn.values = [opacity, opacity, target, target]
        turn.keyTimes = [0, span.lowerBound, span.upperBound, 1].map { NSNumber(value: $0) }
        turn.duration = Motion.Glide.duration
        return turn
    }

    private static func glide(_ keyPath: String, _ value: Any) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = value
        animation.duration = Motion.Glide.duration
        animation.timingFunction = Motion.Glide.timing
        return animation
    }

    #if os(macOS)
    private static func value(_ point: CGPoint) -> NSValue { NSValue(point: point) }
    private static func value(_ size: CGSize) -> NSValue { NSValue(size: size) }
    private static func value(_ rect: CGRect) -> NSValue { NSValue(rect: rect) }
    #else
    private static func value(_ point: CGPoint) -> NSValue { NSValue(cgPoint: point) }
    private static func value(_ size: CGSize) -> NSValue { NSValue(cgSize: size) }
    private static func value(_ rect: CGRect) -> NSValue { NSValue(cgRect: rect) }
    #endif
}

/// 飞行一头的样子：框（`rect`）、画面摆在哪（`page`，nil 时铺满框）、露出画面的哪一块（`shown`）、纸色与细边；
/// 带第二份内容时它摆在哪（`second`）、这一头露的是不是它（`turned`）。
struct FlightFrame {
    var rect: CGRect
    var page: CGRect?
    var second: CGRect?
    var turned = false
    var paper: CGColor?
    var edge: CGColor?
    var radius: CGFloat = 0
    var shown = CGRect(x: 0, y: 0, width: 1, height: 1)

    init(filling rect: CGRect, radius: CGFloat = 0, with contents: Any, crop: Alignment) {
        self.rect = rect
        self.radius = radius
        let picture = Self.aspect(of: contents), box = rect.width / max(rect.height, 1)
        guard picture > 0, box > 0 else { return }
        if picture > box {
            let width = box / picture
            shown = CGRect(x: (1 - width) * Self.share(crop.horizontal == .leading, crop.horizontal == .trailing), y: 0, width: width, height: 1)
        } else {
            let height = picture / box
            shown = CGRect(x: 0, y: (1 - height) * Self.share(crop.vertical == .bottom, crop.vertical == .top), width: 1, height: height)
        }
    }

    init(rect: CGRect, paper: CGColor? = nil, edge: CGColor? = nil, radius: CGFloat = 0, shown: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)) {
        self.rect = rect
        self.paper = paper
        self.edge = edge
        self.radius = radius
        self.shown = shown
    }

    private static func share(_ low: Bool, _ high: Bool) -> CGFloat { low ? 0 : high ? 1 : 0.5 }

    static func aspect(of contents: Any) -> CGFloat {
        let (width, height) = if let surface = contents as? IOSurface { (surface.width, surface.height) }
            else { ((contents as! CGImage).width, (contents as! CGImage).height) }
        return CGFloat(width) / CGFloat(max(height, 1))
    }
}

/// 飞行认得的一头：不占地方、不接点按的平台视图，飞的那一下才量它在窗口里看得见的框，不给每一处挂几何读数。
class FlightAnchor: PlatformView {
    init() {
        super.init(frame: .zero)
        #if os(iOS)
        isUserInteractionEnabled = false
        #else
        wantsLayer = true
        #endif
    }

    required init?(coder: NSCoder) { fatalError() }

    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif

    /// 窗口最底下那一层：Mac 是窗口外框的层（工具栏与内容都在它下面），iOS 是窗口的层。在它里面量的框就是窗口坐标。
    #if os(iOS)
    static func rootLayer(of window: UIWindow) -> CALayer? { window.layer }
    #else
    static func rootLayer(of window: NSWindow) -> CALayer? { window.contentView?.superview?.layer }
    #endif

    /// 这一头在 `root` 里看得见的框：一路往上，藏着的、透明的（`seesThrough` 时不算透明）不算，被裁剪的层裁掉；看不见时 nil。
    func frame(in root: CALayer, seesThrough: Bool = false) -> CGRect? {
        #if os(iOS)
        var current = layer
        #else
        guard var current = layer else { return nil }
        #endif
        var rect = current.bounds
        while let parent = current.superlayer {
            guard !current.isHidden, seesThrough || current.opacity > 0.01 else { return nil }
            rect = current.convert(rect, to: parent)
            if parent.masksToBounds || parent === root { rect = rect.intersection(parent.bounds) }
            guard !rect.isEmpty else { return nil }
            if parent === root { return rect }
            current = parent
        }
        return nil
    }
}

/// 纸上的一份内容：一张图、它在屏上多大（点）、上面的字从哪一点起（点，图的左上角起算）。两份按字的起点对齐着飞（`CardFlight`）。
struct FlightFace {
    let image: CGImage
    let scale: CGFloat
    let text: CGPoint

    var size: CGSize { CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }
}
