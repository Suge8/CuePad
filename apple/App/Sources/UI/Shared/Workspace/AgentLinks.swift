import CueStore
import SwiftUI

nonisolated struct AgentLinks: Sendable, Equatable {
    var items: [UUID: SessionListItem]
    var launching: [UUID: AgentKind]

    static func read(from store: isolated CueStore) throws -> AgentLinks {
        let handed = try store.handedSessions()
        let sessions = try store.sessionItems(sessionIDs: handed.values.compactMap { if case .session(let id) = $0 { id } else { nil } })
        return AgentLinks(
            items: handed.compactMapValues { if case .session(let id) = $0 { sessions[id] } else { nil } },
            launching: handed.compactMapValues { if case .launching(let kind) = $0 { kind } else { nil } })
    }
}

struct AgentDot: View {
    let card: UUID
    static let overhang: CGFloat = 8
    #if os(iOS)
    private static let side: CGFloat = 14
    #else
    private static let side: CGFloat = 12
    #endif
    private var agents: AgentLinks { workspace.agentLinks }
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if workspace.isLaunching(card, in: agents) {
            StateSign(shown: SessionShown(status: .delivery(.inTransit(.waking))), side: Self.side)
                .relaySpot(task: card)
                .frame(width: 28, height: 28)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在新建会话")
                .help("正在新建会话")
        } else if let item = agents.items[card] {
            let shown = workspace.shown(item), name = item.name(at: workspace.services.speech).title
            #if os(iOS)
            Button { workspace.openSession(item.state.id, sessionID: item.state.sessionID) } label: {
                AgentGrain(agent: item.state.agent, shown: shown, side: Self.side).relaySpot(session: item.state.sessionID, row: .task)
                    .frame(width: ControlSize.target, height: ControlSize.target).contentShape(.rect)
            }
            .buttonStyle(PressStyle(.inline))
            .accessibilityLabel("\(name) \(shown.presence)")
            .accessibilityHint("打开 Agent 会话")
            #else
            AgentGrain(agent: item.state.agent, shown: shown, side: Self.side)
                .relaySpot(session: item.state.sessionID, row: .task)
                .padding(Spacing.tight).pressFace(.circle)
                .sessionLink(item.state.sessionID, press: .control)
                .padding(-Spacing.tight)
                .help("已交给会话「\(name)」：\(shown.presence)。点按查看进展")
            #endif
        }
    }
}
