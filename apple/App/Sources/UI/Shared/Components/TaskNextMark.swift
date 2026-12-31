import CueStore
import SwiftUI

struct TaskNextMark: View {
    let next: TaskNext
    var primary = false
    var retry = false
    /// 大一号、靠着行尾：看板上待办那几行，一行只有这一颗钮；头一件的（`primary`）再大一号
    var large = false
    @Environment(\.rowHovered) private var lit
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: follow) { label }
            .buttonStyle(PressStyle(.mark))
            .help(retry ? String(localized: "重试") : next.starts ? help : String(localized: "\(next.speech)，\(help)"))
            .accessibilityLabel(retry ? String(localized: "重试") : next.speech)
            .accessibilityHint(help)
    }

    private var label: some View {
        HStack(spacing: Spacing.glyph) {
            switch next {
            case .agent(let shown, let session):
                AgentGrain(agent: session.agent, shown: shown, side: Self.mark).relaySpot(session: session.sessionID)
                if shown.speaksOnTask { Text(shown.label).foregroundStyle(shown.labelTint(palette)) }
            case .start where primary:
                Image(retry ? .retry : .start).font(retry ? Self.glyph : plane).foregroundStyle(palette.onAction)
                    .frame(width: disc, height: disc)
                    .background(palette.action, in: .circle)
                    .pressFace(.circle)
            case .start:
                Image(.start).font(plane).foregroundStyle(palette.ink)
                    .frame(width: disc, height: disc)
                    .background(lit ? palette.track : palette.fill, in: .circle)
                    .pressFace(.circle)
            }
        }
        .font(TaskMetrics.caption)
        .foregroundStyle(palette.ink2)
        .lineLimit(1).fixedSize()
        .frame(minWidth: next.starts ? Self.target : nil, minHeight: Self.target, alignment: edge)
        .contentShape(.rect)
        .animation(Motion.fade, value: lit)
    }

    private var disc: CGFloat { large ? primary ? Self.leadDisc : Self.largeDisc : Self.disc }
    /// 纸飞机四周留白多，比圆里别的图形大一档
    private var plane: Font { Glyph.at((disc * 0.58).rounded()) }
    private static let largeDisc: CGFloat = 34, leadDisc: CGFloat = 48

    #if os(macOS)
    private var edge: Alignment { .leading }
    private static let mark: CGFloat = 13
    static let glyph = Glyph.mark
    static let target: CGFloat = 20
    static let disc: CGFloat = 20
    #else
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    private var edge: Alignment { !primary && !large && (sizeClass == .regular || typeSize.isAccessibilitySize) ? .leading : .trailing }
    private static let mark: CGFloat = 15
    static let glyph = Typography.caption2Bold
    static let target: CGFloat = TaskMetrics.chipTarget
    static let disc: CGFloat = 28
    #endif

    private var help: String {
        switch next {
        case .agent: String(localized: "打开这件任务的会话")
        case .start: startHelp
        }
    }

    private var startHelp: String {
        #if os(macOS)
        if case .start(let leaf) = next, let choice = workspace.localAgents.flatMap({ try? workspace.services.settings.launchChoice(on: $0, in: leaf.projectID) }),
           let agent = choice.agent {
            let brain = [agent.name, choice.current?.displayName].compactMap(\.self).joined(separator: " ")
            return String(localized: "把任务交给 Agent 并开始。新会话使用 \(brain)，打开任务可以更换")
        }
        #endif
        return String(localized: "把任务交给 Agent 并开始")
    }

    private func follow() { workspace.follow(next) }
}
