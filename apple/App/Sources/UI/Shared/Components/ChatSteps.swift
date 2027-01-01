import SwiftUI

/// 对话右下角的两步：↑ 回到上一条你说的，↓ 回到最新。
/// 停在最新处时只有 ↑、就在角上；离开后 ↓ 从它底下长出来，↑ 让到上面一格，之后不再动、可以连着点。
/// 最新处底下还有一面时（`below`，Cue 页举着的那几件），停在最新处 ↓ 也在，点了去那一面。
struct ChatSteps<Key: Equatable>: View {
    let place: ChatPlace
    let ids: [UUID]
    let mine: Set<UUID>
    let followKey: Key
    let lift: ContentLift
    let below: (() -> Void)?
    @Binding var follow: ChatFollow
    /// 离开最新处那一刻：到了哪，底下是不是已经攒着没看的
    @State private var left: (at: Key, missed: Bool)?
    @Environment(\.replySeat) private var seat

    private var reading: ChatReading { lift.reading }

    private var previous: UUID? { previous(from: reading.edge) }

    private func previous(from edge: ChatAnchor.Edge) -> UUID? {
        let at = switch edge {
        case .unlaid: 0
        case .before(let row): ids.firstIndex(of: row) ?? 0
        case .end: ids.count
        }
        return ids[..<at].last(where: mine.contains)
    }

    private var unseen: Bool { follow.deferred || left.map { $0.missed || $0.at != followKey } ?? false }

    var body: some View {
        let previous = previous, away = reading.away, down = away || below != nil
        ZStack {
            if previous != nil || down {
                VStack(spacing: 0) {
                    if previous != nil { button(.previous, label: ChatStep.previous.title) }
                    if down { button(.latest, label: !away ? "查看等你的" : unseen ? "回到最新，有新内容" : ChatStep.latest.title) }
                }
                .chatSteps(bottom: seat.height)
                .transition(Motion.pop)
            }
        }
        .animation(Motion.glide, value: Shown(up: previous != nil, down: down))
        .animation(Motion.fade, value: unseen)
        .animation(Motion.reduced ? nil : Motion.Send.lift, value: seat.drops)
        .onChange(of: Left(atNewest: follow.atNewest, landed: follow.arrival == .landed)) { left = follow.atNewest ? nil : (followKey, follow.deferred) }
        .onChatStep(at: place, take)
    }

    private func take(_ step: ChatStep) {
        lift.tells()
        switch step {
        case .previous: if let previous = previous(from: lift.above) ?? previous { follow.seek(previous, landing: .step) }
        // 刚点了 ↑、还没动身就改主意的也算
        case .latest: if reading.away || follow.flying { follow.jumpToNewest() } else { below?() }
        }
    }

    private struct Shown: Equatable {
        let up: Bool
        let down: Bool
    }

    /// 离开最新处、或这一趟重新停好时，都从那一刻算起有没有新的
    private struct Left: Equatable {
        let atNewest: Bool
        let landed: Bool
    }

    private func button(_ step: ChatStep, label: LocalizedStringResource) -> some View {
        ChatStepButton(step: step, label: label, dot: step == .latest && unseen) { take(step) }.transition(Motion.appear)
    }
}

/// 右下角那颗玻璃胶囊里的一步。
struct ChatStepButton: View {
    let step: ChatStep
    let label: LocalizedStringResource
    let dot: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Image(step.icon).font(Glyph.controlBold).foregroundStyle(palette.ink)
                .padding(Spacing.tight)
                .cornerDot {
                    if dot { StatusDot(color: palette.ink).transition(Motion.pop) }
                }
                .frame(width: FloatingGlyph.face, height: FloatingGlyph.face)
                .pressFace(.circle)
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
    func chatSteps(bottom: CGFloat) -> some View { modifier(StepsCorner(bottom: bottom)) }

    /// 这一处对话的键盘走一步（`Workspace.stepChat`）。
    func onChatStep(at place: ChatPlace, _ take: @escaping (ChatStep) -> Void) -> some View { modifier(KeyedStep(place: place, take: take)) }
}

private struct StepsCorner: ViewModifier {
    let bottom: CGFloat

    func body(content: Content) -> some View {
        // 不自成一个容器时，玻璃把整块的框记在先来的那颗钮头上：旁白的焦点框罩住两颗，按元素点的中心落在 ↓ 上
        content.accessibilityElement(children: .contain)
            .glass(in: .capsule, interactive: true)
            .padding(FloatingGlyph.margin)
            .padding(.trailing, Spacing.replySide - FloatingGlyph.margin).padding(.bottom, FloatingGlyph.inset + bottom)
    }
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

/// 画面此刻真停在哪：`ChatSteps` 照它显示，`ChatSegments` 照它定哪几段排真的，别处不跟着重算。
@Observable final class ChatReading {
    /// 上一条从哪往上找
    var edge = ChatAnchor.Edge.unlaid
    /// 离开最新处了，底下还有没露出来的
    var away = false
    /// 露着的那几段
    var onScreen: Set<UUID> = []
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

    var title: LocalizedStringResource { self == .previous ? "你的上一条" : "回到最新" }
    var menuTitle: LocalizedStringResource {
        self == .previous ? LocalizedStringResource("你的上一条", table: "Menu") : LocalizedStringResource("回到最新", table: "Menu")
    }
    var icon: Icon { self == .previous ? .toPrevious : .toLatest }
    var key: KeyEquivalent { self == .previous ? .upArrow : .downArrow }
    var symbols: String { self == .previous ? "⌥⌘↑" : "⌥⌘↓" }
}
