import CueStore
import SwiftUI

/// Cue 页底下的天是谁画的：手机上页自己画；宽屏里整个窗口已经是一片天（`WideSky`），右栏里的页只摆 Cue 本人；
/// 右栏放不下、拉出来盖在纸上时（抽屉），它带着自己那一块天。
enum SkyGround {
    case page, window, drawer

    /// 这一块的底边到云面。inset 是底边往上那一截安全区
    fileprivate func floor(_ inset: CGFloat) -> CGFloat {
        switch self {
        case .page: CueSky.Sky.floor + inset
        case .window: CueSky.windowFloor
        case .drawer: CueSky.windowFloor - CuePanel.float
        }
    }

    /// 页里能排东西的底（安全区的上沿）到 Cue 的头顶：它顶着的东西下沿搁在这。只分醒着、睡着两处：醒着时换一拍头顶差不了几点，不跟着上下挪。
    /// 从云面往上量再扣掉安全区：宽屏里云面跟着窗底走，iPad 的横条把能排的底抬高了，不扣的话纸和头之间空出那一截。
    func crown(_ inset: CGFloat, asleep: Bool) -> CGFloat { floor(inset) - inset + CueSky.tall(asleep: asleep) }
}

extension EnvironmentValues {
    @Entry var skyGround = SkyGround.page
}

/// Cue 页一直铺着的底：按时段的天空，Cue 本人（会动的那只头像放大，`CueAvatar.Size.stage`）歇在回复框上方那朵云上。它是背景，对话从它上面滑过，不接点击、读屏不读。
/// 有对话时它沉进云里、停住（不在看不见的地方接着动），拉着换面时跟着手沉下去、升上来：对话贴着回复框往上排（`ChatScroll` 的底部对齐），一条就压在它身上；对话空了再冒出来。
/// 云与小人按页的大小定位，不跟回复框的高：回复框长高或卡升起时盖住它，不挪云——天空换一次位置就要整张重画一遍（`SkyImage`）。
struct CueSky: View {
    let cue: CueWatch
    /// 举着等你的那一面里它站哪（`CueOnCard`、`CueRest` 排出来的那一格）；没有就站在云上
    let stand: CueStand?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.skyGround) private var ground

    #if os(iOS)
    @Environment(\.narrowBar) private var bar
    /// 举着记忆、手机的键盘上来了：纸占满键盘以上，它沉进云里（不沉的话头顶从纸和键盘的缝里露出一截），键盘下去再钻出来把纸顶住
    private var ducks: Bool { cue.face == .memory && bar?.up == false }
    /// 手机上键盘不在时底边那一截安全区
    private var keyless: CGFloat? { bar?.floor }
    #else
    private let ducks = false, keyless: CGFloat? = nil
    #endif

    var body: some View {
        GeometryReader { room in
            let inset = room.safeAreaInsets
            let size = CGSize(width: room.size.width + inset.leading + inset.trailing, height: room.size.height + inset.top + inset.bottom)
            let period = CueSky.period(dark: palette.dark), still = Sky(size, floor: ground.floor(keyless ?? inset.bottom), period: period)
            // 举着记忆时纸占满键盘以上，它站着的那朵云不跟键盘走
            let sky = cue.face == .memory ? still : Sky(size, floor: ground.floor(inset.bottom), period: period)
            ZStack(alignment: .topLeading) {
                switch ground {
                case .page:
                    // 只照键盘不在时画一张，底下多画出键盘那么高一截；键盘来去整张跟着走，不重画、不换景
                    SkyImage(asset: still.asset, placement: still.placement, size: CGSize(width: size.width, height: size.height * (keyless == nil ? 1 : 1.42)), horizon: still.perch) { image, grain in
                        CueCloud.Cut.shared.take(from: image, grain: grain, surface: CGPoint(x: size.width / 2, y: still.perch))
                        CueOpening.shared.drewSky()
                    }
                    .offset(y: sky.perch - still.perch)
                case .drawer:
                    // 与窗口那张对着同一个右下角：抽屉自己四边各让了一截（`CuePanel.float`）
                    WindowSky(window: CGSize(width: size.width + 2 * CuePanel.float, height: size.height + 2 * CuePanel.float)).offset(x: -CuePanel.float, y: -CuePanel.float)
                case .window: EmptyView()
                }
                if cue.asleep, ground != .window { palette.backdrop }
                figure(sky, at: stand.map { room[$0.place].offsetBy(dx: inset.leading, dy: inset.top) })
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .offset(x: -inset.leading, y: -inset.top)
        }
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    @ViewBuilder private func ring(front: Bool) -> some View {
        if let orbit = stand?.orbit {
            CueOrbitView(orbit: orbit, front: front).pageActive(cue.face == .hold).modifier(Behind(cue: cue)).transition(.opacity)
        }
    }

    private func figure(_ sky: Sky, at place: CGRect?) -> some View {
        // 取景底在云面以下多少
        let side = Self.side * sky.scale, below = Self.sink + side * (1 - Self.feet), bottom = sky.perch + below
        let stance = Stance(ground: stand == nil ? .cloud : stand?.orbit == nil ? .card : .rest, foot: place?.maxY ?? bottom)
        return ZStack {
            // 沉下去也留着：每次翻回来都新建一只，那一下的主线程有六分之一花在它身上
            if cue.perched || workspace.prewarmed {
                CueAvatar(cue.beat, size: .stage, plate: false, cue: cue)
                    .scaleEffect(sky.scale)
                    .frame(width: side, height: side)
                    .background { ring(front: false) }
                    .background(alignment: .bottom) {
                        if stand != nil { CueCloud().offset(y: CueCloud.size.height - CueCloud.surface - below).transition(.opacity) }
                    }
                    .overlay { ring(front: true) }
                    .relaySpot(cue: cue.perched ? .perch : nil)
                    .pageActive(cue.perched)
                    .modifier(Sinking(cue: cue, ducks: ducks, depth: side, cloud: bottom, stance: stance, size: (place?.width ?? side) / side))
            }
        }
        .frame(width: side, height: side)
        .position(x: sky.size.width / 2, y: -side / 2)
        .mask(alignment: .top) { Rectangle().frame(height: bottom) }
        .animation(Motion.travel ?? Motion.fade, value: cue.untalked)
    }
}

/// 它站在哪、取景底落在哪。读到的是那一格此刻画在哪（卡正动着就逐帧报来），照着画就同卡一起走；再给它一条动画，它就追着卡跑，脚陷进卡里。
private struct Stance: Equatable {
    /// 云上、卡上、没有等你的事时正中那朵云上
    enum Ground { case cloud, card, rest }

    let ground: Ground
    let foot: CGFloat
}

/// 沉进云里几成，跟着两面走到哪；还没有对话时一直站着。只在举着等你的那一面离开云面：去对话时沉进云里，举记忆时站回云上。
private struct Sinking: ViewModifier {
    let cue: CueWatch
    let ducks: Bool
    let depth: CGFloat
    /// 站在云上时取景底在哪
    let cloud: CGFloat
    let stance: Stance
    let size: CGFloat
    @State private var walk = Walk(steps: 0, way: 0)

    func body(content: Content) -> some View {
        let up = ducks ? 0 : cue.untalked ? 1 : 1 - cue.shown(.talk), away = cue.shown(.hold)
        content.scaleEffect(1 + (size - 1) * away, anchor: .bottom)
            .offset(y: cloud + (stance.foot - cloud) * away + (Motion.reduced ? 0 : depth * (1 - up)))
            .opacity(Motion.reduced ? up : 1).turning(with: cue)
            .animation(Motion.travel ?? Motion.fade, value: ducks)
            .modifier(Walking(done: walk.steps, walk: walk)).animation(away > 0 ? Motion.travel : nil, value: walk)
            .onChange(of: stance) { old, new in
                if old.ground != new.ground { walk = Walk(steps: walk.steps + 1, way: away * (old.foot - new.foot)) }
            }
    }
}

/// 换了一处站：第几回、从多远走过来
private struct Walk: Equatable {
    var steps: CGFloat
    var way: CGFloat
}

/// 走过去的路上还差多少，单独加在位置上：要去的那一处自己也在动（卡正升起来），走完正好落在上面
private struct Walking: ViewModifier, Animatable {
    var done: CGFloat
    let walk: Walk
    var animatableData: CGFloat {
        get { done }
        set { done = newValue }
    }

    func body(content: Content) -> some View { content.offset(y: walk.way * (walk.steps - done)) }
}

extension CueSky {
    /// 页底到云面（Cue 脚下）的距离、Cue 的取景顶到云面的高：欢迎页的字排在这之上。
    static var reach: CGFloat { Sky.floor + side * feet }
    /// 云面到 Cue 的头顶
    fileprivate static func tall(asleep: Bool) -> CGFloat { side * (feet - tier.crown(asleep ? .away : .waiting)) - sink }
    /// 宽屏窗口里云面离窗底多高：右栏四边让出的那一截加上手机上的那一截，两处 Cue 离回复框一样远。
    static let windowFloor = Sky.floor + CuePanel.float

    static let side = CueAvatar.Size.stage.side
    /// 脚踩的线在取景里的高度（占边长）：脚落在云面上
    private static let feet = tier.ground
    private static let tier = CueLine.Tier(side: side)
    /// 脚陷进云面多少：站在云里，不是浮在云顶那排松散的颗粒上
    private static let sink: CGFloat = 6

    struct Sky {
        /// 页底到云面：一只空着的回复框加上它下面的边。
        static let floor: CGFloat = 112
        /// 横屏、竖屏那两张图的高宽比。
        static let wideAspect: CGFloat = 941 / 1672
        static let tallAspect: CGFloat = 1.5
        /// 云面在图里的高度（占图高的几成），两种图同一处。
        static let line: CGFloat = 0.35

        let asset: String
        let size: CGSize
        let placement: CGRect
        let perch: CGFloat
        let scale: CGFloat

        init(_ size: CGSize, floor: CGFloat, period: SkyPeriod) {
            self.size = size
            let wide = size.width > size.height
            asset = period.asset(wide: wide)
            let aspect = wide ? Self.wideAspect : Self.tallAspect
            perch = max(CueSky.side * CueSky.feet, size.height - floor)
            scale = min(1, size.width / 320)
            let height = max(size.width * aspect, perch / Self.line, (size.height - perch) / (1 - Self.line))
            let width = height / aspect
            placement = CGRect(x: (size.width - width) / 2, y: perch - height * Self.line, width: width, height: height)
        }
    }

    /// 此刻是哪一段。读它的几处（天空、手机侧栏底下的天色、状态栏的字、底栏的墨）看的是同一个钟（`Hour`），到整点一起换：
    /// 各取各的"现在"时，谁碰巧重算谁先换（天换暗了，状态栏还是黑字，等到下一次换页）。
    static func period(dark: Bool) -> SkyPeriod {
        if let pinned = DebugHooks.sky { return pinned }
        return SkyPeriod(dark: dark, hour: Hour.shared.now)
    }

    /// 当地此刻几点，整点才变。睡到下一个整点；挂起、合盖期间过了点的，回来那一下就补上（连续的钟）。
    @Observable fileprivate final class Hour {
        static let shared = Hour()
        private(set) var now = Calendar.current.component(.hour, from: .now)

        private init() {
            Task {
                while let next = Calendar.current.nextDate(after: .now, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) {
                    try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow), clock: .continuous)
                    now = Calendar.current.component(.hour, from: .now)
                }
            }
        }
    }
}
