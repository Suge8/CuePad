import CueStore
import SwiftUI

nonisolated struct FigureHandoff: Equatable {
    var reply: Date?
    var speaking = false
}

nonisolated struct FigureLive: Equatable {
    var pose: FigurePose
    var verb: String
    var detail: String?
    var since: Date?
    /// 此刻这一步从什么时候开始
    var stepSince: Date?
    /// 角色旁说不说在跑的那一步：过程展开着时由列表那行说；歇下来了就没有在跑的
    var saysStep = true

    var step: (detail: String?, since: Date?) { saysStep || pose != .tool ? (detail, stepSince) : (nil, nil) }
}

extension FigureLive {
    init?(cue presence: CuePresence, now: CueNow) {
        guard let shown = presence.shown else { return nil }
        switch presence {
        case .working(let state, let detail, let step):
            let parts = detail.flatMap(SessionProgress.parts)
            let since: Date? = if case .working(_, _, let since) = now.cue { since } else { nil }
            self.init(pose: FigurePose(state), verb: step.flatMap { CueActivity.verb($0.kind) } ?? parts?.verb ?? shown.label,
                      detail: step?.name ?? parts?.target.map(SessionProgress.gist), since: since)
        default:
            self.init(pose: .listening, verb: shown.label)
        }
    }

    init?(session: SessionState) {
        let shown = SessionShown(session, cue: .off)
        let work: WorkState? = if case .working(let state) = shown.status { state } else { nil }
        guard work != nil || session.runtimeSubagents.contains(where: \.isRunning) else { return nil }
        let pose = work.map(FigurePose.init) ?? .delegating
        let awaitsAgents = pose == .delegating && work != .reviewing
        let parts = pose == .delegating ? nil : session.detail.flatMap(SessionProgress.parts)
        self.init(pose: pose, verb: parts?.verb ?? (awaitsAgents ? String(localized: "等待子代理") : shown.label),
                  detail: awaitsAgents ? SubagentLine.of(session.runtimeSubagents) : parts?.target,
                  since: session.busySince,
                  stepSince: work == .tool ? session.pendingTools?.items.last?.runningSince : nil)
    }
}

extension FigurePose {
    nonisolated init(_ state: WorkState) {
        self = switch state {
        case .tool: .tool
        case .compacting: .compacting
        case .delegating, .reviewing: .delegating
        default: .thinking
        }
    }
}

struct LiveFigure: View {
    let live: FigureLive?
    let handoff: FigureHandoff
    /// 接在右边第一行末尾。它画在留在原处的那一层里（`Unlifted`），界面树上设的环境带不进那一层：开合、悬停都由这份值带进去
    var helpers: SubagentReadout?
    /// 摆在 Cue 页的天上：说的那句写在天上（`onSky`）。同 `helpers`，由值带进去
    var onSky = false
    /// 露着才画；藏着（Cue 页举着那几件时）只留着它的位置：读秒每秒叫醒主线程一次，Cue 干着活时静置的指令多出一半
    var drawn = true
    @State private var stage = Stage.absent
    @State private var arrives = false
    @State private var arrivedAt = Date.now
    @State private var shownAt = Date.now
    @State private var arrivedWith = FigureHandoff()
    @State private var visible = true
    @State private var speaks = true
    @State private var pin: CGFloat = 0
    @LoopsPlay private var play
    @Environment(\.sendFlight) private var flight

    nonisolated enum Stage: Equatable {
        case absent, here(FigureLive), lingering(FigureLive), leaving(FigureLive), resting

        var shown: FigureLive? {
            switch self {
            case .absent, .resting: nil
            case .here(let live), .lingering(let live), .leaving(let live): live
            }
        }
    }

    static let dwell: TimeInterval = 0.6
    /// 新来时先聚成形、再开口：字与它一起出现的话，字比还是一团点的它先被看见。
    static let speakAfter: Duration = .milliseconds(350)
    private static let height = FigureLayout.size - FigureLayout.headroom
    static let lingerLimit: Duration = .seconds(1)
    static let restLimit: Duration = .milliseconds(800)

    /// 不占位时（交给回复、一轮做完）原地碎开：画在占位时最后的位置（`pin`），不跟着这一块挪——回复从它头上长出来把这一块往下推，
    /// 对话这时也不动（让出的高留成留白，`ChatScroll.keep`），跟着挪的话它一下跳到字上、再随每一行往下掉。
    /// 位置量在对话内容里（`chatContentSpace`）：对话整段上滑是渲染端的平移，它照样跟着走。此刻的位置在画的这一遍里读（`visualEffect`）：
    /// 经状态回报的话回复长出来的那一帧还按旧位置画，它先跳到字上、下一帧才回来。
    /// 它头上长出东西（工具、思考的字、再说的一句）时对话整段上滑，它留在原处、上面的让开（`Unlifted`）。
    /// 发出的那句还在飞（`SendFlight`）时先不来，落下了才占位、聚成形：字是从它那儿起飞的，先到的话字压着它过。占位排在那句的气泡之后：
    /// 先占的话 Cue 页最新那批动静收成一行让出的高晚一拍才到，整段白往上窜一截、底下再空出一截。
    /// 不按"有了落点"放行：落点是气泡排出来的那一遍排版里报的，这一块的高跟着在同一帧里再变一次，滚动区那一帧的第三次读数被系统丢掉
    /// （`ChatOffset.Reading`），这一截高没记上，整段窜上去、底下的留白不收，停到下一条来（Mac 上三五次里一次）。
    var body: some View {
        let handed = stage.shown != nil && handoff != arrivedWith
        let holds = switch stage {
        case .here, .lingering: !handed
        case .absent, .leaving, .resting: false
        }
        ZStack(alignment: .topLeading) {
            if drawn, let shown = stage.shown { row(shown, fading: handed || stage == .leaving(shown), holds: holds).offset(y: -FigureLayout.headroom) }
        }
        .frame(maxWidth: .infinity, minHeight: holds ? Self.height : 0, maxHeight: holds ? Self.height : 0, alignment: .topLeading)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(chatContentSpace)) } action: { if holds { pin = $0.minY } }
        .visualEffect { [holds, pin] content, place in
            content.offset(y: holds ? 0 : pin - place.frame(in: .named(chatContentSpace)).minY)
        }
        .onAppear {
            FigureGPU.warm()
            if stage == .absent, let live { show(live, arriving: false) }
        }
        .onChange(of: live) { reconcile() }
        .onChange(of: drawn) { settle() }
        .onChange(of: flying) { reconcile() }
        .task(id: live) { await follow() }
        .onChange(of: stage) { if stage == .absent { reconcile() } }
        .onChange(of: handoff) {
            guard handoff != arrivedWith else { return }
            switch stage {
            case .here(let last), .lingering(let last): stage = .leaving(last)
            case .absent, .leaving, .resting: break
            }
        }
        .task(id: stage) {
            switch stage {
            case .lingering(let last):
                guard await wait(Self.lingerLimit) else { return }
                stage = .leaving(last)
            case .leaving:
                guard await wait(.seconds(FigureMotion.leaveDuration)) else { return }
                stage = .resting
            case .resting:
                guard await wait(Self.restLimit) else { return }
                stage = .absent
            case .absent, .here:
                return
            }
        }
    }

    private var flying: Bool { flight?.trip != nil }

    private func row(_ shown: FigureLive, fading: Bool, holds: Bool) -> some View {
        let pose: FigurePose = if case .lingering = stage { .done } else { shown.pose }
        return Unlifted(holds: holds) {
            HStack(alignment: .center, spacing: Spacing.group) {
                Color.clear.frame(width: FigureLayout.size, height: FigureLayout.size)
                    .overlay(alignment: .topLeading) {
                        FigureCanvas(pose: pose, arrives: arrives, leaving: fading, play: play == .going && !visible ? .paused : play)
                            .offset(x: -FigureLayout.origin.x, y: -FigureLayout.origin.y)
                    }
                    .opacity(play == .going || !fading ? 1 : 0)
                    .animation(Motion.fade, value: fading)
                FigureStatus(live: shown, since: shown.since ?? arrivedAt, helpers: helpers, onSky: onSky)
                    .opacity(fading || !speaks ? 0 : 1)
                    .animation(Motion.fade, value: speaks)
            }
        }
        .frame(height: FigureLayout.size)
        // 量角色本身，不量这一块：回复接上时这一块已收成零高、按它量就算不在可见区，画布停在那一帧、碎不开
        .onScrollVisibilityChange(threshold: 0.05) { visible = $0 }
        .task(id: arrivedAt) {
            guard !speaks, await wait(Self.speakAfter) else { return }
            speaks = true
        }
        .transition(.opacity)
    }

    private func reconcile() {
        switch (stage, live) {
        case (.absent, let next?) where !flying:
            show(next, arriving: true)
        case (.lingering, let next?):
            shownAt = .now
            stage = .here(next)
        case (.here(var last), nil):
            last.saysStep = false
            stage = .lingering(last)
        case (.here(var shown), let next?) where shown.saysStep != next.saysStep:
            // 过程是他点开、收起的：命令当场让给列表、当场回来，不等 `dwell`
            shown.saysStep = next.saysStep
            stage = .here(shown)
        default:
            break
        }
    }

    private func follow() async {
        guard case .here(let last) = stage, let live, live != last else { return }
        let left = shownAt.addingTimeInterval(Self.dwell).timeIntervalSinceNow
        if left > 0 {
            guard await wait(.seconds(left)) else { return }
        }
        guard case .here = stage else { return }
        shownAt = .now
        stage = .here(live)
    }

    /// 来去都不带动画改这一块的高（`stage`）：对话的长高、变矮由滚动区统一滑（`ContentLift`、`ChatScroll.keep`），
    /// 这里再带一段弹簧的话，对话不满一屏时整段的位置是排版算的、也跟着弹，两段相加先往下掉一截再升上来。来是画布里聚成形，去是碎开。
    private func show(_ live: FigureLive, arriving: Bool) {
        settle()
        if arriving, drawn { (arrives, speaks) = (true, Motion.reduced) }
        arrivedAt = .now
        shownAt = .now
        arrivedWith = handoff
        stage = .here(live)
    }

    /// 早就在的样子：不再聚一遍形，字已经写着
    private func settle() { (arrives, speaks, visible) = (false, true, true) }

    private func wait(_ duration: Duration) async -> Bool { (try? await Task.sleep(for: duration)) != nil }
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
