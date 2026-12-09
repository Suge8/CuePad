import CueStore
import SwiftUI

/// Cue 页一直铺着的底：按时段的天空，Cue 本人（会动的那只头像放大，`CueAvatar.Size.stage`）歇在回复框上方那朵云上。它是背景，对话从它上面滑过，不接点击、读屏不读。
/// 有对话时它沉进云里、拿掉（不在看不见的地方接着动）：对话贴着回复框往上排（`ChatScroll` 的底部对齐），一条就压在它身上；对话空了再冒出来。
/// 云与小人按页的大小定位，不跟回复框的高：回复框长高或卡升起时盖住它，不挪云——天空换一次位置就要整张重新抖动一遍（`DitherImage`）。
struct CueSky: View {
    let cue: CueWatch
    let perched: Bool
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { room in
            let inset = room.safeAreaInsets
            let size = CGSize(width: room.size.width + inset.leading + inset.trailing, height: room.size.height + inset.top + inset.bottom)
            let sky = Sky(size, floor: Sky.floor + inset.bottom, period: Period(dark: palette.dark))
            ZStack(alignment: .topLeading) {
                DitherImage(asset: sky.asset, placement: sky.placement, size: size) { CueOpening.shared.drewSky() }
                if cue.beat == .away { palette.backdrop }
                figure(sky)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .offset(x: -inset.leading, y: -inset.top)
        }
        .allowsHitTesting(false)
        .readerHidden(true)
    }

    private func figure(_ sky: Sky) -> some View {
        let side = Self.side * sky.scale, bottom = sky.perch + Self.sink + side * (1 - Self.ground)
        return ZStack {
            if perched {
                CueAvatar(cue.beat, size: .stage, plate: false, cue: cue)
                    .scaleEffect(sky.scale)
                    .frame(width: side, height: side)
                    .relaySpot(cue: .perch)
                    .transition(reduceMotion ? .opacity : .offset(y: side))
            }
        }
        .frame(width: side, height: side)
        .position(x: sky.size.width / 2, y: bottom - side / 2)
        .mask(alignment: .top) { Rectangle().frame(height: bottom) }
        .animation(Motion.fading(Motion.travel, reduceMotion: reduceMotion), value: perched)
    }
}

extension CueSky {
    /// 页底到云面（Cue 脚下）的距离、Cue 的取景顶到云面的高：欢迎页的字排在这之上。
    static var reach: CGFloat { Sky.floor + side * ground }

    private static let side = CueAvatar.Size.stage.side
    /// 脚踩的线在取景里的高度（占边长）：脚落在云面上
    private static let ground = CueLine.Tier(side: side).ground
    /// 脚陷进云面多少：站在云里，不是浮在云顶那排松散的网点上
    private static let sink: CGFloat = 6

    struct Sky {
        /// 页底到云面：一只空着的回复框加上它下面的边。
        static let floor: CGFloat = 112
        /// 云面在图里的高度（占图高的几成），两种图同一处。
        private static let line: CGFloat = 0.35

        let asset: String
        let size: CGSize
        let placement: CGRect
        let perch: CGFloat
        let scale: CGFloat

        init(_ size: CGSize, floor: CGFloat, period: Period) {
            self.size = size
            let wide = size.width > size.height
            asset = period.asset(wide: wide)
            let aspect: CGFloat = wide ? 941 / 1672 : 1.5
            perch = max(CueSky.side * CueSky.ground, size.height - floor)
            scale = min(1, size.width / 320)
            let height = max(size.width * aspect, perch / Self.line, (size.height - perch) / (1 - Self.line))
            let width = height / aspect
            placement = CGRect(x: (size.width - width) / 2, y: perch - height * Self.line, width: width, height: height)
        }
    }

    enum Period: String {
        case dawn, day, dusk, night

        /// 这个时段的天那张图：竖屏一张、横屏一张。
        func asset(wide: Bool) -> String { "cue-stage-sky-\(rawValue)-\(wide ? "wide" : "tall")" }

        /// 回复框以下那一截天是暗的：压在上面裸放的图形（手机底栏）用浅色的墨。跟着图走，换图时对一遍。
        var dim: Bool { self == .day || self == .night }

        /// 状态栏那一截天是暗的：状态栏用浅色的字（手机的 Cue 页，`NarrowRoot`）。跟着图走，换图时对一遍。
        var dimAtTop: Bool { self != .dawn }

        /// 此刻是哪一段。读它的几处（天空、手机侧栏底下的天色、状态栏的字、底栏的墨）看的是同一个钟（`Hour`），到整点一起换：
        /// 各取各的"现在"时，谁碰巧重算谁先换（天换暗了，状态栏还是黑字，等到下一次换页）。
        init(dark: Bool) {
            if let pinned = DebugHooks.args.cueOpts.sky.flatMap(Period.init(rawValue:)) { self = pinned; return }
            guard !dark else { self = .night; return }
            self = switch Hour.shared.now {
            case 5..<9: .dawn
            case 9..<17: .day
            case 17..<20: .dusk
            default: .night
            }
        }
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
