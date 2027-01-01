import CueStore
import SwiftUI

/// 每张卡交给了谁。还活着的会话不在这里：它们每走一步都变，样子在同一次读出的会话里（`SessionFeed.session(on:)`）。
nonisolated struct AgentLinks: LibraryPart, Equatable {
    var sessions: [UUID: String] = [:]
    var launching: [UUID: AgentKind] = [:]
    /// 其中结束了的那几条
    var ended: [String: SessionListItem] = [:]

    static func read(from store: isolated CueStore) throws -> AgentLinks {
        let handed = try store.handedSessions(), sessions = handed.compactMapValues { if case .session(let id) = $0 { id } else { nil } }
        return AgentLinks(
            sessions: sessions, launching: handed.compactMapValues { if case .launching(let kind) = $0 { kind } else { nil } },
            ended: try store.endedItems(among: Array(Set(sessions.values))))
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
    @Environment(Workspace.self) private var workspace

    var body: some View {
        if workspace.isLaunching(card) {
            StateSign(shown: SessionShown(status: .delivery(.inTransit(.waking))), side: Self.side)
                .relaySpot(task: card)
                .frame(width: 28, height: 28)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("正在新建会话")
                .help("正在新建会话")
        } else if let item = workspace.services.sessionFeed.session(on: card) {
            let shown = workspace.shown(item), name = item.name(at: workspace.services.speech).title
            #if os(iOS)
            Button { workspace.openSession(item.state.id, sessionID: item.state.sessionID) } label: {
                AgentGrain(agent: item.state.agent, shown: shown, side: Self.side).relaySpot(session: item.state.sessionID)
                    .frame(width: ControlSize.target, height: ControlSize.target).contentShape(.rect)
            }
            .buttonStyle(PressStyle(.inline))
            .accessibilityLabel("\(name) \(shown.presence)")
            .accessibilityHint("打开 Agent 会话")
            #else
            AgentGrain(agent: item.state.agent, shown: shown, side: Self.side)
                .relaySpot(session: item.state.sessionID)
                .padding(Spacing.tight).pressFace(.circle)
                .sessionLink(item.state.sessionID, press: .control)
                .padding(-Spacing.tight)
                .help("已交给会话「\(name)」：\(shown.presence)。点按查看进展")
            #endif
        }
    }
}
