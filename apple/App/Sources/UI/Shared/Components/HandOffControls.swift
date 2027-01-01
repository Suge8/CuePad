import CueStore
import SwiftUI

/// 一件任务交给谁：新开一条对话（哪家 Agent、什么模型），或本项目已有的一条。挑谁都在同一颗钮里。
struct HandOffControls: View {
    let draft: TaskDraft
    let facts: TaskFacts
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services

    var body: some View {
        let taker = draft.taker(in: workspace), listed = HandOffTargets.sessions(services.sessionFeed.live, project: facts.card.projectID, options: facts.options, shown: workspace.shown)
        let sessions = listed.isEmpty ? nil : ChoiceMenu.Section(title: "本项目的会话", choices: listed.map { item in
            ChoiceMenu.Choice(title: .verbatim(name(item)), image: item.state.agent.known.map { .brand($0.mark) }, checked: item.id == taker?.id) {
                draft.target = item.id == facts.options.planned?.id ? .planned : .session(item.state.sessionID)
            }
        })
        // 没有 Mac 能开时里面是空的，这一格照样占着位
        HStack(spacing: 0) {
            if let taker {
                AgentCapsule(pick: AgentPick(
                    kinds: draft.agents?.agents.map(\.kind) ?? [], current: taker.state.agent.known ?? .pi, sessions: sessions, session: name(taker)
                ) { kind in
                    services.settings.setLaunchPreference(for: facts.card.projectID) { $0.agent = kind }
                    draft.target = .fresh
                })
            } else if let mac = draft.agents {
                LaunchControls(mac: mac, project: facts.card.projectID, sessions: sessions) { draft.target = .fresh }
            }
        }
    }

    private func name(_ item: SessionListItem) -> String { item.name(at: services.speech).title }
}
