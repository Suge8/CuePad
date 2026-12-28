import QuartzCore
import SwiftUI

/// 开门：每次冷启动，窗口先是启动屏那一幕（图标的墨色、正中两行米白的像素字标、Cue 站在字上，iOS 的启动屏就是它：`LaunchBackground`、`LaunchStage`），
/// 两者与这里盖的第一帧要一模一样，接缝才看不出。模拟器的 splashboardd 把资源目录缓存在内存里、重装也不重读（装的路径不变）：
/// 改了这两样，要 kill -9 它（普通的结束信号它不理，launchd 会再起）并删掉 App 数据目录下 Library/SplashBoard/Snapshots 里的旧图，才看得到新的启动屏。
/// App 接手后点阵屏亮起来（`OpeningLight`）；光扫完、Cue 页的天空也第一次画好后开门：墨色连点阵与字标从 Cue 身上碎成方格、由近及远散开，前沿一圈是签名色；
/// 整个窗口从近处退回原位，Cue 蹲一下、跳着落回它住的地方（空着的 Cue 页落在云上，否则落进头像，`relaySpot(cue:)`）。
/// Cue 是头像那份几何（`CueLine`）画成的三张图：站着（启动屏上那张）、跳起（站着的拉长、竖起耳朵、收起腿，`CueLine.leap`）、落地（落点那只头像此刻这一拍、那么大，露出来时一模一样）。
/// 一个进程只放一次：回前台、开第二个窗口都不放。降低动态效果时墨色直接淡掉。
/// 画法同接力（`CueRelayStage`）：整块交给 Core Animation，盖在窗口最底层之上；冷启动时主线程正忙，逐帧不经 App 进程才不掉帧。
/// 墨色、镜头、小人都取自同一条时间线（`OpeningDoor`），采成关键帧一次交出去。
@Observable
final class CueOpening {
    static let shared = CueOpening()

    enum Phase: Equatable {
        case shut
        /// beat：落地那张图画的是落点那只头像量的那一刻的哪一拍
        case opening(landing: CueSpot?, beat: CueBeat?)
        case open

        /// Cue 还没落下时它要落的那处藏着；门开之前哪处都藏着（落点等门开那一刻才量）。
        func hides(_ spot: CueSpot) -> Bool {
            switch self {
            case .shut: true
            case .opening(let landing, _): landing == spot
            case .open: false
            }
        }

        /// 藏着的落点停在落地那张图那一拍：之后拍变了，露出来时照常换拍过去（`CueLineRigView`），不跳
        func held(_ spot: CueSpot) -> CueBeat? {
            guard case .opening(let landing, let beat) = self, landing == spot else { return nil }
            return beat
        }
    }

    /// 先存下再通知，与 `@Observable` 自己写的相反：SwiftUI 收到通知时可能当场就重算，读到的还是旧值，存下之后不再有人通知它。
    /// 门开了是最后一次写，丢了就没有下一次：等它落下才露出来的（云上的 Cue、要你定的那几张卡）会一直藏着。
    private(set) var phase: Phase {
        get { access(keyPath: \.phase); return current }
        set { current = newValue; withMutation(keyPath: \.phase) {} }
    }
    @ObservationIgnored private var current = Phase.shut
    @ObservationIgnored private var began = false
    @ObservationIgnored private var skyDrawn = false
    @ObservationIgnored private var waiting: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var curtain: OpeningCurtain?

    func drewSky() {
        skyDrawn = true
        release()
    }

    private func release() {
        waiting?.resume()
        waiting = nil
    }

    fileprivate func play(
        in window: AnyObject, root: CALayer, world: CALayer?, scale: CGFloat, ink: CGColor, edge: CGColor, palette: Palette
    ) {
        guard !began else { return }
        began = true
        if Motion.reduced { phase = .open }
        let up = RelayFlight.up(in: root), stage = OpeningDoor.Stage(in: root.bounds, scale: scale, up: up), paint = OpeningLight.Paint.launch
        let curtain = OpeningCurtain(
            root: root, world: world, ink: ink, cue: Self.standing(scale: scale), stage: stage, mark: OpeningLight.still(paint), up: up, breathes: !Motion.reduced)
        self.curtain = curtain
        let pixels = (ink: OpeningDoor.pixel(OpeningDoor.rgb(ink)), edge: OpeningDoor.pixel(OpeningDoor.rgb(edge)))
        // 在外面开：放进下面那个 Task 里再开，调试版一启动就崩在任务分配器上（"freed pointer was not the last allocation"，Swift 6.4）。
        let motion = Motion.reduced ? nil : (
            light: Task.detached { OpeningLight(grid: stage.grid, paint: paint).frames(scale: scale) },
            veils: Task.detached { OpeningDoor.veil(on: stage.grid, from: stage.heart, ink: pixels.ink, edge: pixels.edge) })
        Task {
            defer { self.curtain = nil }
            let clock = ContinuousClock(), deadline = clock.now + OpeningDoor.patience
            guard let motion else {
                await sky(by: deadline)
                await NextFrame.drawn()
                return await curtain.fade()
            }
            curtain.glow(await motion.light.value)
            try? await clock.sleep(for: .seconds(OpeningLight.sweep))
            await sky(by: deadline)
            let veils = await motion.veils.value
            await NextFrame.drawn()
            let landing = Self.landing(in: window, under: curtain), scale = scale * curtain.zoom
            let door = OpeningDoor(start: stage.cue, up: up, landing: landing)
            let reach = landing.map { max(1, $0.frame.width / stage.cue.width) } ?? 1
            let jump = Self.figure(.resting, pose: CueLine.leap, side: stage.cue.width, scale: scale * reach, palette: palette)
            let land = landing.map { Self.figure($0.beat, side: $0.frame.width, scale: scale, palette: palette) }
            phase = .opening(landing: landing?.spot, beat: landing?.beat)
            await curtain.open(door, veils: veils, jump: jump, land: land)
            phase = .open
            await NextFrame.drawn()
            curtain.remove()
        }
    }

    /// 窗口改了大小。门还合着就跟着铺满；门已经开了，落点与镜头都按原来的窗口排好、交给了渲染服务，当场收场，不让 Cue 落错地方。
    fileprivate func follow(_ root: CALayer) {
        guard let curtain, curtain.root === root, !curtain.fills else { return }
        if case .opening = current { curtain.remove() } else { curtain.fill() }
    }

    private func sky(by deadline: ContinuousClock.Instant) async {
        guard !skyDrawn else { return }
        await withCheckedContinuation { continuation in
            waiting = continuation
            Task {
                try? await Task.sleep(until: deadline)
                release()
            }
        }
    }

    /// 落在哪：云上的 Cue 在就落它身上，否则落进看得见的那个头像。
    private static func landing(in window: AnyObject, under curtain: OpeningCurtain) -> OpeningDoor.Landing? {
        let spots = RelayAnchorView.all(in: window).compactMap { anchor -> OpeningDoor.Landing? in
            guard case .cue(let spot, let beat) = anchor.role, let frame = anchor.frame(in: curtain.root) else { return nil }
            return OpeningDoor.Landing(spot: spot, beat: beat, frame: curtain.convert(frame))
        }
        return spots.max { $0.spot.rawValue < $1.spot.rawValue }
    }
}

extension CueOpening {
    /// 头像 Cue 这一拍静止的样子画成一张图，边长 side、四边带出 `CueLineFace.bleed`（小记号）：图摆在取景放出这一圈的方框里（`bled`）
    static func figure(_ beat: CueBeat, pose: CueLine.Params? = nil, side: CGFloat, scale: CGFloat, palette: Palette) -> CGImage {
        let renderer = ImageRenderer(content: CueLineFace(beat, pose: pose).frame(width: side, height: side).padding(side * CueLineFace.bleed)
            .environment(\.colorScheme, palette.dark ? .dark : .light))
        renderer.scale = scale
        return renderer.cgImage!
    }

    static func bled(_ cue: CGRect) -> CGRect { cue.insetBy(dx: -cue.width * CueLineFace.bleed, dy: -cue.height * CueLineFace.bleed) }

    /// 启动屏上站着的那张（iOS 的启动图也是它，`LaunchArt`）：启动屏不分深浅，固定一套颜色
    static func standing(scale: CGFloat) -> CGImage { figure(.resting, side: OpeningDoor.cue.width, scale: scale, palette: Palette(dark: false)) }
}

extension View {
    /// 挂在窗口的根上：第一次进窗口就把墨色盖上（与启动屏同一帧接上），之后照 `CueOpening` 开门。
    func cueOpening() -> some View { modifier(OpeningStage()) }
}

private struct OpeningStage: ViewModifier {
    func body(content: Content) -> some View {
        content.background { OpeningProbe() }.debugSettling(CueOpening.shared.phase != .open)
    }
}

private struct OpeningProbe {
    final class Probe: PlatformView {
        var edge = CGColor(gray: 0, alpha: 1)
        var palette = Palette(dark: false)

        #if os(iOS)
        override func layoutSubviews() {
            super.layoutSubviews()
            if let window { CueOpening.shared.follow(window.layer) }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { return }
            let ink = UIColor(named: "LaunchBackground")!.resolvedColor(with: window.windowScene!.screen.traitCollection).cgColor
            CueOpening.shared.play(
                in: window, root: window.layer, world: window.rootViewController?.view.layer, scale: window.windowScene!.screen.scale, ink: ink, edge: edge,
                palette: palette)
        }
        #else
        override func layout() {
            super.layout()
            if let window, let root = FlightAnchor.rootLayer(of: window) { CueOpening.shared.follow(root) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let root = FlightAnchor.rootLayer(of: window) else { return }
            var ink = CGColor(gray: 0, alpha: 1)
            window.effectiveAppearance.performAsCurrentDrawingAppearance { ink = NSColor(named: "LaunchBackground")!.cgColor }
            CueOpening.shared.play(
                in: window, root: root, world: window.contentView?.layer, scale: window.backingScaleFactor, ink: ink, edge: edge,
                palette: palette)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        #endif
    }
}

#if os(iOS)
extension OpeningProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.isUserInteractionEnabled = false
        probe.edge = context.environment.palette.signature.resolve(in: context.environment).cgColor
        probe.palette = context.environment.palette
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {}
}
#else
extension OpeningProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.edge = context.environment.palette.signature.resolve(in: context.environment).cgColor
        probe.palette = context.environment.palette
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {}
}
#endif
