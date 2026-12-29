import CueStore
import SwiftUI

struct NoticeSlot: View {
    enum Place { case head, rail }

    let place: Place
    var maxWidth: CGFloat?
    var margin: (Workspace.Notice) -> CGFloat = { _ in 0 }
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let notice = workspace.noticeInRail == (place == .rail) ? workspace.notice : nil
        ZStack {
            if let notice {
                NoticeCapsule(notice: notice)
                    .frame(maxWidth: maxWidth)
                    .padding(.horizontal, margin(notice))
                    .transition(Motion.surface(from: place == .rail ? .bottom : .top))
            }
        }
        .animation(notice == nil ? Motion.fade : Motion.nudge ?? Motion.fade, value: notice)
        .onChange(of: workspace.noticeInRail) { workspace.holdNotice(false) }
    }
}

/// 一条提示：左边的图形说是哪一类事，中间一句话，右边至多一样——点整条过去的箭头，或做一件事的钮。宽随字走，放不下就换行、胶囊长高。
/// 会话的那种是一张矮卡，同侧栏里等你的卡（`RailWaitCard`）一家：哪家 Agent、哪件任务、它说的那一句，状态只由颜色说；永远两行，铺满给它的宽。
/// 名字、「新回复」与正文拼成一句粗体的那版折成四行，被说“又有标题又有字”“有点混乱”。
struct NoticeCapsule: View {
    private enum Part { case link, action }

    let notice: Workspace.Notice
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var hovering = false
    @State private var landed = false
    @State private var armed = false
    @FocusState private var focus: Part?
    @Namespace private var undo

    private static let height = ControlSize.regular.height
    private var radius: CGFloat { notice.alert == nil ? Self.height / 2 : Radius.field }
    private var held: Bool { hovering || focus != nil || voiceOver || DebugHooks.noticeHeld }

    var body: some View {
        HStack(spacing: 0) {
            message
            if let action = notice.action { button(action) }
        }
        .frame(minHeight: Self.height)
        .fixedSize(horizontal: false, vertical: true)
        .glass(in: .rect(cornerRadius: radius), interactive: notice.link != nil, depth: notice.alert == nil ? nil : .thick)
        .elevation(.panel)
        .onHover { hovering = $0 }
        #if os(macOS)
        .presetHover($hovering)
        #endif
        .gesture(DragGesture(minimumDistance: Self.fling).onEnded { _ in workspace.notice = nil })
        .allowsHitTesting(notice.takesHits && armed)
        .task(id: notice.id) {
            armed = false
            guard (try? await Task.sleep(for: Self.arming)) != nil else { return }
            armed = true
        }
        .onChange(of: held, initial: true) { was, now in if was != now || now { workspace.holdNotice(now) } }
        .onChange(of: notice.id, initial: true) {
            if held { workspace.holdNotice(true) }
            AccessibilityNotification.Announcement(notice.text.spoken).post()
            if workspace.soundedNotice != notice.id {
                workspace.soundedNotice = notice.id
                if let sound = notice.sound { workspace.services.settings.play(sound) }
            }
        }
        .onAppear { withAnimation((Motion.nudge ?? Motion.fade).delay(Motion.Fade.settle)) { landed = true } }
        .accessibilityHint(notice.link == nil ? "" : "前往查看")
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityAction(.escape) { workspace.notice = nil }
    }

    /// 没有去处时不是按钮：停用的按钮整块压淡，字只剩一半深，键盘也不该停在点了没反应的东西上。
    @ViewBuilder private var message: some View {
        let label = Group { if let alert = notice.alert { card(alert) } else { line } }
        if let link = notice.link {
            Button { workspace.go(to: link) } label: { label.pressFace(.rect(cornerRadius: radius)) }
                .buttonStyle(PressStyle())
                .focused($focus, equals: .link)
                .accessibilityLabel(notice.text.spoken)
        } else {
            label.contentShape(.rect).onTapGesture { workspace.notice = nil }
        }
    }

    private var line: some View {
        HStack(spacing: Spacing.glyph) {
            Label {
                ZStack(alignment: .leading) { Text(unwidowed: notice.text).id(notice.id).transition(.handOff) }
            } icon: {
                mark
            }
            if notice.link != nil { Chevron(.forward).foregroundStyle(palette.ink3) }
        }
        .font(Typography.secondary).emphasis(.bold)
        .lineLimit(4)
        .multilineTextAlignment(.leading)
        .foregroundStyle(palette.ink)
        .padding(.leading, ControlSize.regular.padding)
        .padding(.trailing, notice.action == nil ? ControlSize.regular.padding : Spacing.item)
        .padding(.vertical, ControlSize.regular.verticalPadding)
    }

    private func card(_ alert: SessionAlert) -> some View {
        HStack(spacing: Spacing.group) {
            mark
            ZStack(alignment: .leading) {
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    Text(verbatim: alert.name.title).font(Typography.meta).foregroundStyle(palette.ink3)
                    Text(verbatim: alert.body ?? alert.shown.label).font(Typography.secondary).foregroundStyle(palette.ink)
                }
                .lineLimit(1)
                .id(notice.id).transition(.handOff)
            }
        }
        .padding(.horizontal, Spacing.block + Spacing.tight).padding(.vertical, Spacing.block)
        .frame(maxWidth: .infinity, alignment: .leading)
        .waves(alert.shown, of: alert.session, radius: Radius.field, depth: RailWaitCard.waves, surges: true)
    }

    private var mark: some View {
        ZStack { NoticeMark(tone: notice.tone, undo: undo).id(notice.id) }
            .scaleEffect(landed || Motion.reduced ? 1 : 0.6).opacity(landed ? 1 : 0)
    }

    /// 圆钮上下与右边离胶囊的边一样远。
    private func button(_ action: Workspace.NoticeAction) -> some View {
        Group {
            if let icon = action.icon {
                DiscButton(title: action.title, icon: icon, spins: notice.acted != nil && action.undoes == nil, travels: action.undoes == nil ? nil : undo) { workspace.run(action) }
            } else {
                Button(action.title) { workspace.run(action) }.buttonStyle(ControlButtonStyle(size: .inline))
            }
        }
        .focused($focus, equals: .action)
        .fixedSize()
        .padding(.trailing, DiscButton.inset(in: Self.height))
        .transition(.opacity.animation(Motion.yield))
    }

    private static let fling: CGFloat = 16
    private static let arming: Duration = .milliseconds(500)
}

/// 撤销了的那一条，前面的箭头就是刚点的那一颗：从行尾的钮上滚回句首，新的一句在它身后显出来。
private struct NoticeMark: View {
    let tone: Workspace.Notice.Tone
    let undo: Namespace.ID
    @Environment(\.palette) private var palette

    var body: some View {
        switch tone {
        case .session(let alert): AgentGrain(agent: alert.agent, shown: alert.shown, side: Glyph.largeSize).transition(.handOff)
        case .done: mark(.done, palette.replied)
        case .plain(.undo): Image(.undo).undoArrow(in: undo).transition(Motion.spatial(.rollsBack)).readerHidden(true)
        case .plain(let icon): mark(icon, palette.ink)
        case .needsYou(let icon): mark(icon, palette.waiting)
        case .failure: mark(.failure, palette.failure)
        case .pick: mark(.session, palette.ink)
        }
    }

    private func mark(_ icon: Icon, _ color: Color) -> some View { Image(icon).foregroundStyle(color).readerHidden(true).transition(.handOff) }
}

private extension AnyTransition {
    static var rollsBack: AnyTransition { .asymmetric(insertion: .modifier(active: Turned(degrees: 360), identity: Turned(degrees: 0)), removal: .handOff) }
}

private struct Turned: ViewModifier {
    let degrees: Double
    func body(content: Content) -> some View { content.rotationEffect(.degrees(degrees)) }
}
