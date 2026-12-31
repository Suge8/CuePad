import CueStore
import SwiftUI

struct Composer<Header: View, Tools: View, Send: View>: View {
    @Binding var draft: ComposerDraft
    let prompt: LocalizedStringResource?
    var promptIcon: Icon?
    let label: LocalizedStringResource
    let focus: FocusState<Bool>.Binding
    var accepts: ComposerKinds = [.files, .cards]
    var cardsFrom: UUID?
    var form = ComposerForm.open
    var keeps: UUID?
    var submitsEmpty = false
    var showsSendEmpty = false
    var yielded = false
    var lead: ComposerLead?
    var keepsHeader = false
    var tooled = false
    var commands: [SlashCommand] = []
    /// 打 `@` 能点名的几家
    var agents: [AgentKind] = []
    let submit: (() -> Void)?
    var picks: ((ConfigPick) -> Void)?
    var keys: [ComposerKey: () -> Void] = [:]
    var recall: String?
    @ViewBuilder let header: () -> Header
    @ViewBuilder let tools: () -> Tools
    @ViewBuilder let send: () -> Send
    @Environment(Workspace.self) var workspace
    @Environment(\.palette) var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.sendPath) private var path
    /// 跟着焦点、带动画：UIKit 文字区拿到焦点时的那次更新不带动画，直接读焦点时展开会一帧跳到位
    @State private var focused = false
    @State private var openHeight: CGFloat = 0
    @State var source: ComposerSource?
    @State var previewing: Outbox?
    @State private var highlighted = 0
    @State private var dismissedPalette: String?
    @Namespace private var plusSlot

    private var expanded: Bool { form.expanded(focused: focused, draft: draft, accepts: accepts) }
    private var shrunk: Bool { form.isCapsule && !focused }
    private var showsTools: Bool { form == .open || focused }
    private var toolsShown: Bool { tooled && expanded && showsTools }
    var buttonHeight: CGFloat {
        toolsShown ? ComposerMetrics.slot : ComposerMetrics.lineSlot(line: ComposerField.lineHeight(typeSize))
    }
    private var shrunkDraft: String? { shrunk ? draft.preview : nil }
    private static var compactWidth: CGFloat { 220 }
    private static var headerTransition: AnyTransition {
        .asymmetric(insertion: .opacity.animation(Motion.fade.delay(Motion.Fade.settle)), removal: .identity)
    }
    private static var overhang: CGFloat { 120 }
    private var hasContent: Bool { !draft.isEmpty(accepting: accepts) }
    private var sendVisible: Bool { !shrunk && (hasContent || submitsEmpty || showsSendEmpty) }

    private var suggestions: [ComposerSuggestion] {
        guard expanded, dismissedPalette != draft.text else { return [] }
        if let commands = Slash.matches(draft.text, in: commands) { return commands.map(ComposerSuggestion.command) }
        return Mention.matches(draft.text, in: agents).map(ComposerSuggestion.agent)
    }

    private func shortcut(_ key: ReplyShortcut) -> (() -> Void)? {
        switch key {
        case .send: hasContent || submitsEmpty ? submit : nil
        case .model: picks.map { pick in { pick(.model) } }
        case .thinking: picks.map { pick in { pick(.thinking) } }
        }
    }

    private func handle(_ key: ComposerKey) -> Bool {
        let list = suggestions
        guard !list.isEmpty else {
            if let act = keys[key] {
                act()
                return true
            }
            guard key == .up, let recall, draft.isEmpty(accepting: accepts.subtracting(.notes)) else { return false }
            draft.append(stored: recall)
            return true
        }
        let current = min(highlighted, list.count - 1)
        switch key {
        case .up: highlighted = (current + list.count - 1) % list.count
        case .down: highlighted = (current + 1) % list.count
        case .accept, .next: pick(list[current])
        case .dismiss: dismissedPalette = draft.text
        case .previous: break
        }
        return true
    }

    private func pick(_ suggestion: ComposerSuggestion) {
        draft.text = switch suggestion {
        case .command(let command): Slash.insertion(for: command)
        case .agent(let agent): Mention.inserting(agent, into: draft.text)
        }
        focus.wrappedValue = true
    }

    var body: some View {
        field
        .animation(Motion.glide, value: shrunk)
        .background {
            GeometryReader { box in
                Color.clear.preference(key: ReplyParts.Key.self, value: ReplyParts(shrunk: shrunk ? max(0, openHeight - box.size.height) : 0))
                    .onChange(of: shrunk ? nil : box.size.height, initial: true) { _, open in if let open { openHeight = open } }
            }
        }
        .onChange(of: focus.wrappedValue, initial: true) { _, now in
            // 一直展开时焦点不改形状，不起动画：Mac 会话页打开即聚焦，白跑的一段动画每帧都要 AppKit 重算整窗的跟踪区
            if form == .open { focused = now } else { withAnimation(Motion.glide) { focused = now } }
        }
        .animation(Motion.fade, value: suggestions.isEmpty)
        .onChange(of: draft.text) { highlighted = 0 }
        .animation(Motion.fade, value: draft.attachments.map(\.id))
        .animation(Motion.fade, value: draft.files)
        .modifier(FileSources(source: $source) { add($0) })
        .modifier(CardPanels(on: accepts.contains(.cards), picking: $source.isOn(.cards), previewing: $previewing) {
            CardPicker(project: cardsFrom) { draft.attach($0) }
        } preview: { outbox in
            AttachmentSheet(outbox: outbox) { expand(outbox) }
        })
        .task { await DebugHooks.presetComposer($draft, source: $source, store: workspace.services.store) }
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !shrunk, expanded || keepsHeader { header().transition(Self.headerTransition) }
            if !suggestions.isEmpty {
                ComposerPalette(items: suggestions, highlighted: min(highlighted, suggestions.count - 1), pick: pick)
                    .transition(.opacity)
            }
            if accepts.contains(.cards) {
                ForEach(draft.attachments) { chip($0).padding([.horizontal, .top], ComposerMetrics.inset).transition(.opacity) }
            }
            if accepts.contains(.files), !draft.files.isEmpty || !draft.importing.isEmpty {
                fileStrip.padding([.horizontal, .top], ComposerMetrics.inset).transition(.opacity)
            }
            rows.layoutPriority(1)
        }
        .environment(\.bareChips, true)
        .overlay(alignment: .bottomTrailing) { if !shrunk { sendSlot } }
        .fieldArea(enabled: !yielded, takesFiles: accepts.contains(.files))
        .frame(maxWidth: shrunk ? Self.compactWidth : .infinity, alignment: .leading)
        .mask { RoundedRectangle(cornerRadius: Radius.field).padding(.top, -Self.overhang) }
        .rowContainer(.rect(cornerRadius: Radius.field))
        .replyGlass(interactive: !expanded)
        .frame(maxWidth: .infinity)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 0) {
                if !accepts.isEmpty, !toolsShown { plus.matchedGeometryEffect(id: 0, in: plusSlot) }
                text
                    .padding(.leading, toolsShown || accepts.isEmpty ? ComposerMetrics.textLead : Spacing.hair)
                    .padding(.trailing, toolsShown || shrunk ? Spacing.block : Spacing.hair)
                    .padding(.top, ComposerMetrics.textTop)
                    .padding(.bottom, toolsShown ? ComposerMetrics.textBottomOpen : ComposerMetrics.textTop)
                    .frame(minHeight: toolsShown ? nil : buttonHeight)
                    .modifier(Yield(yielded: yielded))
                if !toolsShown, !shrunk { slotSpace }
            }
            if toolsShown {
                HStack(spacing: 0) {
                    if !accepts.isEmpty { plus.matchedGeometryEffect(id: 0, in: plusSlot) }
                    tools().environment(\.chipHeight, ComposerMetrics.glyph).environment(\.bubbleInset, ComposerMetrics.glyphEdge)
                        .padding(.leading, accepts.isEmpty ? ComposerMetrics.glyphEdge : -ComposerMetrics.toolsPull)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(Yield(yielded: yielded))
                        .transition(Motion.pop)
                    slotSpace
                }
            }
        }
    }

    /// 发出的字正离开时不出占位字：叠着读不清；走开了占位字才回来。
    private var text: some View {
        let prompt = path?.leaving == nil ? prompt : nil
        return ComposerField(
            text: $draft.text, prompt: promptIcon == nil ? prompt.map { String(localized: $0) } ?? "" : "", label: String(localized: label), maxLines: expanded ? 6 : 1, ink: palette.ink, focus: focus, keys: handle,
            shortcut: shortcut, files: accepts.contains(.files) ? { add($0) } : nil)
            .focused(focus)
            #if os(macOS)
            .padding(.horizontal, -GrowingTextView.caretRoom)
            .yieldsFocusWhenCovered(focus)
            #endif
            .departsHere()
            .animation(nil) { $0.opacity(shrunkDraft == nil ? 1 : 0) }
            .overlay(alignment: .leading) {
                if let shrunkDraft {
                    Text(verbatim: String(localized: "草稿：\(shrunkDraft)")).font(Typography.reading).foregroundStyle(palette.ink2).lineLimit(1)
                        .allowsHitTesting(false)
                        .transition(.identity)
                } else if let promptIcon, let prompt, draft.text.isEmpty {
                    HStack(spacing: Spacing.glyph) {
                        Image(promptIcon).readerHidden(true)
                        Text(verbatim: String(localized: prompt))
                    }
                    .font(Typography.reading).foregroundStyle(palette.ink3).lineLimit(1)
                    .allowsHitTesting(false)
                    .transition(.identity)
                }
            }
    }

    /// 提交钮的位置一直留着（收成短胶囊时除外）：有内容才放进来，输入框的宽度不随它变，文字不会因此重排——
    /// 宽度跟着钮进出变的话，动画的每一帧文字区（UITextView/NSTextView）都要重新排版，发出、送达、打第一个字各多一段主线程开销。
    private var slotSpace: some View { Color.clear.frame(width: ComposerMetrics.slot, height: buttonHeight) }

    private var sendSlot: some View {
        ZStack {
            if sendVisible { send().transition(Motion.pop) }
        }
        .frame(width: ComposerMetrics.slot, height: buttonHeight)
        .animation(Motion.fade, value: sendVisible)
    }
}

struct ComposerLead: Equatable {
    let icon: Icon
    let label: LocalizedStringResource
    var on = false
    var enabled = true
    let act: () -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.icon == b.icon && a.label.key == b.label.key && a.on == b.on && a.enabled == b.enabled
    }
}

private struct Yield: ViewModifier {
    let yielded: Bool

    func body(content: Content) -> some View {
        content
            .opacity(yielded ? 0 : 1)
            .allowsHitTesting(!yielded)
            .readerHidden(yielded)
            .animation(yielded ? Motion.yield : Motion.fade.delay(Motion.Fade.yield), value: yielded)
    }
}
