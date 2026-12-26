import CueStore
import SwiftUI

/// 一问与它的选项：点按与数字键只答画出来的这一问（`question`），这一问刚出现的一小会儿不认点按（`settle`）。
/// Mac 上数字键只在卡"接着键盘"时作答（`armed`，行首的数字亮成靛蓝）：凭空出现的一问自己接；用户正在打字、App 不在前台、或它顶替这里刚答掉的那一问
/// （`follows`）时不接，要用户点一下卡（哪里都行）或按 Tab。打着字的人、连按的人、切回来的人，下一下数字都不该替他批准一条没看过的命令。
/// 能选几项的（`Question.multiple`）点一下是选上、再点取消，由回复框的发送钮连同写的话一起发；Mac 上卡接着键盘时回车也是发。
/// 它的 Mac 没开时哪一种都先选上留着（`AskState.picks`），醒来再从回复框那一处发：一问停在睡着的 Mac 上不会自己变，但醒来那一刻可能已被别处答掉。
struct WaitAnswer: View {
    let session: SessionState
    let question: Question
    let ask: AskState
    /// 顶替这里刚答掉的那一问冒出来的
    let follows: Bool
    let pick: ([String]) -> Void
    let answer: (AnswerValue) -> Void
    let submit: () -> Void
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived: ContinuousClock.Instant?
    #if os(macOS)
    @FocusState private var keyboard: Bool
    @State private var armed = false
    /// 焦点是这里替用户放上来的（没接键盘，只为按键不落空、不响），不是用户 Tab 过来的
    @State private var placed = false
    @PanelCovered private var covered
    @State private var host = WindowHandle()
    #endif

    /// 新的一问出现后这么久内不认点按与数字键：Agent 并发调工具时答完一条下一条当场顶上来，钮的字一样，
    /// 连点、连按的第二下会替没看过的命令点了批准。同 Chromium 敏感弹窗的输入保护，取系统的双击间隔
    /// （Mac 跟系统设置走，默认 0.5 秒；手机没有这项，用同样的 0.5 秒）。
    private static var settle: Duration {
        #if os(macOS)
        .seconds(NSEvent.doubleClickInterval)
        #else
        .milliseconds(500)
        #endif
    }

    /// 答了之后走到哪。选了的写在那一行上（转圈、打勾，读屏念这个词）；自己写的没有那一行，写在选项底下。
    private var progress: String? {
        switch ask.trip {
        case nil: nil
        case .delivered: String(localized: "已答")
        case .unconfirmed: String(localized: "送达未确认")
        default: String(localized: "送达中")
        }
    }

    private var multiple: Bool { question.multiple == true }

    private var values: [AnswerValue] { question.choices }
    private var off: MacUnreachable? { MacUnreachable(session, at: services.speech) }

    @ViewBuilder var body: some View {
        let card = AskScroll(endsPaper: !answersBelow) {
            AskHeading(text: question.text, place: question.place)
            if !values.isEmpty { options.disabled(ask.answered).padding(.horizontal, AskMetrics.rim).padding(.bottom, answersBelow ? 0 : AskMetrics.rim) }
            if let note {
                Text(note.text).font(Typography.meta).foregroundStyle(note.failed ? palette.failure : palette.ink3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AskMetrics.text).padding(.top, answersBelow ? Spacing.item : 0).padding(.bottom, answersBelow ? 0 : Spacing.group)
                    .transition(Motion.appear(reduceMotion: reduceMotion))
            }
        }
        .accessibilityElement(children: .contain)
        .animation(Motion.spatial(Motion.glide, reduceMotion: reduceMotion), value: note?.text)
        .animation(Motion.fading(Motion.nudge, reduceMotion: reduceMotion), value: ask)
        if values.isEmpty { card } else { takesAnswers(card) }
    }

    /// 有答案钮的卡才记出现时刻、接键盘：文字题在回复框里答，卡拿了键盘只会吞掉他打的字
    private func takesAnswers(_ card: some View) -> some View {
        card
            .onAppear { arrived = .now }
        #if os(macOS)
            .focusable()
            .focusEffectDisabled()
            .focused($keyboard)
            .yieldsFocusWhenCovered($keyboard)
            .background { CardAnchor(handle: host) { if !covered { arm() } } }
            .task { await takeKeyboard() }
            .onChange(of: keyboard) { _, now in
                if !now { armed = false } else if placed { placed = false } else { armed = true }
            }
            .onKeyPress(.tab, phases: .down) { _ in
                guard !armed else { return .ignored }
                arm()
                return .handled
            }
            .onKeyPress(characters: .decimalDigits, phases: .down) { press in
                guard armed else { return .handled }
                guard let number = Int(press.characters), values.indices.contains(number - 1) else { return .ignored }
                choose(values[number - 1])
                return .handled
            }
            .onKeyPress(.return, phases: .down) { _ in
                guard armed, multiple, !ask.picks.isEmpty, !ask.answered else { return .ignored }
                submit()
                return .handled
            }
        #endif
    }

    /// 底下还接着自己写的那一行
    private var answersBelow: Bool { question.acceptsText || multiple }

    /// 短答案并排；带说明的一行一个，说明跟在名字后面；有一行放不下就全都换到名字下面。
    private var options: some View {
        ViewThatFits(in: .horizontal) {
            if !multiple, values.count <= Self.abreast, question.notes == nil { EvenRow { rows(.centered) } }
            VStack(spacing: AskMetrics.gap) { rows(.line) }
            VStack(spacing: AskMetrics.gap) { rows(.stacked) }
        }
    }

    private static let abreast = 3

    private func rows(_ shape: AskOption.Shape) -> some View {
        ForEach(Array(values.enumerated()), id: \.offset) { index, value in row(value, number: index < 9 ? index + 1 : nil, shape) }
    }

    #if os(macOS)
    private func arm() {
        armed = true
        keyboard = true
    }

    /// 出现时看卡所在那扇窗口自己的焦点（App 在后台时没有 key 窗口，看它什么都看不出）：输入框拿着键盘就是在打字。
    /// 回复框让位时它的文字区要等退场动画走完才交出键盘（实测 0.15–0.4 秒），等它交出再接，否则按下的键落进正在消失的回复框或响一声；
    /// 过了 1 秒还拿着键盘的是他在别处打字的输入框，不抢。在打字、App 不在前台、它顶替刚答掉的那一问时只接住键盘、不接数字键。
    private func takeKeyboard() async {
        await Task.yield()
        var typing = false
        for _ in 0..<20 {
            guard host.window?.firstResponder is NSText else { break }
            typing = true
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard !Task.isCancelled, !covered, let window = host.window, !(window.firstResponder is NSText) else { return }
        typing = typing || !services.settings.replyDraft(for: session.id).isEmpty(accepting: .reply)
        if typing || follows || !DebugHooks.inFront(window) { placed = true } else { armed = true }
        keyboard = true
    }
    #endif

    private var note: (text: String, failed: Bool)? {
        if let reason = ask.trip?.unconfirmedReason { return (reason, false) }
        if ask.trip == .sending, !services.speech.reaches(session.hostID) { return (SyncSummary(services.syncing.state.status).held, false) }
        if let failure = ask.failure { return (failure, true) }
        if ask.picks.isEmpty, let progress { return (progress, false) }
        if !ask.answered, let off { return (Dotted(off.title, off.next).visible, false) }
        return question.behind.map { (String(localized: "后面还有 \($0) 条"), false) }
    }

    private func row(_ value: AnswerValue, number: Int?, _ shape: AskOption.Shape) -> some View {
        let picked = ask.picks.contains(value.pick), note = question.notes?[value.label]
        let mark: AskOption.Mark = switch ask.trip {
        case _ where !picked: multiple ? .open : .none
        case nil: multiple ? .checked : .none
        case .delivered: .checked
        case .unconfirmed: .none
        default: .sending
        }
        #if os(macOS)
        let key = number, keyed = keyboard && armed
        #else
        let key: Int? = nil, keyed = false
        #endif
        return Button { choose(value) } label: {
            AskOption(label: value.label, note: note, key: key, keyed: keyed, shape: shape, mark: mark, picked: picked)
        }
        .buttonStyle(PressStyle(.card))
        .opacity(ask.answered && !picked ? ControlMetrics.disabledOpacity : 1)
        .accessibilityLabel([value.label, note, picked ? progress : nil].compactMap(\.self).joined(separator: "，"))
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func choose(_ value: AnswerValue) {
        guard !ask.answered else { return }
        guard multiple || off != nil else {
            if let arrived, arrived.duration(to: .now) >= Self.settle { answer(value) }
            return
        }
        let kept = multiple ? ask.picks : []
        pick(ask.picks.contains(value.pick) ? kept.filter { $0 != value.pick } : values.map(\.pick).filter { $0 == value.pick || kept.contains($0) })
    }
}

#if os(macOS)
private final class WindowHandle {
    weak var view: NSView?
    var window: NSWindow? { view?.window }
}

/// 垫在卡下面的一块 AppKit 视图：焦点、是不是 key 问它所在的那扇窗口，不问此刻在前台的那扇（App 在后台时没有 key 窗口）；
/// 卡上哪里点一下都交键盘，在 AppKit 分发前看（同 `CardPressMonitor`）：题目是可选的字，点在字上由文字选择接走，SwiftUI 的点按收不到。
/// 松开、事件分发完才交，按下时交会被随后的文字选择拿走焦点；拖着选字、双击选词的不交，焦点留给他复制。
private struct CardAnchor: NSViewRepresentable {
    let handle: WindowHandle
    let pressed: () -> Void

    func makeNSView(context: Context) -> PressView {
        let view = PressView()
        handle.view = view
        view.pressed = pressed
        return view
    }

    func updateNSView(_ view: PressView, context: Context) { view.pressed = pressed }

    final class PressView: NSView {
        var pressed: () -> Void = {}
        private var monitor: Any?
        private var down: NSPoint?
        private static let slop: CGFloat = 4

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                MainActor.assumeIsolated { self?.saw(event) }
                return event
            }
        }

        private func saw(_ event: NSEvent) {
            guard event.window === window else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard event.type == .leftMouseUp else {
                down = bounds.contains(point) && event.clickCount == 1 ? point : nil
                return
            }
            guard let down, hypot(point.x - down.x, point.y - down.y) < Self.slop else { return }
            self.down = nil
            Task { @MainActor [pressed] in pressed() }
        }
    }
}
#endif
