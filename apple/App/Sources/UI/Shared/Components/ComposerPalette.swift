import CueStore
import SwiftUI

enum ComposerKey { case up, down, accept, dismiss, next, previous }

/// 输入框上方的候选：打 `/` 出命令，打 `@` 出能叫来帮忙的 Agent。
enum ComposerSuggestion: Identifiable, Equatable {
    case command(SlashCommand)
    case agent(AgentKind)

    var id: String {
        switch self {
        case .command(let command): "/\(command.id)"
        case .agent(let agent): "@\(agent.rawValue)"
        }
    }
}

struct ComposerPalette: View {
    let items: [ComposerSuggestion]
    let highlighted: Int
    let pick: (ComposerSuggestion) -> Void
    @Environment(\.palette) private var palette

    private static let maxHeight: CGFloat = 264

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Spacing.hair) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        switch item {
                        case .command(let command): row(command, highlighted: index == highlighted)
                        case .agent(let agent): row(agent, highlighted: index == highlighted)
                        }
                    }
                }
                .padding(.horizontal, Spacing.block).padding(.vertical, Spacing.tight)
            }
            .frame(maxHeight: Self.maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: highlighted) { _, index in
                if items.indices.contains(index) { proxy.scrollTo(items[index].id) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(items.contains { if case .agent = $0 { true } else { false } } ? Text("选择 Agent") : Text("斜杠命令"))
    }

    private func row(_ agent: AgentKind, highlighted: Bool) -> some View {
        Button { pick(.agent(agent)) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                Text("\(agent.mark.image) \(agent.name)").font(Typography.bodyBold).foregroundStyle(palette.ink)
                Spacer(minLength: Spacing.item)
                Text(verbatim: "@" + agent.handle).font(Typography.caption).foregroundStyle(palette.ink3)
            }
            .lineLimit(1)
            .padding(.vertical, Spacing.item)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(RowStyle(selected: highlighted))
        .accessibilityLabel(agent.name)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    private func row(_ command: SlashCommand, highlighted: Bool) -> some View {
        Button { pick(.command(command)) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                VStack(alignment: .leading, spacing: Spacing.hair) {
                    HStack(spacing: Spacing.item) {
                        Text("/" + command.name).font(Typography.bodyBold).foregroundStyle(palette.ink)
                        if let hint = command.hint { Text(hint).font(Typography.meta).foregroundStyle(palette.ink3) }
                    }
                    .lineLimit(1)
                    if let summary = command.summary {
                        Text(summary).font(Typography.meta).foregroundStyle(palette.ink2).lineLimit(1)
                    }
                }
                Spacer(minLength: Spacing.item)
                Text(command.source.label).font(Typography.caption).foregroundStyle(palette.ink3)
            }
            .padding(.vertical, Spacing.item)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(RowStyle(selected: highlighted))
        .accessibilityLabel("/" + command.name)
        .accessibilityValue(Dotted(command.hint, command.summary, command.source.label).spoken)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

nonisolated extension Open<CommandSource> {
    var label: String {
        switch self {
        case .known(.builtin): String(localized: "内置")
        case .known(.extension): String(localized: "扩展")
        case .known(.prompt): String(localized: "模板")
        case .known(.skill): String(localized: "技能命令")
        case .unknown: String(localized: "其他")
        }
    }
}
