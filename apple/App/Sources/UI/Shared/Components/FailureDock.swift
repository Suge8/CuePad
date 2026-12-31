import CueStore
import SwiftUI

/// 停在回复框上方的那一块：它断在哪、能就地做的那一两下。等得起的（没网、繁忙）只有一行褪了色的状态，不占一张卡。
struct FailureDock: View {
    let session: SessionState
    let delivery: DeliveryRequest?
    let catalog: AgentCatalog?
    let config: ConfigShown?
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let status = workspace.shownOnPage(session, delivery: delivery).status
        DockedCard(Stop(session, status)) { stop in
            switch stop.look {
            case .waits(let word): waits(word)
            case .gone: Callout(.interrupted, text: String(localized: "Agent 意外退出，发消息继续"))
            case .card(let title, let shown): FaultCard(session: stop.session, title: title, shown: shown, models: models(stop.session))
            }
        }
    }

    private struct Stop: Equatable {
        enum Look: Equatable {
            case waits(String), gone, card(String, SessionShown)
        }

        let session: SessionState
        let look: Look

        init?(_ session: SessionState, _ status: SessionShown.Status) {
            self.session = session
            switch status {
            case .interrupted: look = .gone
            case .failed(let kind): look = .card(kind.label, SessionShown(status: status))
            case .halted(let fault, needsYou: true): look = .card(fault.title, SessionShown(status: .asking))
            case .halted(let fault, needsYou: false):
                look = fault.kind == .quota ? .card(Self.resumes(fault), SessionShown(status: .idle)) : .waits(fault.label(needsYou: false))
            default: return nil
            }
        }

        private static func resumes(_ fault: Fault) -> String {
            fault.resumes.map { String(localized: "额度用完，\($0)") } ?? fault.kind.label
        }
    }

    private func waits(_ word: String) -> some View {
        HStack(spacing: Spacing.item) {
            AgentGrain(agent: session.agent, shown: SessionShown(status: .idle), side: 20)
            StillWord(word)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.item).padding(.bottom, Spacing.item)
        .accessibilityElement(children: .combine)
    }

    private func models(_ session: SessionState) -> ModelMenu? {
        guard let kind = session.fault?.kind, kind.isShared || [.model, .refused].contains(kind),
              let models = catalog?.models, models.count > 1 else { return nil }
        return ModelMenu(models: models, current: config?.model?.key, host: session.hostID, agent: session.agent.known) { [workspace] in workspace.retry(session, with: $0.key) }
    }
}

private struct StillWord: View {
    let word: String
    @Environment(\.palette) private var palette

    init(_ word: String) { self.word = word }

    var body: some View { Text(verbatim: word).font(Typography.secondary).foregroundStyle(palette.ink3) }
}

private struct FaultCard: View {
    let session: SessionState
    let title: String
    let shown: SessionShown
    let models: ModelMenu?
    @Environment(Workspace.self) private var workspace
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette
    @State private var open = false

    private var kind: Fault.Kind { session.fault?.kind ?? .other }
    /// 标题说不清是怎么回事的，原话直接摆着；说清了的收在“详情”里
    private var bare: Bool { [.other, .model, .refused].contains(kind) }

    var body: some View {
        ScrollCap { ScrollView { content }.scrollBounceBehavior(.basedOnSize) }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockedPaper().containerShape(.rect(cornerRadius: Radius.field))
            .accessibilityElement(children: .contain)
            .animation(Motion.fade, value: open)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.group) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                AgentGrain(agent: session.agent, shown: shown, side: 17)
                Text(verbatim: title).font(Typography.body).foregroundStyle(palette.ink)
            }
            if let detail = session.detail, bare || open {
                Text(verbatim: detail).font(Typography.secondary).foregroundStyle(palette.ink2).alwaysSelectable()
                    .fixedSize(horizontal: false, vertical: true).transition(.opacity)
            }
            HStack(alignment: .firstTextBaseline, spacing: Spacing.item) {
                ActionRow { actions }
                Spacer(minLength: 0)
                if session.detail != nil, !bare {
                    Button(open ? "收起" : "详情") { open.toggle() }.buttonStyle(PressStyle(.button))
                        .font(Typography.secondary).foregroundStyle(palette.ink3)
                }
            }
        }
        .padding(Spacing.block)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var actions: some View {
        if kind == .login, let fault = session.fault {
            Button("登录") { workspace.logIn(fault.source, on: session.hostID) }.buttonStyle(ControlButtonStyle(kind: .primary))
        }
        if let rescue = SessionRescue.of(session) {
            switch rescue {
            case .retry: Button("重试") { workspace.retry(session) }.buttonStyle(ControlButtonStyle(kind: .secondary))
            case .compact: Button("压缩") { workspace.compact(SessionAddress(session)) }.buttonStyle(ControlButtonStyle(kind: .secondary))
            }
        }
        if let models {
            MenuButton(sections: models.sections(quotas: services.accountQuotas.items, at: .now), accessibilityLabel: "换模型") {
                Text(kind == .quota ? "换个模型接着做" : "换模型").modifier(ControlSurface(kind: .secondary))
            }
        }
        // 额度用完了，同一家换模型多半也用不了：交给新会话换一家接着做。叫来帮忙的不给：任务在叫它的那条手里，交出去会把它拿走。
        if kind == .quota, session.haltNeedsYou, session.calledBy == nil {
            Button("交给新会话") { workspace.handOver(session) }.buttonStyle(ControlButtonStyle(kind: .secondary))
        }
    }
}
