import CueStore
import SwiftUI

/// 还没发出去的那件停在哪：整片天，它那架纸飞机停在输入框上面的云上。发出去它飞走；有了对话，天沉下去散开，底下就是那条对话。
struct TaskSky: View {
    let draft: TaskDraft
    /// 有了对话
    let begun: Bool
    @State private var sunk = false
    @State private var flown = false
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let period = CueSky.period(dark: palette.dark), clear = draft.sky != .whole, away = begun || draft.away(in: workspace)
        GeometryReader { room in
            let inset = room.safeAreaInsets
            let size = CGSize(width: room.size.width + inset.leading + inset.trailing, height: room.size.height + inset.top + inset.bottom)
            ZStack(alignment: .topLeading) {
                // 天画好之前先垫着的颜色：不垫的话推进来的头几帧是一片白
                LinearGradient(colors: Palette.skyWash(period), startPoint: .top, endPoint: .bottom).modifier(Clearing(clear: clear ? 1 : 0))
                if let brim = draft.brim, let facts = draft.facts {
                    let free = max(0, brim - room.frame(in: .global).minY)
                    Perch(
                        plane: Fleet.Task(id: facts.leaf, project: facts.project?.color ?? ProjectColor.gray.rawValue), away: away, period: period,
                        size: size, height: inset.top + free * Self.midway, near: min(Self.nearest, Double(size.width) / 125, Double(free) / 110), clear: clear
                    ) { flown = away }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .offset(x: -inset.leading, y: -inset.top)
        }
        .allowsHitTesting(false).readerHidden(true)
        .onChange(of: begun, initial: true) {
            guard begun, draft.sky == .whole else { return }
            // 刚起飞的先看得见它离开云
            let sinks = (Motion.curtain ?? Motion.fade).delay(flown || Motion.reduced ? 0 : Self.takeoff)
            withAnimation(sinks) { draft.sky = .sinking } completion: { sunk = true }
        }
        .onChange(of: sunk && flown) { draft.sky = .gone }
    }

    /// 停在页头与输入框之间的几成处；离得最近有多近（`Fleet.Seat.near`）
    private static let midway: CGFloat = 0.52, nearest = 4.2
    private static let takeoff: TimeInterval = 0.3
}

/// 天与停在云上的那架。天只画一次，输入框长高收矮时整张跟着挪，不重画。
private struct Perch: View {
    let plane: Fleet.Task
    let away: Bool
    let period: SkyPeriod
    let size: CGSize
    /// 机身中心离这一块上沿多远
    let height: CGFloat
    let near: Double
    let clear: Bool
    let flown: () -> Void

    var body: some View {
        // 云面画在哪，与它该在飞机脚下的哪
        let drawn = size.height * 0.46 + Self.legs * Self.usual, ground = height + Self.legs * near
        ZStack(alignment: .topLeading) {
            sky(at: drawn).offset(y: min(0, ground - drawn) + (clear && !Motion.reduced ? Self.sinks : 0)).modifier(Clearing(clear: clear ? 1 : 0))
            FleetView(
                planes: away ? [] : [plane], started: [plane.id], period: period, size: size,
                seats: [Fleet.Seat(x: 0.5, y: Double(height / size.height), near: near)], rests: flown)
        }
        .animation(Motion.nudge, value: height)
    }

    /// Cue 页那片天（`CueSky`）：云上停的换成它。往下多画一截，整张往上挪时底下不露空
    private func sky(at line: CGFloat) -> some View {
        let tall = size.height * 1.42, mark = CueSky.Sky.line
        let height = max(size.width * CueSky.Sky.tallAspect, line / mark, (tall - line) / (1 - mark)) * 1.12, width = height / CueSky.Sky.tallAspect
        return SkyImage(
            asset: period.asset(wide: false), placement: CGRect(x: (size.width - width) / 2, y: line - height * mark, width: width, height: height),
            size: CGSize(width: size.width, height: tall), horizon: line)
    }

    /// `near` 是 1 时云面在机身中心以下多少；手机上不弹键盘时的 `near`
    private static let legs: CGFloat = 24.4, usual = 3.2
    /// 散开时往下沉多少
    private static let sinks: CGFloat = 56
}

/// 天散到一半，状态栏与底栏才换成页底上的墨。
private struct Clearing: ViewModifier, Animatable {
    var clear: Double

    var animatableData: Double {
        get { clear }
        set { clear = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(1 - clear)
            #if os(iOS)
            .preference(key: PagePictured.self, value: clear > 0.5 ? [] : [.top, .floor])
            #endif
    }
}
