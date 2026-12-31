import CueStore
import SwiftUI

/// 一件任务交给谁：新开一条对话（哪家 Agent、什么模型），或本项目开着的一条。挑谁都在同一颗钮里。
struct HandOffControls: View {
    let draft: TaskDraft
    let facts: TaskFacts
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        let chosen = draft.session, open = HandOffTargets.sessions(services.sessionFeed.live, project: facts.card.projectID, taken: facts.options.taken, shown: workspace.shown)
        let sessions = open.isEmpty ? nil : ChoiceMenu.Section(title: "本项目开着的会话", choices: open.map { item in
            let id = item.state.sessionID
            return ChoiceMenu.Choice(title: .verbatim(name(item)), image: item.state.agent.known.map { .brand($0.mark) }, checked: id == chosen) { draft.target = .session(id) }
        })
        // 没有 Mac 能开时里面是空的，这一格照样占着位
        HStack(spacing: 0) {
            if let item = chosen.flatMap(item) {
                AgentCapsule(pick: AgentPick(
                    kinds: draft.agents?.agents.map(\.kind) ?? [], current: item.state.agent.known ?? .pi, sessions: sessions, session: name(item)
                ) { kind in
                    services.settings.setLaunchPreference(for: facts.card.projectID) { $0.agent = kind }
                    draft.target = .fresh
                })
            } else if let mac = draft.agents {
                LaunchControls(mac: mac, project: facts.card.projectID, sessions: sessions) { draft.target = .fresh }
            }
        }
    }

    private func item(_ session: String) -> SessionListItem? { services.sessionFeed.items.first { $0.state.sessionID == session } }

    private func name(_ item: SessionListItem) -> String { item.name(at: services.speech).title }
}
