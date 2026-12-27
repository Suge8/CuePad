import SwiftUI

/// 这一趟来从哪算起、到哪算完：手机上是停在 Cue 那一格（从它推进会话再退回来还是这一趟），别处是这一页在眼前；App 退到后台、人离开这台都算走了。
/// 先看哪面由 `CueWatch.visit` 定。
struct CueViewing: ViewModifier {
    let thread: CueThread?
    let catchingUp: Bool
    @Binding var seen: [UUID: Date]
    @Binding var follow: ChatFollow
    @Environment(AppServices.self) private var services
    @Environment(Workspace.self) private var workspace
    @PageActive private var active
    #if os(iOS)
    @Environment(\.scenePhase) private var phase
    private var onScreen: Bool { phase == .active }
    private var visiting: Bool { phase != .background && (workspace.layout == .narrow ? workspace.narrowTab == .cue : active) }
    #else
    private var onScreen: Bool { services.viewer.present }
    private var visiting: Bool { active && onScreen }
    #endif
    @State private var appeared = false
    @State private var token = UUID()
    @State private var leaving: Task<Void, Never>?

    static let dwell: Duration = .seconds(1)

    private var present: Bool { active && onScreen && appeared }
    /// 举着要你定的那几件时对话不在眼前：里面的新消息不算看过，Cue 又开口照常通知。
    private var watching: Bool { present && workspace.cue.face == .talk }

    /// 能停到第一条没看过的上了。刚说的那句还在写时先等着：写成了，之前的就都不算没看过；没写成，照样从第一条没看过的看起。
    private var lands: Bool { watching && !catchingUp && thread != nil && !workspace.launching.contains(.cue) }
    /// 眼前露着的算不算看过
    private var reading: Bool { watching && !catchingUp && !follow.arrival.passing }

    func body(content: Content) -> some View {
        content
            .onChange(of: visiting, initial: true) { _, on in visit(on) }
            .onAppear { appeared = true }
            .onDisappear {
                appeared = false
                services.viewer.showCue(false, by: token)
            }
            .onChange(of: follow.arrival) { _, arrival in if arrival == .steered { workspace.cue.stay() } }
            .onChange(of: workspace.cue.face) { _, face in if face == .talk { follow.reopen() } }
            // 每次翻到对话都重新落一次，不只来的那一下：举着的时候 Cue 说的几条，从第一条没看过的看起
            .onChange(of: watching, initial: true) { _, on in
                services.viewer.showCue(on, by: token)
                guard on else { return }
                follow.oweLanding()
                land()
            }
            .onChange(of: lands) { land() }
            .onChange(of: thread?.unread) { land() }
            .task(id: Reading(seen: Set(seen.keys), counts: reading)) { await mark() }
    }

    /// 宽屏收起这一栏是滑出去的，滑完才算走：一走就备好下一次先看的那面，收起那一下就备的话，人还看着它往外滑，里面的对话当场换成要你定的那几件。
    private func visit(_ on: Bool) {
        leaving?.cancel()
        guard !on, onScreen, workspace.layout == .wide else { return workspace.cue.visit(on) }
        leaving = Task {
            guard (try? await Task.sleep(for: WideSlide.duration)) != nil else { return }
            workspace.cue.visit(false)
        }
    }

    private struct Reading: Equatable {
        let seen: Set<UUID>
        let counts: Bool
    }

    private func land() {
        guard follow.arrival == .owed, lands, let thread else { return }
        let first: UUID?
        do { first = try services.store.snapshot { try $0.cueUnread().first }.value } catch {
            workspace.fail(error)
            return
        }
        if let first, !thread.unread.contains(first) { return }
        follow.land(on: first)
    }

    private func mark() async {
        guard reading else { return }
        do { try await Task.sleep(for: Self.dwell) } catch { return }
        workspace.cue.stay()
        // 停够了才看眼前是哪几条，不在等之前记：`seen` 在同一帧里变两次时 `task(id:)` 丢掉后一次、不重新等，等之前记的那条早已不在眼前
        guard let thread, let latest = seen.filter({ thread.unread.contains($0.key) }).values.max() else { return }
        do { try await services.store.mark(.cueRead, at: latest) } catch { workspace.fail(error) }
    }
}

/// 被盖着的那截仍在滚动区里，可见性回调（`onScrollVisibilityChange`）分不出，所以按滚动区此刻的边界自己比；只报变化，
/// 浮着的那块的高在这里读，升起时每帧变也只重算新消息的这一格。
/// 滚动区这个坐标空间不含上下的边（`ChatLayout.edge`），浮着那块的高却是从滚动区真正的下沿量起：比之前补回这一截。
/// 末尾按最后一行字算，不按气泡的下沿（量的这一线抬起气泡的下内边距）：最后一颗气泡的底常常刚好压在输入框的上沿下一两点，
/// 字全露着也读不到它。拆掉时（读过了不再是新消息、离屏远的段换成空白）报一次不在：甩过去的不留下"看见了"。
struct CueEndProbe: View {
    let seen: (Bool) -> Void
    @Environment(\.chatBottomInset) private var covered

    var body: some View {
        Color.clear.frame(height: 1)
            .onGeometryChange(for: Bool.self) { [covered] proxy in
                guard let visible = proxy.bounds(of: .scrollView) else { return false }
                return visible.minY <= ChatLayout.edge && 1 <= visible.maxY + ChatLayout.edge - covered
            } action: { seen($0) }
            .onDisappear { seen(false) }
            .padding(.bottom, CueBubble.padding.bottom)
    }
}

struct CueUnreadDot: View {
    let unread: Bool
    @Environment(\.palette) private var palette

    nonisolated static let gap = Spacing.glyph
    static let room = StatusDot.size + gap + Spacing.item

    var body: some View {
        Text(verbatim: " ").font(Typography.reading).hidden()
            .frame(width: StatusDot.size)
            .overlay {
                if unread { StatusDot(color: palette.replied).transition(.opacity) }
            }
            .animation(Motion.fade, value: unread)
            .padding(.top, CueBubble.padding.top)
            .accessibilityLabel("新消息")
            .readerHidden(!unread)
    }
}
