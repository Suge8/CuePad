import SwiftUI

/// 要他写一句：给文件夹起名、批注一段。
struct LineAsk: Identifiable {
    let id = UUID()
    let icon: Icon
    let prompt: LocalizedStringResource
    /// 问的是哪张卡：Mac 上就在它身上写。
    var card: UUID?
    var quote: String?
    var text = ""
    var lines = 1
    /// 只来一次：写好的那句，没写是空的，按 Esc 作罢的是原来那句。
    let done: @MainActor (String) -> Void
}

@Observable final class LineAsking {
    var ask: LineAsk?
    #if os(macOS)
    /// 问的那张卡在窗口哪里（`answersHere`），没画出来就没有。
    var card: CGRect?
    #endif
}

/// 写一句的那一条：没有标题、不压暗底下。写了字，点外面就算数；按 Esc 作罢。
struct LineInput: View {
    private let ask: LineAsk
    @State private var text: String
    @State private var settled = false
    @FocusState private var focused: Bool
    @Environment(\.palette) private var palette

    #if os(macOS)
    private static let font = Typography.secondary, gap = Spacing.item, radius = Radius.card
    private static let insets = EdgeInsets(top: Spacing.group, leading: Spacing.inset, bottom: Spacing.group, trailing: Spacing.inset)
    static let width: CGFloat = 300
    #else
    private static let font = Typography.reading, gap = Spacing.group, radius = Radius.field
    private static let insets = EdgeInsets(top: ComposerMetrics.textTop, leading: Spacing.block, bottom: ComposerMetrics.textTop, trailing: ComposerMetrics.slot)
    #endif

    init(_ ask: LineAsk) {
        self.ask = ask
        _text = State(initialValue: ask.text)
    }

    private var written: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { !written.isEmpty || !ask.text.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.glyph) {
            if let quote = ask.quote {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.glyph) {
                    icon
                    Text(verbatim: quote).lineLimit(1)
                }
                .font(Typography.caption).foregroundStyle(palette.ink3).allowsHitTesting(false)
            }
            HStack(alignment: .firstTextBaseline, spacing: Self.gap) {
                if ask.quote == nil { icon.font(Self.font).foregroundStyle(palette.ink2) }
                Field(ask.prompt, text: $text, axis: ask.lines > 1 ? .vertical : .horizontal)
                    .textFieldStyle(.plain).font(Self.font).foregroundStyle(palette.ink)
                    .lineLimit(1...ask.lines)
                    .focused($focused)
                    .submitLabel(.done).onSubmit(submit)
            }
        }
        .padding(Self.insets)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fieldArea()
        #if os(iOS)
        .overlay(alignment: .bottomTrailing) {
            Button(action: submit) { SendGlyph(.save(enabled: ready)) }
                .buttonStyle(PressStyle(.button)).disabled(!ready).accessibilityLabel("保存")
                .frame(width: ComposerMetrics.slot, height: ComposerMetrics.slot)
        }
        #endif
        .glass(in: .rect(cornerRadius: Self.radius))
        #if os(macOS)
        .resignsFocusOnOutsideClick(focused)
        .onExitCommand { settle(ask.text) }
        .task {
            // 摆出来的那一帧输入框还没进窗口的响应链：这时要焦点，SwiftUI 把它给了回复框
            await NextFrame.wait()
            focused = true
        }
        #else
        .onKeyPress(.escape) {
            settle(ask.text)
            return .handled
        }
        .onAppear { focused = true }
        // 改名多半是换掉，整句选中；批注多半是接着写，停在末尾。SwiftUI 的选区绑定在单行框上不生效（iOS 27 实测），对系统的框直接设
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { ($0.object as? UITextField)?.selectAll(nil) }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) {
            if let view = $0.object as? UITextView { view.selectedRange = NSRange(location: view.text.utf16.count, length: 0) }
        }
        #endif
        .onChange(of: focused) { if !focused { settle(written) } }
        .onDisappear { settle(written) }
    }

    private var icon: some View { Image(ask.icon).readerHidden(true).allowsHitTesting(false) }

    /// 先放下键盘，写好的跟着焦点离开交出去：等它撤走才失去焦点的话，键盘在它淡出之后才开始下落。
    private func submit() { focused = !ready }

    private func settle(_ text: String) {
        guard !settled else { return }
        settled = true
        ask.done(text)
    }
}

extension View {
    /// 手机上这一条贴着键盘，正好压在回复框上：写的时候回复框与它上面那两步让开。宽屏它在主区上方，压不着。
    func yieldsToLine() -> some View {
        #if os(iOS)
        modifier(YieldsToLine())
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct YieldsToLine: ViewModifier {
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        let yielded = workspace.line.ask != nil && workspace.layout == .narrow
        content
            .opacity(yielded ? 0 : 1).animation(Motion.fade, value: yielded)
            .allowsHitTesting(!yielded).readerHidden(yielded)
    }
}
#endif

extension Workspace {
    func askLine(_ icon: Icon, _ prompt: LocalizedStringResource, on card: UUID? = nil, quote: String? = nil, text: String = "", lines: Int = 1, done: @escaping @MainActor (String) -> Void) {
        var id: UUID?
        let ask = LineAsk(icon: icon, prompt: prompt, card: card, quote: quote, text: text, lines: lines) { [weak self] text in
            if self?.line.ask?.id == id { self?.line.ask = nil }
            done(text)
        }
        id = ask.id
        #if os(macOS)
        line.card = nil
        #endif
        line.ask = ask
    }
}
