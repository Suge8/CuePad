import CueStore
import QuartzCore
import SwiftUI

/// Cue 与会话之间的接力：会话停下叫醒 Cue（`CueWatch.wake`），Cue 对会话说话、开新会话（`CueFlight`），你按发送给 Cue（`RelayLaunch`）。画法在 `RelayRun`。
/// 节奏是一段长编排，不走 `Motion` 的几种：给低频的交棒留出看清两头的时间。叫醒时光头到了头像才醒（光在路上时各处的头像停在起飞那一刻的样子，`CueWatch.beat`），先醒后到读成因果反了。
/// 光的颜色是那条会话此刻的状态：问你是橙，答完是绿；Cue 派出去的是工作中的蓝。
/// 开新会话（start）不在写下请求时飞，等开出的会话有了记录（`CueFlight.Handed`）才飞；新行先占好位置、透明着，光落下的那一刻才显出来（`relayArrival`、`Stage.arriving`）。
/// 接力只来自库里的事实，只在变了时才写（打开资料库时已有的不算）；追赶同步带回来的（`SyncDriver.fromCatchUp`）不播：那是不在眼前时发生过的事。页面换来换去也不播（挂在窗口根上，不随页面出现）。
/// 不在每一行挂几何读数：只有此刻在接力的卡、行、记号挂一个空的锚视图；
/// 空锚不做插入转场：继承到父级动画时，默认淡入会让新锚的宿主层首帧透明，把本来可见的落点误判成不在屏上。
/// 否决了 SwiftUI 的覆盖层加锚点偏好：偏好过不了 Mac 工具栏与 iOS 导航容器的托管边界，覆盖层也盖不住 Mac 的工具栏。
struct CueRelayStage: ViewModifier {
    let workspace: Workspace

    @State private var stage = Stage()

    func body(content: Content) -> some View {
        content.environment(\.relayStage, stage).background(Watcher(workspace: workspace, stage: stage))
    }

    private struct Watcher: View {
        let workspace: Workspace
        let stage: Stage
        @Environment(\.palette) private var palette

        var body: some View {
            let services = workspace.services
            Probe(stage: stage, palette: palette)
                .task { await GrainLight.shared.ready() }
                .onChange(of: workspace.lineup.flight?.at) {
                    guard let flight = workspace.lineup.flight, !services.syncing.fromCatchUp(services.sessionFeed.flightCommit, on: workspace.cue.hostID) else { return }
                    stage.play(.relay, flight.ends.map(placed), beat: workspace.cue.beat) { _ in .moving }
                }
                .onChange(of: workspace.cue.wake) { _, wake in
                    guard let wake else { return }
                    stage.play(.wake, wake.sessions.map { placed(RelayEnd(session: $0)) }, since: wake.seen, beat: workspace.cue.beat) { end in
                        services.sessionFeed.items.first { $0.state.sessionID == end.session }.map { workspace.shown($0).tone } ?? .moving
                    }
                }
        }

        /// 补上它是哪件任务、哪个项目
        private func placed(_ end: RelayEnd) -> RelayEnd {
            let feed = workspace.services.sessionFeed
            var end = end
            end.task = end.task ?? feed.tasks[end.session]?.id
            end.project = feed.items.first { $0.state.sessionID == end.session }.map { $0.state.projectID ?? Project.defaultID }
            return end
        }
    }

    @Observable
    final class Stage {
        /// 在飞的各趟，各牵着哪几头；飞完就撤，挂着的锚跟着走
        private var flights: [UUID: [RelayEnd]] = [:]
        /// 光还没落下的新会话
        private(set) var arriving: Set<String> = []
        @ObservationIgnored fileprivate weak var host: RelayAnchorView?
        @ObservationIgnored fileprivate var palette = Palette(dark: false)

        func relays(_ spot: EndSpot) -> Bool { flights.values.contains { $0.contains(where: spot.stands) } }

        func play(_ direction: CueFlight.Direction, _ ends: [RelayEnd], since: Date = .now, beat: CueBeat, tone: @escaping (RelayEnd) -> CueNow.Tone) {
            let id = UUID(), ends = Array(ends.prefix(RelayRun.most))
            flights[id] = ends
            arriving.formUnion(ends.filter(\.opens).map(\.session))
            Task {
                await GrainLight.shared.ready()
                await NextFrame.drawn()
                guard let host, host.window != nil else {
                    arriving.subtract(ends.map(\.session))
                    flights[id] = nil
                    return
                }
                // Cue 派出去的从排好那一刻起飞；叫醒的从事情发生那一刻算起，头像停在起飞那一拍到同一刻为止（`CueWatch`）
                let since = direction == .wake ? since : .now
                await withDiscardingTaskGroup { runs in
                    for (order, end) in ends.enumerated() {
                        let run = RelayRun(from: direction == .wake ? .end(end) : .cue, to: direction == .wake ? .cue : .end(end), order: order,
                                           tone: tone(end), palette: palette, beat: beat, on: host, since: since) { self.arriving.remove(end.session) }
                        runs.addTask { await run.done() }
                    }
                }
                flights[id] = nil
            }
        }
    }

    fileprivate struct Probe {
        let stage: Stage
        let palette: Palette

        func make() -> RelayAnchorView {
            let view = RelayAnchorView(role: .stage)
            stage.host = view
            return view
        }
    }
}

final class RelayLaunch {
    fileprivate weak var pad: RelayAnchorView?
    fileprivate var palette = Palette(dark: false)

    private static let nose = CGSize(width: 0.2, height: 0.2)

    func fly(since: Date, beat: CueBeat) {
        guard let pad, let window = pad.window, let root = FlightAnchor.rootLayer(of: window), let from = pad.frame(in: root) else { return }
        let nose = CGPoint(x: from.midX + from.width * Self.nose.width, y: from.midY + root.up * from.height * Self.nose.height)
        RelayRun(from: .point(nose), to: .cue, tone: .moving, palette: palette, beat: beat, on: pad, since: since)
    }
}

extension View {
    func relayLaunch(_ launch: RelayLaunch) -> some View {
        modifier(RelayLaunchMark(launch: launch))
    }
}

private struct RelayLaunchMark: ViewModifier {
    let launch: RelayLaunch
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View { content.background(RelayLaunchPad(launch: launch, palette: palette)) }
}

private struct RelayLaunchPad {
    let launch: RelayLaunch
    let palette: Palette

    func make() -> RelayAnchorView {
        let view = RelayAnchorView(role: .launch)
        launch.pad = view
        return view
    }
}

struct RelayAnchor {
    let role: RelayAnchorView.Role

    private func update(_ view: RelayAnchorView, _ environment: EnvironmentValues) { (view.role, view.onSky) = (role, environment.afloat) }
}

final class RelayAnchorView: FlightAnchor {
    enum Role: Equatable {
        case stage
        case launch
        /// 头像此刻是哪一拍：开门落在它身上时最后一张画这一拍
        case cue(CueSpot, CueBeat)
        case end(EndSpot, EndEdge)
    }

    var role: Role
    /// 直接待在天上（会话条）
    var onSky = false
    private static let anchors = NSHashTable<RelayAnchorView>.weakObjects()

    init(role: Role) {
        self.role = role
        super.init()
        Self.anchors.add(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    static func all(in window: AnyObject) -> [RelayAnchorView] { anchors.allObjects.filter { $0.window === window } }

    /// 越小越先认：整张卡、整行，一个记号或一行标题，它的项目
    var rank: Int {
        guard case .end(let spot, let edge) = role else { return 0 }
        if case .project = spot { return 2 }
        return edge == .mark ? 1 : 0
    }

    /// nil 是两头圆
    var radius: CGFloat? { if case .end(_, .block(let radius)) = role { radius } else { nil } }
}

#if os(iOS)

extension RelayAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> RelayAnchorView { RelayAnchorView(role: role) }
    func updateUIView(_ view: RelayAnchorView, context: Context) { update(view, context.environment) }
}

extension CueRelayStage.Probe: UIViewRepresentable {
    func makeUIView(context: Context) -> RelayAnchorView { make() }
    func updateUIView(_ view: RelayAnchorView, context: Context) { stage.palette = palette }
}

extension RelayLaunchPad: UIViewRepresentable {
    func makeUIView(context: Context) -> RelayAnchorView { make() }
    func updateUIView(_ view: RelayAnchorView, context: Context) { launch.palette = palette }
}
#else

extension RelayAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> RelayAnchorView { RelayAnchorView(role: role) }
    func updateNSView(_ view: RelayAnchorView, context: Context) { update(view, context.environment) }
}

extension CueRelayStage.Probe: NSViewRepresentable {
    func makeNSView(context: Context) -> RelayAnchorView { make() }
    func updateNSView(_ view: RelayAnchorView, context: Context) { stage.palette = palette }
}

extension RelayLaunchPad: NSViewRepresentable {
    func makeNSView(context: Context) -> RelayAnchorView { make() }
    func updateNSView(_ view: RelayAnchorView, context: Context) { launch.palette = palette }
}
#endif
