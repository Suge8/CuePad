import CueStore
import SwiftUI

enum CueBarTarget: CaseIterable { case cue, idea, task }

struct CueComposer: View {
    enum Style: Equatable {
        case page
        case bar(opens: Int)
    }

    let style: Style
    var takesFocusRequests = false
    var dismiss: () -> Void = {}
    var sent: () -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sendFlight) private var flight
    @FocusState private var focused: Bool
    @PanelCovered private var covered
    @State private var launch = RelayLaunch()
    @State private var target = CueBarTarget.cue
    @State private var project = Project.defaultID
    @State private var receipt: String?
    /// Cue 开会话的那台 Mac 上能点名的几家
    @State private var agents: MacAgents?
    #if os(iOS)
    @State private var focusAfterCall = false
    #endif

    var body: some View {
        let cue = workspace.cue
        Composer(
            draft: Bindable(cue).draft, prompt: prompt,
            label: name,
            focus: $focused, accepts: .files,
            form: form, showsSendEmpty: sending || calls || inCall || receipt != nil, yielded: inCall, lead: lead, tooled: tooled, agents: aim == .cue ? agents?.agents.map(\.kind) ?? [] : [], submit: send, keys: keys,
            header: { EmptyView() },
            tools: { tools },
            send: { sendButton })
            .observingLaunchAgents(id: 0, into: $agents, onError: workspace.fail) { try $0.cueProfile()?.activeHost }
            #if os(iOS)
            .modifier(PhoneCall(active: inCall))
            .onChange(of: inCall) { _, now in
                if now {
                    focusAfterCall = focused
                    focused = false
                } else if focusAfterCall, !covered {
                    focusAfterCall = false
                    focused = true
                }
            }
            #endif
            .onChange(of: opens, initial: true) {
                if !hasDraft { target = .cue }
                if !covered, opens != nil || style == .page && DebugHooks.cueFocus { focused = true }
            }
            .onChange(of: takesFocusRequests && workspace.cueFocusPending, initial: true) { _, pending in
                guard pending, !covered else { return }
                focused = true
                workspace.cueFocusPending = false
            }
            #if os(iOS)
            // 推入别的页就交出焦点、收起键盘，返回时不还：只由系统收起的话 SwiftUI 记着它，返回时在推出转场里把键盘弹回来，
            // 这一页的托管控制器不认转场里到的键盘，输入框就压在键盘底下（实测）
            .onChange(of: workspace.mainRoute) { _, top in
                if style == .page, takesFocusRequests, top != .cue { focused = false }
            }
            #endif
            .task { if style == .page { await DebugHooks.pressSendIfAsked(session: false, send) } }
    }

    @ViewBuilder private var sendButton: some View {
        let cue = workspace.cue
        if inCall || aim == .cue && cue.canHear {
            let act = act
            MenuButton(
                sections: act == .send ? [ChoiceMenu.Section(choices: [ChoiceMenu.Choice(title: LocalizedStringResource("只记下（记成灵感）", table: "Menu"), image: .icon(.write), choose: note)])] : [],
                primary: act.isCall ? call : act.endsCall ? hangUp : send, press: .button,
                accessibilityLabel: act.label, hint: act == .send ? "长按只记下" : nil
            ) {
                SendGlyph(act.glyph)
            }
            .disabled(act == .sending || act == .hangingUp)
            .relayLaunch(launch, color: palette.signature)
            .fixedSize()
            #if os(macOS)
            .help(act.isCall ? Text(workspace.voiceStartBlock?.message ?? "和 Cue 通话") : Text("发送（\(ReplyShortcut.send.symbols)）；按住只记下"))
            #endif
        } else {
            Button(action: send) { SendGlyph(.save(enabled: true)) }
                .buttonStyle(PressStyle(.button))
                .accessibilityLabel(aim == .task ? "添加任务" : "记下")
        }
    }

    /// 对 Cue 说时那一颗主钮此刻是什么：图形、点下去做什么、能不能点、读屏念什么都从这一个值出。通话中先是挂断：框里留着草稿也一样。
    private enum Act: Equatable {
        case send, sending
        case call(ready: Bool)
        case hangUp, hangingUp

        var glyph: SendGlyph.Phase {
            switch self {
            case .send: .ready
            case .sending: .sending
            case .call(let ready): .call(enabled: ready)
            case .hangUp: .hangUp
            case .hangingUp: .stopping
            }
        }

        var label: LocalizedStringResource {
            switch self {
            case .send, .sending: "发送"
            case .call: "和 Cue 通话"
            case .hangUp, .hangingUp: "结束通话"
            }
        }

        var isCall: Bool { if case .call = self { true } else { false } }
        var endsCall: Bool { self == .hangUp || self == .hangingUp }
    }

    private var act: Act {
        if inCall { return workspace.services.voice.phase == .closing ? .hangingUp : .hangUp }
        if hasDraft { return .send }
        return calls ? .call(ready: workspace.voiceStartBlock == nil) : .sending
    }

    private var tooled: Bool {
        #if os(macOS)
        opens != nil
        #else
        false
        #endif
    }

    @ViewBuilder private var tools: some View {
        #if os(macOS)
        if opens != nil {
            CueBarTargets(targets: targets, aim: aim, project: destination, pick: { target = $0 }) { project = $0 }
        }
        #endif
    }

    private var targets: [CueBarTarget] { workspace.cue.canHear ? CueBarTarget.allCases : [.idea, .task] }

    private var aim: CueBarTarget {
        guard opens != nil else { return .cue }
        return targets.contains(target) ? target : .idea
    }

    private var destination: UUID { workspace.catalog?.project(project) == nil ? Project.defaultID : project }

    private var prompt: LocalizedStringResource { receipt.map { .verbatim($0) } ?? name }

    private var name: LocalizedStringResource {
        switch aim {
        case .cue: workspace.cue.canHear ? "对 \(workspace.cue.name) 说" : "记下灵感"
        case .idea: "记下灵感"
        case .task: "添加任务"
        }
    }

    private var keys: [ComposerKey: () -> Void] {
        guard opens != nil else { return [:] }
        return [.next: { turn(1) }, .previous: { turn(-1) }, .dismiss: dismiss]
    }

    private func turn(_ step: Int) {
        let targets = targets
        guard let index = targets.firstIndex(of: aim) else { return }
        target = targets[(index + step + targets.count) % targets.count]
    }

    private var hasDraft: Bool { !workspace.cue.draft.isEmpty(accepting: .files) }

    private var phonePage: Bool {
        #if os(iOS)
        style == .page
        #else
        false
        #endif
    }
    private var calls: Bool { style == .page && workspace.cue.canHear && !hasDraft && !sending }
    private var inCall: Bool { phonePage && !workspace.services.voice.canStart }

    private var lead: ComposerLead? {
        #if os(iOS)
        guard inCall else { return nil }
        let voice = workspace.services.voice
        return ComposerLead(icon: voice.isMuted ? .muted : .microphone, label: voice.isMuted ? "取消静音" : "静音",
                            on: voice.isMuted, enabled: voice.canMute) { workspace.runVoice(.setMuted(!voice.isMuted)) }
        #else
        nil
        #endif
    }

    private func call() {
        #if os(iOS)
        workspace.callCue()
        #else
        workspace.startVoiceCall()
        #endif
    }

    private func hangUp() {
        #if os(iOS)
        workspace.runVoice(.hangUp)
        #endif
    }
    private var sending: Bool { aim == .cue && workspace.cue.canHear && (workspace.launching.contains(.cue) || workspace.cue.sending) }

    private var form: ComposerForm {
        #if os(iOS)
        if style == .page { return .line(opensOnFocus: false) }
        #endif
        return .open
    }

    private var opens: Int? { if case .bar(let opens) = style { opens } else { nil } }

    private func send() {
        guard hasDraft else { return }
        let draft = Bindable(workspace.cue).draft
        if aim == .cue {
            let event = CueWatch.Send(at: .now, beat: workspace.cue.beat)
            let id = UUID()
            if workspace.cue.canHear { flight?.depart(draft.wrappedValue, as: id) }
            guard workspace.sayToCue(from: draft, as: id) != nil else { return }
            workspace.cue.sent(event)
            workspace.services.settings.play(.send)
            launch.fly(since: event.at, beat: event.beat, reduceMotion: reduceMotion)
        } else {
            let asTask = aim == .task
            let name = workspace.catalog?.project(destination)?.shownName ?? ""
            guard let saving = workspace.note(from: draft, asTask: asTask, in: destination) else { return }
            Task {
                await saving.value
                guard !hasDraft else { return }
                receipt = asTask ? CaptureCopy.added(to: name) : CaptureCopy.saved(to: name)
                try? await Task.sleep(for: Self.receiptHold)
                receipt = nil
                if !hasDraft { finish() }
            }
            return
        }
        finish()
    }

    private static let receiptHold: Duration = .milliseconds(450)

    private func note() {
        guard workspace.note(from: Bindable(workspace.cue).draft) != nil else { return }
        finish()
    }

    private func finish() {
        #if os(iOS)
        focused = false
        #endif
        sent()
    }
}
