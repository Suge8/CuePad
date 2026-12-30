import CueStore
import SwiftUI

nonisolated struct FigureHandoff: Hashable {
    var reply: Date?
    var speaking = false
}

nonisolated struct FigureLive: Hashable {
    var beat: CueBeat
    /// 正用着一样工具
    var tooling = false
    var verb: String
    var detail: String?
    var since: Date?
    /// 此刻这一步从什么时候开始
    var stepSince: Date?
    /// 角色旁说不说在跑的那一步：过程展开着时由列表那行说；歇下来了就没有在跑的
    var saysStep = true

    var step: (detail: String?, since: Date?) { saysStep || !tooling ? (detail, stepSince) : (nil, nil) }
}

extension FigureLive {
    init?(cue presence: CuePresence, now: CueNow) {
        guard let shown = presence.shown else { return nil }
        switch presence {
        case .working(let state, let detail, let step):
            let parts = detail.flatMap(SessionProgress.parts)
            let since: Date? = if case .working(_, _, let since) = now.cue { since } else { nil }
            self.init(beat: CueBeat(state), tooling: state == .tool, verb: step.flatMap { CueActivity.verb($0.kind) } ?? parts?.verb ?? shown.label,
                      detail: step?.name ?? parts?.target.map(SessionProgress.gist), since: since)
        default:
            self.init(beat: .hearing, verb: shown.label)
        }
    }

    init?(session: SessionState) {
        let shown = SessionShown(session, cue: .off)
        let work: WorkState? = if case .working(let state) = shown.status { state } else { nil }
        guard work != nil || session.runtimeSubagents.contains(where: \.isRunning) else { return nil }
        // 自己歇着、子代理还在跑的也算
        let state = work ?? .delegating, awaitsAgents = state == .delegating
        let parts = awaitsAgents || state == .reviewing ? nil : session.detail.flatMap(SessionProgress.parts)
        self.init(beat: CueBeat(state), tooling: state == .tool, verb: parts?.verb ?? (awaitsAgents ? String(localized: "等待子代理") : shown.label),
                  detail: awaitsAgents ? SubagentLine.of(session.runtimeSubagents) : parts?.target,
                  since: session.busySince,
                  stepSince: work == .tool ? session.pendingTools?.items.last?.runningSince : nil)
    }
}

private extension CueBeat {
    nonisolated init(_ state: WorkState) {
        self = switch state {
        case .tool, .compacting, .delegating, .reviewing: .delegating
        default: .thinking
        }
    }
}

/// 对话末尾正在干活的那只，同云上、名牌里的是一个 Cue、一份画法（`CueAvatar`）。
/// 在不在场、是不是该走，每次画都由眼前的事实推出来（`stage`）：有没有活（`live`）、该交给哪条回复（`handoff`）、那句还飞没飞着，
/// 连同记着的上一次在场的样子（`last`）。否决过一步步推的状态机（来、停一下、走、歇着、没有，各步等上一步的通知）：
/// 一帧里接连变几次时系统漏掉后面的通知，它就卡在「在场、却已经走了」，之后整轮都看不见它。
struct LiveFigure: View {
    let live: FigureLive?
    let handoff: FigureHandoff
    /// 接在右边第一行末尾。它画在留在原处的那一层里（`Unlifted`），界面树上设的环境带不进那一层：开合、悬停都由这份值带进去
    var helpers: SubagentReadout?
    /// 摆在 Cue 页的天上：说的那句写在天上（`onSky`）。同 `helpers`，由值带进去
    var onSky = false
    /// 露着才画；藏着（Cue 页举着那几件时）只留着它的位置：读秒每秒叫醒主线程一次，Cue 干着活时静置的指令多出一半
    var drawn = true
    @State private var last: Last?
    /// 在场、滚得到眼前的时候为真：名牌里的那只这时让出来（`CueWatch.working`）
    var appears: (Bool) -> Void = { _ in }
    /// 排出来过：之后来的才弹出来，一打开就在的不弹
    @State private var laid = false
    @State private var visible = false
    @State private var pin: CGFloat = 0
    /// 上面插进一行、它的位置在屏上往下挪了：离新位置还差多少，看着它走下去，不是换个地方出现
    @State private var slip: CGFloat = 0
    @State private var pushed = Pushed()
    @Environment(\.sendFlight) private var flight

    private struct Last {
        var live: FigureLive
        var handoff: FigureHandoff
        var since = Date.now
        /// 活没了，又停够了
        var over = false
    }

    private enum Stage: Hashable {
        case absent
        case here(FigureLive, FigureHandoff)
        /// 活没了，还没有回复接上：两条记录前后脚到，先停一下，不走了又来
        case lingering(FigureLive)
        case leaving(FigureLive)

        var shown: FigureLive? {
            switch self {
            case .absent: nil
            case .here(let live, _), .lingering(let live), .leaving(let live): live
            }
        }

        var done: Bool { if case .lingering = self { true } else { false } }
    }

    private var stage: Stage {
        guard let last else {
            guard let live, flight?.trip == nil else { return .absent }
            return .here(live, handoff)
        }
        guard !last.over, last.handoff == handoff else { return .leaving(last.live) }
        return live.map { .here($0, handoff) } ?? .lingering(last.live)
    }

    private static let lingers: Duration = .seconds(1)
    /// 走了，再空一下，还有活才重新来
    private static let clears: Duration = .seconds(Motion.Hop.gone + 0.6)

    /// 位置在对话内容里、在滚动区里各多高
    private nonisolated struct Spot: Equatable {
        let content, seen: CGFloat
        let holds: Bool
    }

    /// 上面长出来的把它往下推了多少。内容里的位置与屏上的位置同挪一截才算：他滚着时只有屏上的变，整段上滑让位时只有内容里的变。
    /// 两样不在同一次读数里变：滚动区先跟着贴底，隔一两帧留白收了才退回来（iOS 27 模拟器）。所以把挨着的几次合起来看。
    private final class Pushed {
        private var content: CGFloat = 0, seen: CGFloat = 0
        private var until = Date.distantPast

        func take(content moved: CGFloat, seen shown: CGFloat) -> CGFloat? {
            if Date.now > until { (content, seen) = (0, 0) }
            if abs(moved) > 0.5 { until = .now.addingTimeInterval(0.1) }
            content += moved
            guard abs(content) > 0.5 else { return nil }
            seen += shown
            guard abs(content - seen) < 0.5 else { return nil }
            defer { (content, seen) = (0, 0) }
            return content
        }
    }

    /// 不占位时（交给回复、一轮做完）原地跳走：画在占位时最后的位置（`pin`），不跟着这一块挪——回复从它头上长出来把这一块往下推，
    /// 对话这时也不动（让出的高留成留白，`ChatScroll.keep`），跟着挪的话它一下跳到字上、再随每一行往下掉。
    /// 位置量在对话内容里（`chatContentSpace`）：对话整段上滑是渲染端的平移，它照样跟着走。此刻的位置在画的这一遍里读（`visualEffect`）：
    /// 经状态回报的话回复长出来的那一帧还按旧位置画，它先跳到字上、下一帧才回来。
    /// 它头上长出东西（工具、思考的字、再说的一句）时对话整段上滑，它留在原处、上面的让开（`Unlifted`）。
    /// 发出的那句还在飞（`SendFlight`）时先不来，落下了才占位、弹出来：字是从它那儿起飞的，先到的话字压着它过。占位排在那句的气泡之后：
    /// 先占的话 Cue 页最新那批动静收成一行让出的高晚一拍才到，整段白往上窜一截、底下再空出一截。
    /// 不按"有了落点"放行：落点是气泡排出来的那一遍排版里报的，这一块的高跟着在同一帧里再变一次，滚动区那一帧的第三次读数被系统丢掉
    /// （`ChatOffset.Reading`），这一截高没记上，整段窜上去、底下的留白不收，停到下一条来（Mac 上三五次里一次）。
    /// 来去都不带动画改这一块的高：对话的长高、变矮由滚动区统一滑（`ContentLift`、`ChatScroll.keep`），
    /// 这里再带一段弹簧的话，对话不满一屏时整段的位置是排版算的、也跟着弹，两段相加先往下掉一截再升上来。来是弹出来，去是一缩一跳。
    var body: some View {
        let stage = stage
        let holds = switch stage {
        case .here, .lingering: true
        case .absent, .leaving: false
        }
        ZStack(alignment: .topLeading) {
            if drawn, let shown = stage.shown {
                FigureRow(
                    live: shown, done: stage.done || last?.over == true, leaving: !holds, since: shown.since ?? last?.since ?? .now, helpers: helpers, onSky: onSky,
                    arrives: laid && last == nil)
            }
        }
        .frame(maxWidth: .infinity, minHeight: holds ? FigureRow.side : 0, maxHeight: holds ? FigureRow.side : 0, alignment: .topLeading)
        .visualEffect { [holds, pin] content, place in
            content.offset(y: holds ? 0 : pin - place.frame(in: .named(chatContentSpace)).minY)
        }
        .offset(y: holds ? slip : 0)
        .onGeometryChange(for: Spot.self) { [holds] in
            Spot(content: $0.frame(in: .named(chatContentSpace)).minY, seen: $0.frame(in: .scrollView).minY, holds: holds)
        } action: { old, new in
            guard new.holds else { return }
            pin = new.content
            guard old.holds, let moved = pushed.take(content: new.content - old.content, seen: new.seen - old.seen), !Motion.reduced else { return }
            slip -= moved
            withAnimation(Motion.travel) { slip = 0 }
        }
        .onAppear { laid = true }
        .onScrollVisibilityChange(threshold: 0.4) { visible = $0 }
        .onChange(of: holds && drawn && visible, initial: true) { appears($1) }
        .onDisappear { appears(false) }
        .task(latest: stage) {
            switch stage {
            case .absent: break
            case .here(let live, let handoff): last = Last(live: live, handoff: handoff, since: last?.since ?? .now)
            case .lingering:
                guard (try? await Task.sleep(for: Self.lingers)) != nil else { return }
                last?.over = true
            case .leaving:
                guard (try? await Task.sleep(for: Self.clears)) != nil else { return }
                last = nil
            }
        }
    }
}

private struct FigureRow: View {
    let live: FigureLive
    /// 没有在跑的了：摆出做完的样子，不再说哪一步
    let done: Bool
    let leaving: Bool
    let since: Date
    let helpers: SubagentReadout?
    let onSky: Bool
    /// 里面那一层晚一步才建，那时 `last` 已经记下了：新来的这件事在它进场时就定下
    @State private var arrives: Bool
    @State private var speaks: Bool
    /// 正写着的那一步与从什么时候写起：每步至少写够 `dwell`，一闪而过的读不到
    @State private var said: (live: FigureLive, at: Date)

    static let side = CueAvatar.Size.heroLarge.side
    private static let dwell: TimeInterval = 0.6
    /// 新来时先站稳、再开口
    private static let speakAfter: Duration = .milliseconds(220)

    init(live: FigureLive, done: Bool, leaving: Bool, since: Date, helpers: SubagentReadout?, onSky: Bool, arrives: Bool) {
        (self.live, self.done, self.leaving, self.since, self.helpers, self.onSky) = (live, done, leaving, since, helpers, onSky)
        _arrives = State(initialValue: arrives)
        _speaks = State(initialValue: !arrives || Motion.reduced)
        _said = State(initialValue: (live, .now))
    }

    private var shown: FigureLive {
        var shown = said.live
        // 过程是他点开、收起的：命令当场让给列表、当场回来，不等 `dwell`
        shown.saysStep = live.saysStep && !done
        return shown
    }

    var body: some View {
        Unlifted(holds: !leaving) {
            HStack(alignment: .center, spacing: Spacing.item) {
                CueAvatar(done ? .done : shown.beat, size: .heroLarge, plate: false)
                    .modifier(Hop(leaving: leaving, came: !arrives))
                FigureStatus(live: shown, since: since, helpers: helpers, onSky: onSky)
                    .opacity(leaving || !speaks ? 0 : 1)
                    .animation(Motion.fade, value: speaks)
            }
        }
        .frame(height: Self.side)
        .task {
            guard !speaks, (try? await Task.sleep(for: Self.speakAfter)) != nil else { return }
            speaks = true
        }
        .task(latest: live) {
            guard live != said.live else { return }
            guard (try? await Task.sleep(for: .seconds(max(0, said.at.addingTimeInterval(Self.dwell).timeIntervalSinceNow)))) != nil else { return }
            said = (live, .now)
        }
        .transition(.opacity)
    }
}

/// 来时从脚下弹起来，走时一缩、往上一跳没了；底下的回复这时已经露着。减弱动态效果时只淡入淡出。
private struct Hop: ViewModifier {
    private enum Stage { case coming, here, gone }

    let leaving: Bool
    @State private var came: Bool

    init(leaving: Bool, came: Bool) {
        self.leaving = leaving
        _came = State(initialValue: came)
    }

    func body(content: Content) -> some View {
        let still = Motion.reduced, stage: Stage = leaving ? .gone : came ? .here : .coming
        content
            .scaleEffect(still || stage == .here ? 1 : stage == .coming ? 0.3 : 0.5, anchor: .bottom)
            .offset(y: still || stage != .gone ? 0 : -16)
            .opacity(stage == .here ? 1 : 0)
            .animation(still ? Motion.fade : stage == .gone ? Motion.Hop.leaves : Motion.Hop.arrives, value: stage)
            .onAppear { came = true }
    }
}

private struct FigureStatus: View {
    let live: FigureLive
    let since: Date
    let helpers: SubagentReadout?
    let onSky: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        if onSky { OnSky { status($0) } } else { status(palette) }
    }

    private func status(_ palette: Palette) -> some View {
        let step = live.step
        return VStack(alignment: .leading, spacing: Spacing.hair) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                DoingLine(text: live.verb).font(Typography.bodyStrong).lineLimit(1)
                Text(timerInterval: since...Date.distantFuture, countsDown: false)
                    .font(Typography.secondary).foregroundStyle(palette.ink3).fixedSize()
                if let helpers { helpers.padding(.leading, Spacing.tight) }
            }
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                ZStack(alignment: .leading) {
                    Text(verbatim: " ").hidden()
                    if let detail = step.detail { DecodingText(text: detail).lineLimit(1).truncationMode(.middle).transition(.opacity) }
                }
                .font(Typography.codeNote)
                if let since = step.since { StepLasting(since: since).font(Typography.caption).fixedSize().transition(.opacity) }
            }
            .foregroundStyle(palette.ink3)
            .animation(Motion.fade, value: step.detail == nil)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([live.verb, step.detail, helpers?.summary.spoken].compactMap(\.self).joined(separator: " "))
    }
}

/// 上面的计时是整轮的，一步卡住时看它才看得出来。多数一步几秒就完，过了一分钟才写
private struct StepLasting: View {
    let since: Date

    var body: some View {
        let elapsed = SessionClock.Elapsed(since: since), minute = since.addingTimeInterval(60)
        Moments(next: { $0 < minute ? minute : elapsed.discreteInput(after: $0) }) { now in
            if now >= minute { Text(verbatim: elapsed.format(now)) }
        }
    }
}

private struct DecodingText: View {
    let text: String
    @State private var shown: String?

    private static let glyphs = Array("▖▗▘▝▚▞▙▟▛▜░▒")
    private static let frames = 8

    var body: some View {
        Text(shown ?? text)
            .task(id: text) {
                guard !Motion.reduced else { shown = nil; return }
                let letters = Array(text), pace = max(1.4, Double(letters.count) / Double(Self.frames - 4))
                for frame in 0... {
                    let revealed = Double(frame) * pace - 4 * pace
                    guard revealed < Double(letters.count) else { break }
                    shown = String(letters.enumerated().map { i, c in Double(i) < revealed || c == " " ? c : Self.glyphs.randomElement()! })
                    guard (try? await Task.sleep(for: .milliseconds(30))) != nil else { return }
                }
                shown = nil
            }
    }
}
