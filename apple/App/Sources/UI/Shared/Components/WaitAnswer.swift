import CueStore
import SwiftUI

/// 一问的卡与答案钮：点按与数字键只答画出来的这一问（`question`），这一问刚出现的一小会儿不认点按（`settle`）。
/// Mac 上数字键只在卡"接着键盘"时作答（`armed`，卡上画一圈）：凭空出现的一问自己接；用户正在打字、App 不在前台、或它顶替这里刚答掉的那一问
/// （`answered`）时不接，要用户点一下卡（哪里都行）或按 Tab。打着字的人、连按的人、切回来的人，下一下数字都不该替他批准一条没看过的命令。
struct WaitAnswer: View {
    let session: SessionState
    let question: Question
    /// 这个会话在这里最近答掉的那一问
    @Binding var answered: String?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pending: Pending?
    @State private var arrival: Arrival?
    #if os(macOS)
    @FocusState private var keyboard: Bool
    @State private var armed = false
    /// 焦点是这里替用户放上来的（没接键盘，只为按键不落空、不响），不是用户 Tab 过来的
    @State private var placed = false
    @PanelCovered private var covered
    @State private var host = WindowHandle()
    #endif

    private struct Pending {
        let promptID: String
        let value: AnswerValue
        var requestID: UUID?
        var error: String?
    }

    private struct Arrival {
        let promptID: String?
        let at: ContinuousClock.Instant
    }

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

    private var request: DeliveryRequest? { services.sessionFeed.answer(to: session) }

    private var unseen: Pending? {
        guard let pending, pending.promptID == question.promptID, pending.requestID == nil || pending.requestID != request?.id else { return nil }
        return pending
    }

    private var tapped: AnswerValue? { unseen.map(\.value) ?? request?.answer?.value }
    private var writeError: String? { unseen?.error }
    private var sent: Speech.Trip? { unseen == nil ? request.map { Speech.trip($0, at: services.speech) } : nil }

    private var answering: Bool { tapped != nil && writeError == nil && sent?.failure == nil }
    private var failure: String? { writeError ?? sent?.failure?.text }

    /// 答了之后走到哪：写在点的那颗钮上；在回复框里写的回答（`typed`）没有钮，写在卡底下那一行。
    private var progress: String? {
        guard answering else { return nil }
        return switch sent {
        case .delivered: String(localized: "已答")
        case .unconfirmed: String(localized: "送达未确认")
        default: String(localized: "送达中")
        }
    }

    private var typed: Bool { answering && !values.contains { $0 == tapped } }

    private var values: [AnswerValue] {
        switch question.kind.known {
        case .confirm: [.confirmed(false), .confirmed(true)]
        case .select: question.options.map(AnswerValue.option)
        case .text, nil: []
        }
    }

    @ViewBuilder var body: some View {
        let card = Callout(.asking, text: question.text, docked: true) {
            if !values.isEmpty || note != nil { answers }
        }
        .animation(Motion.spatial(Motion.glide, reduceMotion: reduceMotion), value: note?.text)
        if values.isEmpty { card } else { takesAnswers(card) }
    }

    /// 有答案钮的卡才记出现时刻、接键盘：文字题在回复框里答，卡拿了键盘只会吞掉他打的字
    private func takesAnswers(_ card: some View) -> some View {
        card
            .onChange(of: question.promptID, initial: true) { _, promptID in arrival = Arrival(promptID: promptID, at: .now) }
        #if os(macOS)
            .focusable()
            .focusEffectDisabled()
            .focused($keyboard)
            .yieldsFocusWhenCovered($keyboard)
            .background { CardAnchor(handle: host) { if !covered { arm() } } }
            .overlay { RoundedRectangle(cornerRadius: Radius.field).strokeBorder(palette.signature, lineWidth: 2).opacity(keyboard && armed ? 1 : 0) }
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
                answer(values[number - 1])
                return .handled
            }
        #endif
    }

    private var answers: some View {
        VStack(alignment: .trailing, spacing: Spacing.tight) {
            if !values.isEmpty {
                ChipFlow {
                    ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                        chip(value, number: index < 9 ? index + 1 : nil)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .disabled(answering)
            }
            if question.allowsOther, !typed { Text(verbatim: String(localized: "都不是？在下面的回复框里写你的回答")).font(Typography.meta).foregroundStyle(palette.ink3) }
            if let note { Text(note.text).font(Typography.meta).foregroundStyle(note.failed ? palette.failure : palette.ink3).transition(Motion.appear(reduceMotion: reduceMotion)) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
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
        let follows = answered != nil && answered != question.promptID
        if typing || follows || !DebugHooks.inFront(window) { placed = true } else { armed = true }
        keyboard = true
    }
    #endif

    private var note: (text: String, failed: Bool)? {
        if let reason = sent?.unconfirmedReason { return (reason, false) }
        if let failure { return (failure, true) }
        if typed, let progress { return (progress, false) }
        return question.behind.map { (String(localized: "后面还有 \($0) 条"), false) }
    }

    private func chip(_ value: AnswerValue, number: Int?) -> some View {
        let state = tapped == value ? progress : nil
        return Button { answer(value) } label: {
            HStack(spacing: Spacing.glyph) {
                if let state {
                    if sent?.unconfirmedReason == nil { Spinner(.small) }
                    Text(verbatim: state)
                } else {
                    #if os(macOS)
                    if let number { Keycap(text: "\(number)").accessibilityHidden(true) } // 合并：按钮的标签，读屏念 accessibilityLabel
                    #endif
                    Text(value.label).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minWidth: Self.minWidth)
        }
        .buttonStyle(ControlButtonStyle(kind: .secondary))
        .accessibilityLabel(state.map { String(localized: "\(value.label)，\($0)") } ?? value.label)
    }

    private static let minWidth: CGFloat = 32

    private func answer(_ value: AnswerValue) {
        guard let promptID = question.promptID, !answering, let arrival, arrival.promptID == promptID, arrival.at.duration(to: .now) >= Self.settle else { return }
        answered = promptID
        withAnimation(Motion.fade) { pending = Pending(promptID: promptID, value: value) }
        Task {
            do {
                let id = try await workspace.services.answer(value, to: question, in: session).id
                if pending?.promptID == promptID { pending?.requestID = id }
            } catch {
                if pending?.promptID == promptID { pending?.error = error.localizedDescription }
            }
        }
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
