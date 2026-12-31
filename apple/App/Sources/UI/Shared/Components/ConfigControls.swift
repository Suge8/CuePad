import CueStore
import SwiftUI


enum ConfigPick { case model, thinking }


struct AgentPick {
    let kinds: [AgentKind]
    let current: AgentKind
    /// 也能交给的开着的会话；挑了其中一条的，是那条的名字
    var sessions: ChoiceMenu.Section?
    var session: String?
    let choose: (AgentKind) -> Void

    var name: String { session ?? current.name }
    var choosable: Bool { kinds.count > 1 || !kinds.contains(current) || sessions != nil }

    var menu: [ChoiceMenu.Section] {
        [ChoiceMenu.Section(title: "Agent", choices: kinds.map { kind in
            ChoiceMenu.Choice(title: .verbatim(kind.name), image: .brand(kind.mark), checked: session == nil && kind == current) { choose(kind) }
        })] + (sessions.map { [$0] } ?? [])
    }
}


struct ModelMenu {
    let models: [ModelOption]
    var defaultModel: ModelKey?
    let current: ModelKey?
    /// 这份清单是哪台 Mac 上的哪一家（`AppServices.refreshModels`）
    let host: String?
    let agent: AgentKind?
    let choose: (ModelOption) -> Void

    func sections(quotas: [AccountQuota], at now: Date) -> [ChoiceMenu.Section] {
        ModelLabel.groups(models).map { group in
            ChoiceMenu.Section(
                title: .verbatim(group.models.first?.account?.source != nil ? group.provider.name : group.models.first.map { ModelLabel.title($0, quotas: quotas, at: now) } ?? group.provider.name), image: group.provider.mark.map(ChoiceMenu.Glyph.brand),
                choices: group.models.map { model in
                    ChoiceMenu.Choice(
                        title: .verbatim(model.displayName), subtitle: model.account?.source != nil ? .verbatim(ModelLabel.title(model, quotas: quotas, at: now)) : model.key == defaultModel ? "默认" : nil, image: BrandMark.model(model).map(ChoiceMenu.Glyph.brand),
                        checked: model.key == current) { choose(model) }
                })
        }
    }
}


extension ModelMenu {
    static func session(_ session: SessionAddress, models: [ModelOption], current: ModelKey?, in workspace: Workspace) -> ModelMenu {
        ModelMenu(models: models, current: current, host: session.host, agent: session.agent.known) { model in
            workspace.attempt { _ = try await workspace.services.configure(SessionConfig(model: model.key), for: session) }
        }
    }
}


struct ConfigControls<Trailing: View>: View {
    var agent: AgentPick?
    let models: ModelMenu
    let shown: ConfigShown
    let unnamed: LocalizedStringResource
    let levels: [ThinkingLevel]
    let chooseThinking: (ThinkingLevel) -> Void
    let chooseFast: (Bool) -> Void
    let opening: Binding<ConfigPick?>
    let trailing: Trailing
    var alignment = Alignment.leading
    @Environment(AppServices.self) var services
    @State private var picking = BubbleSwitch(open: DebugHooks.modelMenu)

    init(
        agent: AgentPick? = nil, models: ModelMenu, shown: ConfigShown, unnamed: LocalizedStringResource = "模型", levels: [ThinkingLevel],
        opening: Binding<ConfigPick?> = .constant(nil), chooseThinking: @escaping (ThinkingLevel) -> Void,
        chooseFast: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.agent = agent
        self.models = models
        self.shown = shown
        self.unnamed = unnamed
        self.levels = levels
        self.opening = opening
        self.chooseThinking = chooseThinking
        self.chooseFast = chooseFast
        self.trailing = trailing()
    }

    /// 工具排的字号上限（同 Cue 面板的做法）：按最坏的一排定——最窄的 iPhone（375 宽）、英文，模型与思考、加速、上下文全在，
    /// 收完各步（`ConfigRow`）仍一颗不少、不压发送钮的那一档，实测 xxLarge（模型与思考分两颗时量的）；再大一档 xxxLarge 时英文的上下文压到发送钮下面。
    /// 泛型类型里放不了静态存储属性。
    static var largestType: DynamicTypeSize { .xxLarge }

    func aligned(_ alignment: Alignment) -> Self {
        var aligned = self
        aligned.alignment = alignment
        return aligned
    }

    var body: some View {
        ConfigRow {
            if let agent { AgentCapsule(pick: agent).layoutValue(key: ConfigGive.self, value: [.agent]) }
            ModelPick(models: models, current: shown.model, unnamed: unnamed, pending: shown.pending, quotas: services.accountQuotas.items,
                      meter: ThinkingMeter(levels: levels, current: shown.thinking), chooseThinking: chooseThinking, picking: $picking)
                .layoutValue(key: ConfigGive.self, value: [.model])
            if shown.model?.supportsFast == true {
                FastCapsule(fast: shown.fast, choose: chooseFast)
            }
            trailing
        }
        .dynamicTypeSize(...Self.largestType)
        .frame(maxWidth: .infinity, alignment: alignment)
        .onChange(of: opening.wrappedValue) { _, pick in
            guard pick != nil else { return }
            opening.wrappedValue = nil
            picking.open = true
        }
        #if os(macOS)
        .onChange(of: picking.open) { if picking.open, let host = models.host, let agent = models.agent { services.refreshModels(of: agent, on: host) } }
        #endif
    }
}

/// 放不下时按 `Give` 的次序一步步让，够了就停，每一步把标了它的胶囊换成下一档短写法（胶囊里的 `ViewThatFits`，按"比现在窄一点"去量）。
/// 先收字、留标志与操作；不把胶囊收进"⋯"：排版定不了菜单里该有哪几项（`Layout` 不能藏起子视图，藏不掉的照样被读屏读到、点到），一律收短、留在原地。
/// 所有压缩档用尽仍放不下时才折行；新增的尾部动作不能伸到发送钮下面，也不裁掉操作。
private struct ConfigRow: Layout {
    enum Give: CaseIterable { case wording, spacing, agent, model }

    private static let spacing = Spacing.glyph
    private static let tightSpacing = Spacing.hair

    private struct Arrangement {
        var widths: [CGFloat]
        var spacing: CGFloat
        var width: CGFloat { widths.reduce(0, +) + spacing * CGFloat(max(widths.count - 1, 0)) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = arrange(in: proposal.width, subviews)
        let frames = frames(row, in: proposal.width, subviews)
        return CGSize(width: min(row.width, proposal.width ?? row.width), height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let row = arrange(in: proposal.width, subviews)
        let frames = frames(row, in: proposal.width, subviews)
        for index in subviews.indices {
            let frame = frames[index]
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.midY), anchor: .leading,
                                 proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ row: Arrangement, in available: CGFloat?, _ subviews: Subviews) -> [CGRect] {
        let height = height(row, subviews)
        var x: CGFloat = 0, y: CGFloat = 0
        return row.widths.map { width in
            if x > 0, let available, x + width > available {
                x = 0
                y += height + Self.tightSpacing
            }
            let frame = CGRect(x: x, y: y, width: width, height: height)
            x += width + row.spacing
            return frame
        }
    }

    private func height(_ row: Arrangement, _ subviews: Subviews) -> CGFloat {
        subviews.indices.map { subviews[$0].sizeThatFits(ProposedViewSize(width: row.widths[$0], height: nil)).height }.max() ?? 0
    }

    private func arrange(in available: CGFloat?, _ subviews: Subviews) -> Arrangement {
        var row = Arrangement(widths: subviews.map { $0.sizeThatFits(.unspecified).width }, spacing: Self.spacing)
        guard let available else { return row }
        for give in Give.allCases where row.width > available {
            switch give {
            case .spacing:
                row.spacing = Self.tightSpacing
            case .model:
                for index in subviews.indices where subviews[index][ConfigGive.self].contains(give) {
                    row.widths[index] = width(of: subviews[index], in: max(0, available - row.width + row.widths[index]))
                }
            case .wording, .agent:
                for index in subviews.indices where subviews[index][ConfigGive.self].contains(give) {
                    row.widths[index] = width(of: subviews[index], in: max(0, row.widths[index] - 1))
                }
            }
        }
        return row
    }

    private func width(of subview: LayoutSubview, in room: CGFloat) -> CGFloat {
        subview.sizeThatFits(ProposedViewSize(width: room, height: nil)).width
    }
}

nonisolated private struct ConfigGive: LayoutValueKey {
    static let defaultValue: Set<ConfigRow.Give> = []
}


struct SessionConfigControls: View {
    let session: SessionAddress
    /// Agent 在干活（缓存读数按它判断还热不热，`CacheNote`）
    let working: Bool
    let models: [ModelOption]
    let shown: ConfigShown
    var cache: ChatMessage.Tools.Cache?
    var opening: Binding<ConfigPick?> = .constant(nil)
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        ConfigControls(models: menu, shown: shown, levels: shown.model?.thinkingLevels ?? [], opening: opening, chooseThinking: {
            configure(SessionConfig(thinking: $0))
        }, chooseFast: {
            configure(SessionConfig(fast: $0))
        }) {
            ContextGauge(session: session, working: working, meter: shown.context.flatMap(ContextMeter.init), cache: cache)
                .layoutValue(key: ConfigGive.self, value: [.wording])
        }
    }

    private var menu: ModelMenu { .session(session, models: models, current: shown.model?.key, in: workspace) }

    private func configure(_ config: SessionConfig) {
        workspace.attempt { _ = try await services.configure(config, for: session) }
    }
}
