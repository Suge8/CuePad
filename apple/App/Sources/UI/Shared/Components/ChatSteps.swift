import SwiftUI

/// 对话右下角的两步：↑ 回到上一条你说的，↓ 回到最新。
/// 停在最新处时只有 ↑、就在角上；离开后 ↓ 从它底下长出来，↑ 让到上面一格，之后不再动、可以连着点。
struct ChatSteps<Key: Equatable>: View {
    let place: ChatPlace
    let ids: [UUID]
    let mine: Set<UUID>
    let followKey: Key
    let reading: ChatReading
    @Binding var follow: ChatFollow
    @State private var leftAt: Key?
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.chatBottomInset) private var bottomInset
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var previous: UUID? {
        guard let above = reading.above, let at = ids.firstIndex(of: above) else { return nil }
        return ids[...at].last(where: mine.contains)
    }

    private var unseen: Bool { leftAt.map { $0 != followKey } ?? false }

    var body: some View {
        let previous = previous, away = follow.away
        ZStack {
            if previous != nil || away {
                VStack(spacing: 0) {
                    if previous != nil {
                        button(.previous)
                    }
                    if away {
                        button(.latest)
                    }
                }
                // 不自成一个容器时，玻璃把整块的框记在先来的那颗钮头上：旁白的焦点框罩住两颗，按元素点的中心落在 ↓ 上
                .accessibilityElement(children: .contain)
                .glass(in: .capsule, interactive: true, ink: .clear)
                .transition(Motion.pop(reduceMotion: reduceMotion))
            }
        }
        .padding(FloatingGlyph.margin)
        .padding(.trailing, FloatingGlyph.inset).padding(.bottom, FloatingGlyph.inset + bottomInset)
        .animation(Motion.spatial(Motion.nudge, reduceMotion: reduceMotion), value: Shown(up: previous != nil, down: away))
        .animation(Motion.fade, value: unseen)
        .onChange(of: follow.atNewest) { _, atNewest in leftAt = atNewest ? nil : followKey }
        .onChange(of: workspace.chatStep) { _, request in
            if let request, request.place == place { take(request.step) }
        }
    }

    private func take(_ step: ChatStep) {
        switch step {
        case .previous: if let previous { follow.seek(previous, landing: .step) }
        case .latest: follow.jumpToNewest()
        }
    }

    private struct Shown: Equatable {
        let up: Bool
        let down: Bool
    }

    private func button(_ step: ChatStep) -> some View {
        Button { take(step) } label: {
            Image(step.icon).font(Glyph.controlBold).foregroundStyle(palette.ink)
                .padding(Spacing.tight)
                .cornerDot {
                    if step == .latest, unseen { StatusDot(color: palette.ink).transition(Motion.pop(reduceMotion: reduceMotion)) }
                }
                .frame(width: FloatingGlyph.face, height: FloatingGlyph.face)
                .contentShape(.rect.inset(by: -FloatingGlyph.margin))
        }
        .buttonStyle(PressStyle(.button))
        .accessibilityLabel(Text(step == .latest && unseen ? "回到最新，有新内容" : step.title))
        #if os(macOS)
        .help(Text("\(String(localized: step.title))（\(step.symbols)）"))
        #endif
        .transition(Motion.appear(reduceMotion: reduceMotion))
    }
}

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
