import SwiftUI

/// 对话右下角的两步：↑ 回到上一条你说的，↓ 回到最新。
/// 停在最新处时只有 ↑、就在角上；离开后 ↓ 从它底下长出来，↑ 让到上面一格，之后不再动、可以连着点。
/// 最新处底下还有一面时（`below`，Cue 页举着的那几件），停在最新处 ↓ 也在，点了去那一面。
struct ChatSteps<Key: Equatable>: View {
    let place: ChatPlace
    let ids: [UUID]
    let mine: Set<UUID>
    let followKey: Key
    let reading: ChatReading
    let below: (() -> Void)?
    @Binding var follow: ChatFollow
    @State private var leftAt: Key?
    @Environment(\.chatBottomInset) private var bottomInset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var previous: UUID? {
        guard let above = reading.above, let at = ids.firstIndex(of: above) else { return nil }
        return ids[...at].last(where: mine.contains)
    }

    private var unseen: Bool { leftAt.map { $0 != followKey } ?? false }

    var body: some View {
        let previous = previous, away = follow.away, down = away || below != nil
        ZStack {
            if previous != nil || down {
                VStack(spacing: 0) {
                    if previous != nil { button(.previous, label: ChatStep.previous.title) }
                    if down { button(.latest, label: !away ? "看要你定的" : unseen ? "回到最新，有新内容" : ChatStep.latest.title) }
                }
                .chatSteps(bottom: bottomInset)
                .transition(Motion.pop(reduceMotion: reduceMotion))
            }
        }
        .animation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion), value: Shown(up: previous != nil, down: down))
        .animation(Motion.fade, value: unseen)
        .onChange(of: follow.atNewest) { _, atNewest in leftAt = atNewest ? nil : followKey }
        .onChatStep(at: place, take)
    }

    private func take(_ step: ChatStep) {
        switch step {
        case .previous: if let previous { follow.seek(previous, landing: .step) }
        case .latest: if follow.away { follow.jumpToNewest() } else { below?() }
        }
    }

    private struct Shown: Equatable {
        let up: Bool
        let down: Bool
    }

    private func button(_ step: ChatStep, label: LocalizedStringResource) -> some View {
        ChatStepButton(step: step, label: label, dot: step == .latest && unseen) { take(step) }.transition(Motion.appear(reduceMotion: reduceMotion))
    }
}

/// 右下角那颗玻璃胶囊里的一步。
struct ChatStepButton: View {
    let step: ChatStep
    let label: LocalizedStringResource
    let dot: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(step.icon).font(Glyph.controlBold).foregroundStyle(palette.ink)
                .padding(Spacing.tight)
                .cornerDot {
                    if dot { StatusDot(color: palette.ink).transition(Motion.pop(reduceMotion: reduceMotion)) }
                }
                .frame(width: FloatingGlyph.face, height: FloatingGlyph.face)
                .contentShape(.rect.inset(by: -FloatingGlyph.margin))
        }
        .buttonStyle(PressStyle(.button))
        .accessibilityLabel(Text(label))
        #if os(macOS)
        .help(Text("\(String(localized: label))（\(step.symbols)）"))
        #endif
    }
}

extension View {
    /// 那一两步待的地方：右下角，回复框上方。
    func chatSteps(bottom: CGFloat) -> some View {
        // 不自成一个容器时，玻璃把整块的框记在先来的那颗钮头上：旁白的焦点框罩住两颗，按元素点的中心落在 ↓ 上
        accessibilityElement(children: .contain)
            .glass(in: .capsule, interactive: true, ink: .clear)
            .padding(FloatingGlyph.margin)
            .padding(.trailing, FloatingGlyph.inset).padding(.bottom, FloatingGlyph.inset + bottom)
    }

    /// 这一处对话的键盘走一步（`Workspace.stepChat`）。
    func onChatStep(at place: ChatPlace, _ take: @escaping (ChatStep) -> Void) -> some View { modifier(KeyedStep(place: place, take: take)) }

    /// 滚到头了手指还往外拉：拉过一截就去那一头外面的另一面。只认手指按着的，惯性撞到头的不算。
    func pulledPast(_ edge: VerticalEdge, _ action: (() -> Void)?) -> some View { modifier(PulledPast(edge: edge, action: action)) }
}

private struct KeyedStep: ViewModifier {
    let place: ChatPlace
    let take: (ChatStep) -> Void
    @Environment(Workspace.self) private var workspace
    @PageActive private var active

    func body(content: Content) -> some View {
        content.onChange(of: workspace.chatStep) { _, request in
            if active, let request, request.place == place { take(request.step) }
        }
    }
}

private struct PulledPast: ViewModifier {
    let edge: VerticalEdge
    let action: (() -> Void)?
    @State private var held = false

    private static let reach: CGFloat = 56

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in held = phase == .interacting }
            .onScrollGeometryChange(for: Bool.self) { [edge] geometry in
                let read = geometry.contentOffset.y + geometry.contentInsets.top
                return (edge == .top ? -read : read - max(0, geometry.contentSize.height - geometry.containerSize.height)) > Self.reach
            } action: { _, past in
                guard past, held, let action else { return }
                #if os(macOS)
                SwipeOwner.keep()
                #endif
                action()
            }
    }
}

#if os(macOS)
/// 拉过头是手指没松就换了面。手机上一次触摸从头到尾归起手的那块滚动区；Mac 每一下都按此刻指针底下是谁来派，剩下的（连同松手、惯性）会落到新露出的那面：
/// 那面平白滚走一截，原来那块等不到松手，停在拉开的地方。照手机的来：剩下的仍交给起手的那块，到下一次滑动开始为止。
@MainActor private enum SwipeOwner {
    private static var monitor: Any?

    static func keep() {
        guard let event = NSApp.currentEvent, event.type == .scrollWheel, let under = event.window?.contentView?.hitTest(event.locationInWindow),
              let owner = sequence(first: under, next: \.superview).reduce(nil as NSScrollView?, { $1 as? NSScrollView ?? $0 }) else { return }
        release()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak owner] event in
            guard event.phase.isDisjoint(with: [.began, .mayBegin]), !(event.phase.isEmpty && event.momentumPhase.isEmpty) else {
                release()
                return event
            }
            owner?.scrollWheel(with: event)
            return nil
        }
    }

    private static func release() {
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
    }
}
#endif

/// 滚动区写、只有 `ChatSteps` 读：对话不跟着重算。
@Observable final class ChatReading {
    /// 在可见区上沿以上起头的最后一条
    var above: UUID?
}

nonisolated enum ChatPlace: Hashable {
    case session(UUID)
    case cue
}

/// 键盘叫一处对话走一步（`Workspace.stepChat`）。
struct ChatStepRequest: Equatable {
    let step: ChatStep
    let place: ChatPlace
    let id = UUID()
}

/// 两步各叫什么、什么图形、哪个键：钮、Mac 菜单、iPad 外接键盘都从这里取。
enum ChatStep: Int {
    case previous, latest

    var title: LocalizedStringResource { self == .previous ? "上一条你说的" : "回到最新" }
    var menuTitle: LocalizedStringResource {
        self == .previous ? LocalizedStringResource("上一条你说的", table: "Menu") : LocalizedStringResource("回到最新", table: "Menu")
    }
    var icon: Icon { self == .previous ? .toPrevious : .toLatest }
    var key: KeyEquivalent { self == .previous ? .upArrow : .downArrow }
    var symbols: String { self == .previous ? "⌥⌘↑" : "⌥⌘↓" }
}
