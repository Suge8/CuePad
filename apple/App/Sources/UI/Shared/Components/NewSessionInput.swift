import CueStore
import SwiftUI

struct NewSessionInput: View {
    let start: SessionStart
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @State private var choice: ProjectFolders.LaunchPlace.ID?
    @State private var draft: ComposerDraft
    @State private var agents: MacAgents?
    @FocusState private var focused: Bool
    /// 预热时（`Prewarm`）建在看不见的地方、不在前台：不接着上次开会话的进度，也不要键盘
    @PageActive private var active

    init(start: SessionStart) {
        self.start = start
        _draft = State(initialValue: start.draft)
    }

    private var chosen: ProjectFolders.LaunchPlace? {
        let places = workspace.launchPlaces
        return places.first { $0.id == choice } ?? start.place(among: places)
    }
    private var launching: SessionLaunching { workspace.sessionLaunching(.form) }
    private var phase: LaunchProgress.Phase { launching.phase(at: services.speech) }
    private var brain: AgentModelChoice? { agents.flatMap { try? services.settings.launchChoice(on: $0, in: chosen?.project.id) } }
    private var canStart: Bool {
        chosen?.host != nil && brain != nil && launching.canSubmit(at: services.speech) && !launching.inFlight(at: services.speech)
    }

    var body: some View {
        composer.composerNotice(status != nil) { if let status { LaunchStatusLine(status: status) } }
            #if os(macOS)
            .frame(width: BubbleMetrics.width)
            #endif
    }

    private var composer: some View {
        Composer(
            draft: $draft, prompt: nil, label: "新会话的第一句话", focus: $focused,
            cardsFrom: chosen?.project.id,
            tooled: brain != nil, submit: launch,
            header: { header.padding(.horizontal, Spacing.group).padding(.top, Spacing.item) },
            tools: { if let agents { LaunchControls(mac: agents, project: chosen?.project.id) } },
            send: {
                Button(action: launch) { SendGlyph(canStart ? .ready : .idle) }
                    .buttonStyle(PressStyle(.button)).disabled(!canStart).accessibilityLabel("开始")
            })
        .disabled(launching.inFlight(at: services.speech))
        .confirmsLaunchAgain(launching)
        .onAppear {
            guard active else { return }
            workspace.resume(.form, opened: Workspace.entering(start))
            #if os(iOS)
            focused = true
            #endif
        }
        #if os(macOS)
        .task {
            // 浮层出现的那一帧文字区还没进窗口的响应链：下一帧再接键盘
            guard active else { return }
            await NextFrame.wait()
            focused = true
        }
        #endif
        .observingLaunchAgents(id: chosen?.host, into: $agents, onError: workspace.fail) { [host = chosen?.host] _ in host }
    }

    private var header: some View {
        HStack(spacing: Spacing.item) {
            MenuButton(sections: [ChoiceMenu.Section(choices: workspace.launchPlaces.map { place in
                ChoiceMenu.Choice(
                    title: .verbatim(Dotted(place.project.shownName, place.detail).visible),
                    checked: place.id == chosen?.id) { choice = place.id }
            })], accessibilityLabel: chosen.map { "在哪开：\($0.project.shownName)" } ?? "在哪开：没选") {
                DestinationChip(title: Text(Dotted(String(localized: "新会话"), chosen?.project.shownName ?? String(localized: "选在哪开")))) {
                    if let project = chosen?.project { ProjectGlyph(project: project, size: 13) }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var status: LaunchStatus? {
        LaunchStatus(noMac: chosen != nil && chosen?.host == nil, phase: phase, agents: agents)
    }

    private func launch() {
        workspace.submitSession(in: chosen, draft: draft, choice: brain, opened: Workspace.entering(start))
    }
}

enum LaunchStatus {
    case noMac, phase(LaunchProgress.Phase), noAgents(MacAgents)

    init?(noMac: Bool, phase: LaunchProgress.Phase, agents: MacAgents?) {
        if noMac { self = .noMac } else if phase != .idle { self = .phase(phase) }
        else if let agents, (try? agents.launchAgent(nil)) == nil { self = .noAgents(agents) } else { return nil }
    }
}

struct LaunchStatusLine: View {
    let status: LaunchStatus
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            switch status {
            case .noMac: MacInputNotice(noMac: true)
            case .noAgents(let agents):
                HStack(spacing: Spacing.item) {
                    Text(workspace.noAgent(on: agents)).foregroundStyle(palette.ink3)
                    if agents.hostID == workspace.localHost, let connect = workspace.connectAgents {
                        Button(connect.title) { workspace.run(connect) }.buttonStyle(PressStyle(.inline)).font(Typography.metaBold)
                    }
                }
            case .phase(.failed(let failure)): Text(failure.text).foregroundStyle(palette.failure)
            case .phase(.unconfirmed(let reason)): Text(verbatim: reason).foregroundStyle(palette.ink3)
            case .phase(.missing): Text("上一次开会话的结果已经查不到了").foregroundStyle(palette.ink3)
            case .phase(.sending(let transit)):
                HStack(spacing: Spacing.glyph) { Spinner(.mini); Text(transit.label) }.font(Typography.metaBold).foregroundStyle(palette.ink2)
            case .phase:
                HStack(spacing: Spacing.glyph) { Spinner(.mini); Text("Mac 正在开 Agent 会话…") }.foregroundStyle(palette.ink3)
            }
        }
        .font(Typography.caption)
    }
}
