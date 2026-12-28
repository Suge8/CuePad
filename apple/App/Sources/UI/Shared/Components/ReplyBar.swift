import CueStore
import SwiftUI

/// 这个会话此刻做不到的不露出，规则同 `MacDelivery`。
/// 等你确认时文字型问题它就是作答框（只收文字）；选择、确认型不摆框，这里答不了的写明要去哪回答——都不发自由文本（Pi 不答完题不会去看，消息会一直挂着）。
/// 它的 Mac 没开时照样写、照样在卡上选，发送钮换成一台 Mac：写好的（连同答的是哪一问，`DraftAnswer`）留在草稿里，等它醒来再发。
/// 写好的字答的不是此刻这一问（题换了、不在了，或他先写、它后问）就不带：框上写明，他看过了点「照样发」。
/// 同步到不了 Mac 时照样发：写下就排着，恢复后自动发出，同对 Cue 说的话（为什么不通只在同步那一处说）；停止要当场生效，那时停用。按下就清空输入框，请求马上贴到对话末尾，不等上传。
struct ReplyBar: View, Equatable {
    let session: ReplyFacts
    let config: ConfigShown?
    let catalog: AgentCatalog?
    var agents: [AgentKind] = []
    let stopping: Bool
    var commandProgress: MacDelivery.CommandProgress?
    var sending = false
    /// 卡上选好、还没发出的（`WaitAnswer`）：和框里写的一起发
    var picks: [String] = []
    /// 选的几项正在路上、写在它们自己那几行上：发送钮不另说一遍
    var picksGoing = false
    /// 卡上按了回车就加一：发
    var submits = 0
    var recall: String?
    var previews: [PreviewItem] = []
    var cache: ChatMessage.Tools.Cache?
    var revealNote: (ReplyNote) -> Void = { _ in }
    let sent: () -> Void
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @PageActive private var active
    @Environment(\.sendFlight) private var flight
    @Environment(\.replyCompact) private var compact
    @State private var sentCount = 0
    @FocusState private var focused: Bool
    @PanelCovered private var covered
    @State private var opening: ConfigPick?
    @State private var asleepNote = BubbleSwitch()

    /// 两个动作只往页上递（跟随对话、记下发出），不参与比较。
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.session == b.session && a.config == b.config && a.catalog == b.catalog && a.agents == b.agents && a.stopping == b.stopping && a.commandProgress == b.commandProgress
            && a.sending == b.sending && a.picks == b.picks && a.picksGoing == b.picksGoing && a.submits == b.submits && a.recall == b.recall && a.previews == b.previews && a.cache == b.cache
    }

    private var draft: ComposerDraft {
        get { services.settings.replyDraft(for: session.id) }
        nonmutating set { services.settings.setReplyDraft(newValue, for: session.id) }
    }

    /// 在框里打字：落下头一个字时它在问哪一问，这句就是答哪一问的。
    private var typing: Binding<ComposerDraft> {
        Binding(get: { draft }, set: { draft in
            var draft = draft
            if self.draft.wordless { draft.answer.prompt = takesWords ? answering?.promptID : nil }
            self.draft = draft
        })
    }

    private var takesWords: Bool { answering?.acceptsText ?? true }
    private var worded: Bool { draft.speaks(to: answering) }
    /// 框里的字不是写给此刻这一问的，它又收字：写明，他要发就点「照样发」。
    private var stray: Bool { takesWords && !worded && !draft.wordless }
    /// 在卡上选好的答的不是此刻这一问。
    private var strayPicks: DraftAnswer.Picked? { draft.answer.picked.flatMap { $0.prompt == answering?.promptID ? nil : $0 } }

    private var hasTools: Bool {
        config != nil && !models.isEmpty && answering == nil
    }

    private var form: ComposerForm {
        #if os(macOS)
        .open
        #else
        compact && !canStop ? .capsule(opensOnFocus: hasTools) : .line(opensOnFocus: hasTools)
        #endif
    }

    private var models: [ModelOption] { catalog?.models ?? [] }

    private var reply: ReplyMode { session.reply }

    private var answering: Question? {
        switch reply {
        case .answer(let question), .answerAbove(let question): question
        case .message, .unanswerable: nil
        }
    }

    private var accepts: ComposerKinds { answering == nil ? .reply : [] }
    private var commands: [SlashCommand] { answering == nil ? catalog?.commands ?? [] : [] }
    private var reachable: Bool { services.syncing.reachesHost }
    /// 发不到那台 Mac：关了手机遥控，或没开。
    private var macOff: MacUnreachable? { session.off }
    private var hasDraft: Bool { !draft.isEmpty(accepting: accepts) }
    private var canSend: Bool { worded && hasDraft || !picks.isEmpty }
    private var canStop: Bool { session.canStop }
    private var shownSending: Bool { !hasDraft && !canStop && !picksGoing && (workspace.launching.contains(SendingTarget(session.address)) || sending) }
    private var glyph: SendGlyph.Phase { canSend ? .ready : shownSending ? .sending : .idle }
    private var commandLine: String? { commands.isEmpty ? nil : Slash.line(of: draft, in: commands, agent: session.address.agent) }
    private var button: ReplyButton? { MacDelivery.button(for: session, hasDraft: hasDraft, command: commandLine != nil) }

    var body: some View {
        Group {
            switch reply {
            case .answerAbove(let question):
                let picked = question.choices.first { picks.contains($0.pick) }
                VStack(spacing: 0) {
                    DockedCard(picked, gap: 0) { pickedLine($0) }
                    if picked == nil, !draft.wordless {
                        notice(String(localized: "草稿已保留，回答后再发送"), icon: .above)
                    }
                }
            case .unanswerable: notice(String(localized: "CuePad 不支持回答这类问题，只能让会话休眠"), icon: .mac)
            case .message, .answer:
                composer.composerNotice(commandProgress != nil || showsFailure) {
                    if let commandProgress { progressLine(commandProgress) }
                    if showsFailure { MacInputNotice(failure: config?.failure) }
                }
            }
        }
        .onAppear { focused = takesAsk() && composes && active && !covered || DebugHooks.modelMenu }
        .onChange(of: workspace.replyFocus) { if takesAsk(), composes { focused = true } }
        .onChange(of: submits) { submit?() }
        .onChange(of: strayPicks, initial: true) { if let strayPicks { draft.writeOut(strayPicks) } }
    }

    /// 点名要这一条接焦点的请求（`Workspace.replyFocus`）。只在提出那一下认（这一条摆出来、摆着时被点名）：
    /// 这时在等作答、没有输入框，就作废，不留到答完题、别处正打着字时再生效。
    private func takesAsk() -> Bool {
        guard workspace.replyFocus == session.id else { return false }
        workspace.replyFocus = nil
        return true
    }

    private var composes: Bool {
        switch reply {
        case .message, .answer: true
        case .answerAbove, .unanswerable: false
        }
    }

    /// 换模型没换成的说明浮在框上面：答题时那里是选项，不盖住
    private var showsFailure: Bool { expanded && answering == nil && config?.failure != nil }
    private var expanded: Bool { form.expanded(focused: focused, draft: draft, accepts: accepts) }

    private var composer: some View {
            Composer(
                draft: typing, prompt: prompt, promptIcon: wakes ? .wakeSession : nil, label: "回复", focus: $focused, accepts: accepts,
                cardsFrom: session.projectID, form: form, submitsEmpty: canStop || canSend, showsSendEmpty: shownSending || macOff != nil, keepsHeader: !draft.notes.isEmpty || stray, tooled: hasTools,
                commands: commands, agents: answering == nil ? agents : [], submit: submit, picks: configPicks, recall: recall,
                header: {
                    if stray { strayNote }
                    if !draft.notes.isEmpty { ReplyNoteStack(notes: draft.notes, previews: previews, reveal: revealNote, remove: removeNote) }
                },
                tools: {
                    if hasTools, let config { SessionConfigControls(session: session.address, working: session.working, models: models, shown: config, cache: cache, opening: $opening) }
                },
                send: { sendControl }
            )
            .sensoryFeedback(.success, trigger: sentCount)
            .task { await DebugHooks.pressSendIfAsked(session: true) { submit?() } }
    }

    private var strayNote: some View {
        HStack(spacing: Spacing.item) {
            Text(answering == nil ? "这条草稿回答的问题已失效" : "这条草稿写在当前问题之前").font(Typography.caption).foregroundStyle(palette.ink2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if macOff == nil {
                Button("仍然发送", action: sendAnyway).buttonStyle(ControlButtonStyle(kind: .secondary, size: .compact))
            }
        }
        .padding(.leading, Spacing.block).padding(.trailing, ComposerMetrics.inset).padding(.top, ComposerMetrics.inset)
    }

    private func sendAnyway() {
        draft.answer.prompt = answering?.promptID
        submit?()
    }

    private func progressLine(_ progress: MacDelivery.CommandProgress) -> some View {
        HStack(spacing: Spacing.glyph) {
            if case .running = progress { Spinner(.mini) }
            Text(progress.text).lineLimit(2)
        }
        .font(Typography.meta).foregroundStyle(progress.failed ? palette.failure : palette.ink3)
    }

    private var submit: (() -> Void)? {
        if macOff != nil { return { asleepNote.open = true } }
        return switch button {
        case .answer: answer
        case .send(let mode): { send(mode) }
        case .stop, nil: nil
        }
    }

    private var configPicks: ((ConfigPick) -> Void)? {
        #if os(macOS)
        hasTools ? { opening = $0 } : nil
        #else
        nil
        #endif
    }

    private func didSend() {
        sentCount += 1
        services.settings.play(.send)
        sent()
        #if os(iOS)
        // 在记下发出之后：它当场重排，回复框几行收成一行让出的高要先留住（`ChatScroll.bottomPadding`），不然对话先掉下去这一截
        UIApplication.shared.dropKeyboard()
        #endif
    }

    private func notice(_ text: String, icon: Icon, ink: Color? = nil) -> some View {
        Label { Text(verbatim: text) } icon: { Image(icon) }
            // 合并：图标是按名字取的图，单独成元素时读屏念出素材名
            .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: text))
            .font(Typography.secondary).foregroundStyle(ink ?? palette.ink2)
            .padding(.horizontal, Spacing.block).frame(maxWidth: .infinity, minHeight: Self.noticeHeight, alignment: .leading)
            .replyGlass()
    }

    /// 卡上选好、还没发出的那个答案（它的 Mac 没开时先选好）：发送钮同回复框的在一处。
    private func pickedLine(_ answer: AnswerValue) -> some View {
        HStack(spacing: Spacing.item) {
            Label { Text(verbatim: answer.label).lineLimit(1) } icon: { Image(.checked).readerHidden(true) }
                .font(Typography.bodyStrong).foregroundStyle(palette.ink)
                .accessibilityElement(children: .ignore).accessibilityLabel(Text("选好了：\(answer.label)"))
            Spacer(minLength: Spacing.item)
            sendControl
        }
        .padding(.leading, Spacing.block).padding(.trailing, Self.sendInset)
        .frame(maxWidth: .infinity, minHeight: Self.noticeHeight)
        .replyGlass()
    }

    private static let sendInset = (noticeHeight - ComposerMetrics.glyphTarget) / 2

    #if os(macOS)
    private static let noticeHeight = ComposerMetrics.openOneLine
    #else
    private static let noticeHeight = 2 * Radius.field
    #endif

    @ViewBuilder private var sendControl: some View {
        if let macOff {
            Button { asleepNote.toggle() } label: { SendGlyph(.asleep) }
                .buttonStyle(PressStyle(.button))
                .bubble($asleepNote) { MacAsleepNote(off: macOff) }
                .accessibilityLabel(macOff.title)
        } else {
            sendButton
        }
    }

    @ViewBuilder private var sendButton: some View {
        switch button {
        case .stop:
            Button(action: stop) { SendGlyph(stopping ? .stopping : .stop) }
                .buttonStyle(PressStyle(.button))
                .disabled(stopping || !reachable)
                .accessibilityLabel(stopping ? Text("正在停止") : Text("停止本轮"))
        case .answer:
            Button(action: answer) { SendGlyph(glyph) }
                .buttonStyle(PressStyle(.button))
                .disabled(!canSend)
                .accessibilityLabel("回答")
        case .send(let mode):
            Button { send(mode) } label: { SendGlyph(glyph) }
                .buttonStyle(PressStyle(.button))
                .disabled(!canSend)
                .accessibilityLabel("发送")
                .accessibilityHint(sendNote)
                .help(sendNote)
        case nil:
            EmptyView()
        }
    }

    private var interrupts: Bool { session.turnRunning }
    private static let interruptNote = String(localized: "停止本轮，并按这条消息继续")
    private var sendNote: String { interrupts ? Self.interruptNote : "" }

    private var placeholder: LocalizedStringResource {
        if let answering {
            guard answering.acceptsText else { return "选好再发送" }
            return !picks.isEmpty ? "补充说明" : answering.kind == .known(.select) ? "或自己输入" : "输入回答"
        }
        if !draft.attachments.isEmpty || !draft.files.isEmpty { return "补充说明" }
        return interrupts ? "停止本轮" : replyPrompt
    }

    private var prompt: LocalizedStringResource { compact ? replyPrompt : placeholder }

    private var replyPrompt: LocalizedStringResource {
        ended ? "唤醒会话" : "回复 \(session.title)"
    }

    private var ended: Bool { session.ended }
    private var wakes: Bool { ended && answering == nil && (compact || draft.attachments.isEmpty && draft.files.isEmpty) }

    private func answer() {
        guard canSend, let answering else { return }
        workspace.answer(session.address, Workspace.Answering(question: answering, picks: picks), from: box)
        didSend()
    }

    private var box: Binding<ComposerDraft> { services.settings.replyDraftBinding(for: session.id) }

    private func stop() {
        Task { await workspace.stop(session.address) }
    }

    private func removeNote(_ note: ReplyNote) { services.settings.removeReplyNote(note.id, in: session.id) }

    private func send(_ mode: DeliveryMode) {
        guard canSend else { return }
        let id = UUID()
        if commandLine == nil { flight?.depart(draft, as: id) }
        workspace.reply(to: session.address, commands: commands, from: box, accepting: accepts, mode: mode, card: draft.attachments.first?.card, as: id)
        didSend()
    }
}

private struct MacAsleepNote: View {
    let off: MacUnreachable
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.tight) {
            Text(verbatim: off.title).font(Typography.secondaryBold).foregroundStyle(palette.ink)
            Text(verbatim: off.next).font(Typography.meta).foregroundStyle(palette.ink2)
        }
        .fixedSize()
        .padding(Spacing.block)
    }
}

extension AppSettings {
    func replyDraftBinding(for session: UUID) -> Binding<ComposerDraft> {
        Binding(get: { self.replyDraft(for: session) }, set: { self.setReplyDraft($0, for: session) })
    }
}

extension EnvironmentValues {
    @Entry var replyCompact = false
}
