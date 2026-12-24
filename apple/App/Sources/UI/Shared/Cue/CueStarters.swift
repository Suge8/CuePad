import CueStore
import SwiftUI

/// 建议里只点名接入了的 Agent：只接了 Codex 的人看到“让 Antigravity…”会以为得再装一家。接入记在 Mac 本机的设置里，
/// 所以只有 Cue 就在这台 Mac 上时点名；手机上、Cue 在别的 Mac 上时说不带名字的那几句。
struct CueStarters: View {
    @Environment(Workspace.self) private var workspace
    #if os(macOS)
    @Environment(AppServices.self) private var services
    @State private var agents: MacAgents?
    #endif

    var body: some View {
        let offered = workspace.cue.draft.isEmpty(accepting: .files) && workspace.services.voice.canStart
        VStack(alignment: .trailing, spacing: Spacing.item) {
            ForEach(Self.lines(named), id: \.self) { line in
                Button {
                    workspace.cue.draft.text = line
                    workspace.cueFocusPending = true
                } label: {
                    Text(verbatim: line)
                }
                .buttonStyle(ControlButtonStyle(kind: .glass))
            }
        }
        // 点一句是把它填进输入框：框里已经有你写的、或正在通话时不给点，免得把写好的换掉。淡掉、位子留着，清空了原处再出来
        .opacity(offered ? 1 : 0)
        .allowsHitTesting(offered)
        .readerHidden(!offered)
        .animation(Motion.fade, value: offered)
        #if os(macOS)
        .observing(services.store, id: workspace.cue.hostID, into: $agents, onError: workspace.fail) { [host = services.hostID] in
            try $0.macAgents(on: host)
        }
        #endif
    }

    private var named: [AgentKind] {
        #if os(macOS)
        guard workspace.cue.hostID == services.hostID else { return [] }
        return (agents?.kinds ?? []).filter(services.isConnected)
        #else
        []
        #endif
    }

    static func lines(_ agents: [AgentKind]) -> [String] {
        let first = agents.first?.name, second = agents.dropFirst().first?.name
        return [
            first.map { String(localized: "用 \($0) 做个番茄钟网页，截图给我") } ?? String(localized: "做个番茄钟网页，截图给我"),
            second.map { String(localized: "让 \($0) 比比三款笔记 App") } ?? String(localized: "比比三款笔记 App，写页总结"),
            String(localized: "以后推代码前先问我"),
        ]
    }
}
